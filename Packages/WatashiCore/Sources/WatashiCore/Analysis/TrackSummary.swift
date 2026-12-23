import Foundation

/// 記録したGPS軌跡そのもの（予定ルートに投影しない）の要約。過去の登山の詳細表示に使う。
///
/// - 精度の悪い測位と、ありえない速さの飛びを除く
/// - 停止中の測位ゆれで距離が伸びないよう、一定距離以上動いた点だけを軌跡に残す
/// - 標高は端末内のDEMを優先し、無い所だけGPSの高度を使う。平滑化してから上り・下りを積算する
public struct TrackSummary: Sendable {
    public struct Point: Hashable, Sendable {
        public var coordinate: Coordinate
        public var time: Date
        /// 軌跡の始点からの距離（m）
        public var distance: Double
    }

    public enum ElevationSourceSummary: String, Sendable {
        case dem, gps, mixed, none
    }

    public struct Options: Sendable {
        public var maxAccuracy: Double = 50
        /// これより近い点は同じ場所とみなす（停止中のゆれを距離に入れない）
        public var minStep: Double = 10
        /// これより速い移動は測位の飛びとみなす（m/s）
        public var maxSpeed: Double = 6
        public var maxVerticalAccuracy: Double = 30
        public var stopRadius: Double = 20
        public var stopMinDuration: TimeInterval = 120
        public init() {}
    }

    public var points: [Point]
    /// 距離に沿った標高（10m間隔、平滑化済み）
    public var profile: ElevationProfile
    public var elevationSource: ElevationSourceSummary
    public var distance: Double
    public var ascent: Double
    public var descent: Double
    public var start: Date?
    public var end: Date?
    public var stoppedSeconds: Double
    public var elapsedSeconds: Double { start.flatMap { s in end.map { $0.timeIntervalSince(s) } } ?? 0 }
    public var movingSeconds: Double { max(0, elapsedSeconds - stoppedSeconds) }
    public var coordinates: [Coordinate] { points.map(\.coordinate) }

    public init(fixes: [LocationFix], elevation sampler: (Coordinate) -> Double?, options: Options = Options()) {
        let good = fixes.filter { $0.isUsable && $0.horizontalAccuracy <= options.maxAccuracy }.sorted { $0.timestamp < $1.timestamp }

        // 停止中（休憩）の測位は始めの1点だけにする
        let stops = TrackAnalyzer.detectStops(good, radius: options.stopRadius, minDuration: options.stopMinDuration)
        let moving = good.filter { f in !stops.contains { f.timestamp > $0.start && f.timestamp <= $0.end } }

        // 飛びの除去と間引き
        var kept: [LocationFix] = []
        for f in moving {
            guard let last = kept.last else { kept.append(f); continue }
            let d = Geo.distance(last.coordinate, f.coordinate)
            let dt = f.timestamp.timeIntervalSince(last.timestamp)
            if dt > 0, d / dt > options.maxSpeed, d > 100 { continue }
            if d >= options.minStep { kept.append(f) }
        }
        // 最後の測位（終了時刻）は位置が同じでも時刻として残す
        if let lastGood = good.last, let lastKept = kept.last, lastGood.timestamp > lastKept.timestamp {
            if Geo.distance(lastKept.coordinate, lastGood.coordinate) < options.minStep {
                kept[kept.count - 1] = LocationFix(coordinate: lastKept.coordinate, horizontalAccuracy: lastKept.horizontalAccuracy,
                                                   altitude: lastKept.altitude, verticalAccuracy: lastKept.verticalAccuracy, timestamp: lastGood.timestamp)
            } else {
                kept.append(lastGood)
            }
        }

        var pts: [Point] = []
        var dist = 0.0
        for (i, f) in kept.enumerated() {
            if i > 0 { dist += Geo.distance(kept[i - 1].coordinate, f.coordinate) }
            pts.append(Point(coordinate: f.coordinate, time: f.timestamp, distance: dist))
        }

        var fromDEM = 0, fromGPS = 0
        let elevations: [Double?] = kept.map { f in
            if let e = sampler(f.coordinate) { fromDEM += 1; return e }
            if let a = f.altitude, let va = f.verticalAccuracy, va >= 0, va <= options.maxVerticalAccuracy { fromGPS += 1; return a }
            return nil
        }
        let route = Route(coordinates: kept.map(\.coordinate), elevations: elevations, elevationSource: .gsiDEM,
                          provenance: Provenance(source: "GPS記録", verification: .userProvided))
        let profile = ElevationProfile(route: route)
        let ad = profile.quality == .unavailable || kept.count < 2 ? (ascent: 0.0, descent: 0.0) : profile.ascentDescent()

        points = pts
        self.profile = profile
        elevationSource = fromDEM == 0 && fromGPS == 0 ? .none : (fromGPS == 0 ? .dem : (fromDEM == 0 ? .gps : .mixed))
        distance = dist
        ascent = ad.ascent
        descent = ad.descent
        start = good.first?.timestamp
        end = good.last?.timestamp
        stoppedSeconds = stops.reduce(0) { $0 + $1.duration }
    }

    /// 軌跡上の距離の時刻（点の間は線形補間）
    public func time(atDistance d: Double) -> Date? {
        guard let first = points.first else { return nil }
        if d <= first.distance { return first.time }
        guard let j = points.firstIndex(where: { $0.distance >= d }) else { return points.last?.time }
        let a = points[j - 1], b = points[j]
        let r = b.distance > a.distance ? (d - a.distance) / (b.distance - a.distance) : 0
        return a.time.addingTimeInterval(b.time.timeIntervalSince(a.time) * r)
    }
}
