import Foundation

public struct PlannedRest: Codable, Hashable, Sendable {
    public var routeDistance: Double
    public var minutes: Double
    public var name: String?
    public init(routeDistance: Double, minutes: Double, name: String? = nil) {
        self.routeDistance = routeDistance
        self.minutes = minutes
        self.name = name
    }
}

/// 当日のペース。十分な観測がある場合のみ予測に反映する
public struct SessionPace: Hashable, Sendable {
    /// 実績 / 個人モデルの予測（1.0 = モデル通り）
    public var ratio: Double
    public var observedMinutes: Double
    /// 予測に反映する重み（0 = 反映しない）
    public var weight: Double

    public static let none = SessionPace(ratio: 1, observedMinutes: 0, weight: 0)
    public static let minimumMinutes = 20.0

    public init(ratio: Double, observedMinutes: Double, weight: Double) {
        self.ratio = ratio
        self.observedMinutes = observedMinutes
        self.weight = weight
    }

    /// 当日の観測から計算。直近 recentWindow 時間の観測を2倍に重み付けする
    public static func compute(observations: [PaceObservation], profile: PaceProfile, now: Date, recentWindow: TimeInterval = 90 * 60) -> SessionPace {
        let valid = observations.filter { $0.factor.isFinite && $0.factor > 0.25 && $0.factor < 5 }
        let minutes = valid.reduce(0) { $0 + $1.genericSeconds * $1.factor } / 60
        guard minutes >= minimumMinutes else {
            return SessionPace(ratio: 1, observedMinutes: minutes, weight: 0)
        }
        var actual = 0.0, expected = 0.0
        for o in valid {
            let w = now.timeIntervalSince(o.date) <= recentWindow ? 2.0 : 1.0
            actual += w * o.genericSeconds * o.factor
            expected += w * o.genericSeconds * profile.factor(for: o.gradeClass)
        }
        let ratio = expected > 0 ? actual / expected : 1
        let weight = min(0.7, minutes / (minutes + 60))
        return SessionPace(ratio: ratio, observedMinutes: minutes, weight: weight)
    }

    public var multiplier: Double { exp(weight * log(max(0.2, ratio))) }
}

public struct ETAEstimate: Codable, Hashable, Sendable {
    public var center: Date
    public var earliest: Date
    public var latest: Date
    public init(center: Date, earliest: Date, latest: Date) {
        self.center = center
        self.earliest = earliest
        self.latest = latest
    }
}

/// ある時点での予測。区間ごとの予測時間を積算する
public struct ETAPrediction: Hashable, Sendable {
    public var madeAt: Date
    public var progress: Double
    public var confidence: ModelConfidence
    /// 前方の区間境界の距離と、そこまでの予測秒（中心・早・遅）
    public var distances: [Double]
    public var centerSeconds: [Double]
    public var lowSeconds: [Double]
    public var highSeconds: [Double]
    public var sessionPace: SessionPace
    /// 標高データ不足の区間を含む
    public var includesUncertainElevation: Bool
    public var explanation: [String]

    public var remainingDistance: Double { max(0, (distances.last ?? progress) - progress) }

    public func estimate(atDistance d: Double) -> ETAEstimate? {
        guard d >= progress - 1, let last = distances.last, d <= last + 1, !distances.isEmpty else { return nil }
        func interp(_ arr: [Double]) -> Double {
            if d <= distances[0] { return arr[0] }
            var lo = 0, hi = distances.count - 1
            while hi - lo > 1 { let m = (lo + hi) / 2; if distances[m] <= d { lo = m } else { hi = m } }
            let span = distances[hi] - distances[lo]
            let t = span > 0 ? (d - distances[lo]) / span : 0
            return arr[lo] + (arr[hi] - arr[lo]) * min(1, max(0, t))
        }
        return ETAEstimate(center: madeAt.addingTimeInterval(interp(centerSeconds)),
                           earliest: madeAt.addingTimeInterval(interp(lowSeconds)),
                           latest: madeAt.addingTimeInterval(interp(highSeconds)))
    }

