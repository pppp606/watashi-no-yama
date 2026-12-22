import Foundation

/// 記録したGPS軌跡を、予定ルートに沿った実績へ変換する。
///
/// - 精度の悪い測位、ルートから離れた区間（道迷いの可能性）、停止（休憩）を学習から除外する
/// - 区間ごとに「実際の移動時間 / 汎用モデルの時間」を観測として返す
public enum TrackAnalyzer {
    public struct Options: Sendable {
        public var maxAccuracy: Double = 30
        public var maxLateral: Double = 40
        /// 停止とみなす半径と最短時間
        public var stopRadius: Double = 20
        public var stopMinDuration: TimeInterval = 120
        /// 測位の空白がこれを超える区間は観測にしない
        public var maxGap: TimeInterval = 300
        /// 異常な係数を除く
        public var factorRange: ClosedRange<Double> = 0.3...4
        public init() {}
    }

    public struct StopInterval: Hashable, Sendable {
        public var start: Date
        public var end: Date
        public var duration: TimeInterval { end.timeIntervalSince(start) }
    }

    public struct Result: Sendable {
        public var observations: [PaceObservation]
        public var rest: RestObservation?
        public var stops: [StopInterval]
        /// 進行距離と時刻の実績（通過済み区間の時間軸表示に使う）。単調増加に整えたもの
        public var progressTimeline: [(distance: Double, time: Date)]
        public var excludedOffRouteSeconds: Double
        public var excludedPoorAccuracyCount: Int
    }

    public static func analyze(route: Route, segments: [RouteSegment], fixes: [LocationFix], hikeID: UUID,
                               options: Options = Options()) -> Result {
        let sorted = fixes.filter(\.isUsable).sorted { $0.timestamp < $1.timestamp }
        let good = sorted.filter { $0.horizontalAccuracy <= options.maxAccuracy }
        let poor = sorted.count - good.count
        guard good.count >= 2, route.points.count >= 2 else {
            return Result(observations: [], rest: nil, stops: [], progressTimeline: [], excludedOffRouteSeconds: 0, excludedPoorAccuracyCount: poor)
        }
        let stops = detectStops(good, radius: options.stopRadius, minDuration: options.stopMinDuration)

        // ルート照合
        let matcher = RouteMatcher(route: route)
        var prev: RouteMatch?
        var matched: [(fix: LocationFix, match: RouteMatch)] = []
        var offRoute = 0.0
        var offRouteTimes: [Date] = []
        for (i, f) in good.enumerated() {
            let m = matcher.match(f, previous: prev)
            prev = m
            if m.lateralDistance > options.maxLateral {
                if i > 0 { offRoute += f.timestamp.timeIntervalSince(good[i - 1].timestamp) }
                offRouteTimes.append(f.timestamp)
                continue
            }
            matched.append((f, m))
        }
        // 進行距離の単調化（測位ゆれによる微小な後退を除く）
        var timeline: [(Double, Date)] = []
        var maxProgress = -Double.infinity
        for (f, m) in matched where m.progress > maxProgress {
            maxProgress = m.progress
            timeline.append((m.progress, f.timestamp))
        }
        guard timeline.count >= 2, let startTime = timeline.first?.1 else {
            return Result(observations: [], rest: nil, stops: stops, progressTimeline: timeline.map { ($0.0, $0.1) },
                          excludedOffRouteSeconds: offRoute, excludedPoorAccuracyCount: poor)
        }

        func time(at d: Double) -> Date? {
            guard let j = timeline.firstIndex(where: { $0.0 >= d }) else { return nil }
            if j == 0 { return timeline[0].0 - d < 30 ? timeline[0].1 : nil }
            let (d0, t0) = timeline[j - 1], (d1, t1) = timeline[j]
            // 前後の観測が離れすぎている（空白・ルート外）なら補間しない
            guard t1.timeIntervalSince(t0) <= options.maxGap else { return nil }
            let r = d1 > d0 ? (d - d0) / (d1 - d0) : 0
            return t0.addingTimeInterval(t1.timeIntervalSince(t0) * r)
        }

        var obs: [PaceObservation] = []
        for s in segments where s.length >= 50 && !s.elevationUncertain {
            guard let ta = time(at: s.startDistance), let tb = time(at: s.endDistance), tb > ta else { continue }
            // 区間内の空白
            let inside = good.filter { $0.timestamp >= ta && $0.timestamp <= tb }
            var hasGap = false
            for k in inside.indices.dropFirst() where inside[k].timestamp.timeIntervalSince(inside[k - 1].timestamp) > options.maxGap { hasGap = true }
            if hasGap { continue }
            // ルート外にいた時間を含む区間は除外（道迷いの可能性）
            let offInside = offRouteTimes.contains { $0 > ta && $0 < tb }
            if offInside { continue }
            let stopped = stops.reduce(0.0) { acc, st in
                acc + max(0, min(st.end, tb).timeIntervalSince(max(st.start, ta)))
            }
            let movingSec = tb.timeIntervalSince(ta) - stopped
            let generic = GenericPaceModel.movingTime(s)
            guard movingSec > 10, generic > 0 else { continue }
            let f = movingSec / generic
            guard options.factorRange.contains(f) else { continue }
            obs.append(PaceObservation(hikeID: hikeID, date: ta, gradeClass: s.gradeClass, factor: f, genericSeconds: generic,
                                       elapsedHours: ta.timeIntervalSince(startTime) / 3600))
        }

        let totalStopped = stops.reduce(0) { $0 + $1.duration }
        let totalSpan = (good.last?.timestamp ?? startTime).timeIntervalSince(good.first?.timestamp ?? startTime)
        let rest = RestObservation(hikeID: hikeID, date: startTime, movingSeconds: max(0, totalSpan - totalStopped - offRoute), stoppedSeconds: totalStopped)
        return Result(observations: obs, rest: rest, stops: stops, progressTimeline: timeline.map { ($0.0, $0.1) },
                      excludedOffRouteSeconds: offRoute, excludedPoorAccuracyCount: poor)
    }

    /// 一定半径内に一定時間以上とどまった区間を停止とする
    public static func detectStops(_ fixes: [LocationFix], radius: Double, minDuration: TimeInterval) -> [StopInterval] {
        var out: [StopInterval] = []
        var i = 0
        while i < fixes.count {
            var j = i
            while j + 1 < fixes.count && Geo.distance(fixes[i].coordinate, fixes[j + 1].coordinate) <= radius { j += 1 }
            let dur = fixes[j].timestamp.timeIntervalSince(fixes[i].timestamp)
            if dur >= minDuration {
                out.append(StopInterval(start: fixes[i].timestamp, end: fixes[j].timestamp))
                i = j + 1
            } else {
                i += 1
            }
        }
        return out
    }
}