    public var finish: ETAEstimate? { distances.last.flatMap { estimate(atDistance: $0) } }
    public var remainingSeconds: Double { centerSeconds.last ?? 0 }
}

public enum ETAPredictor {
    public struct Input: Sendable {
        public var segments: [RouteSegment]
        public var profile: PaceProfile
        public var progress: Double
        public var now: Date
        /// 歩き始めからの経過時間（時間）
        public var elapsedHours: Double
        public var session: SessionPace
        public var plannedRests: [PlannedRest]
        /// まだ歩き始めていない場合の開始予定時刻
        public var plannedStart: Date?

        public init(segments: [RouteSegment], profile: PaceProfile, progress: Double, now: Date, elapsedHours: Double = 0,
                    session: SessionPace = .none, plannedRests: [PlannedRest] = [], plannedStart: Date? = nil) {
            self.segments = segments
            self.profile = profile
            self.progress = progress
            self.now = now
            self.elapsedHours = elapsedHours
            self.session = session
            self.plannedRests = plannedRests
            self.plannedStart = plannedStart
        }
    }

    public static func baseSpread(_ c: ModelConfidence) -> Double {
        switch c {
        case .generic: 0.25
        case .low: 0.20
        case .medium: 0.15
        case .high: 0.12
        }
    }

    public static func predict(_ input: Input) -> ETAPrediction {
        let p = input.profile
        let startOffset = max(0, input.plannedStart.map { $0.timeIntervalSince(input.now) } ?? 0)
        let spread = max(0.08, p.errorSpreadP80 ?? baseSpread(p.confidence))
        let sessionMul = input.session.multiplier
        let restRatio = p.restMinutesPerHour / 60

        var distances = [input.progress]
        var center = [startOffset], low = [startOffset], high = [startOffset]
        var moving = 0.0, rests = 0.0, uncertainExtra = 0.0
        var uncertain = false
        var elapsed = input.elapsedHours
        var restsLeft = input.plannedRests.filter { $0.routeDistance >= input.progress }.sorted { $0.routeDistance < $1.routeDistance }

        for seg in input.segments where seg.endDistance > input.progress {
            let part = seg.startDistance < input.progress ? seg.portion(from: input.progress, to: seg.endDistance) : seg
            guard part.length > 0 else { continue }
            let t = GenericPaceModel.movingTime(part) * p.factor(for: part.gradeClass)
                * p.fatigueMultiplier(elapsedHours: elapsed) * sessionMul
            moving += t
            elapsed += t / 3600
            if part.elevationUncertain { uncertain = true; uncertainExtra += t * 0.15 }
            while let r = restsLeft.first, r.routeDistance <= part.endDistance {
                rests += r.minutes * 60
                restsLeft.removeFirst()
            }
            let unplanned = moving * restRatio
            let c = startOffset + moving + rests + unplanned
            distances.append(part.endDistance)
            center.append(c)
            low.append(startOffset + moving * (1 - spread * 0.7) + rests + unplanned * 0.3)
            high.append(startOffset + moving * (1 + spread) + rests + unplanned * 1.5 + uncertainExtra)
        }

        var explanation = [GenericPaceModel.explanation, p.confidence.label]
        if p.confidence != .generic { explanation.append("過去\(p.hikeCount)回・約\(Int(p.totalObservedMinutes))分の実績を反映") }
        if input.session.weight > 0 {
            explanation.append(String(format: "当日のペース（約%d分の観測）を%.0f%%反映", Int(input.session.observedMinutes), input.session.weight * 100))
        }
        if !p.fatigueMultipliers.isEmpty { explanation.append("長時間歩行による速度変化を反映") }
        if uncertain { explanation.append("標高データ不足の区間を含みます") }
        return ETAPrediction(madeAt: input.now, progress: input.progress, confidence: p.confidence, distances: distances,
                             centerSeconds: center, lowSeconds: low, highSeconds: high, sessionPace: input.session,
                             includesUncertainElevation: uncertain, explanation: explanation)
    }
}
