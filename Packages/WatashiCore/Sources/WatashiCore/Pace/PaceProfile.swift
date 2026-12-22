import Foundation

/// 区間1つ分の実績。factor = 実際の移動時間 / 汎用モデルの時間
public struct PaceObservation: Codable, Hashable, Sendable {
    public var hikeID: UUID
    public var date: Date
    public var gradeClass: GradeClass
    public var factor: Double
    /// 汎用モデルでの時間（秒）。重みとして使う
    public var genericSeconds: Double
    /// 歩き始めからの経過時間（時間）。疲労の推定に使う
    public var elapsedHours: Double

    public init(hikeID: UUID, date: Date, gradeClass: GradeClass, factor: Double, genericSeconds: Double, elapsedHours: Double) {
        self.hikeID = hikeID
        self.date = date
        self.gradeClass = gradeClass
        self.factor = factor
        self.genericSeconds = genericSeconds
        self.elapsedHours = elapsedHours
    }
}

/// 1回の登山の休憩の実績
public struct RestObservation: Codable, Hashable, Sendable {
    public var hikeID: UUID
    public var date: Date
    public var movingSeconds: Double
    public var stoppedSeconds: Double
    public init(hikeID: UUID, date: Date, movingSeconds: Double, stoppedSeconds: Double) {
        self.hikeID = hikeID
        self.date = date
        self.movingSeconds = movingSeconds
        self.stoppedSeconds = stoppedSeconds
    }
}

/// 過去の予測と実績の照合
public struct PredictionErrorRecord: Codable, Hashable, Sendable {
    public var hikeID: UUID
    public var madeAt: Date
    public var progress: Double
    public var predictedArrival: Date
    public var actualArrival: Date
    /// (実績 - 予測) / 予測した残り時間
    public var relativeError: Double {
        let horizon = predictedArrival.timeIntervalSince(madeAt)
        guard horizon > 60 else { return 0 }
        return actualArrival.timeIntervalSince(predictedArrival) / horizon
    }
    public init(hikeID: UUID, madeAt: Date, progress: Double, predictedArrival: Date, actualArrival: Date) {
        self.hikeID = hikeID
        self.madeAt = madeAt
        self.progress = progress
        self.predictedArrival = predictedArrival
        self.actualArrival = actualArrival
    }
}

public enum ModelConfidence: String, Codable, Sendable, Comparable {
    case generic, low, medium, high

    public var label: String {
        switch self {
        case .generic: "汎用モデル（実績なし）"
        case .low: "個人モデル・確度低"
        case .medium: "個人モデル・確度中"
        case .high: "個人モデル・確度高"
        }
    }
    private var order: Int { [.generic, .low, .medium, .high].firstIndex(of: self)! }
    public static func < (a: Self, b: Self) -> Bool { a.order < b.order }
}

/// 個人歩行モデル。常に有効で、実績が少ない間は汎用モデル（係数1.0）に強く寄せる。
public struct PaceProfile: Codable, Hashable, Sendable {
    public struct ClassStats: Codable, Hashable, Sendable {
        public var observedMinutes: Double
        public var median: Double
        public var p25: Double
        public var p75: Double
        /// 汎用へ寄せた後の係数
        public var blendedFactor: Double
    }

    /// 傾斜区分ごとの統計
    public var classes: [GradeClass: ClassStats]
    public var overallFactor: Double
    public var totalObservedMinutes: Double
    public var hikeCount: Int
    /// 移動1時間あたりの休憩分数（中央値）
    public var restMinutesPerHour: Double
    /// 経過時間帯別の速度変化（係数の倍率）。十分な実績がある帯のみ
    public var fatigueMultipliers: [Int: Double]
    /// 過去の予測誤差（相対）の80パーセンタイル。履歴がなければ nil
    public var errorSpreadP80: Double?
    /// どの時点までの実績で作ったか（未来の実績を使わないため）
    public var builtFrom: Date?

    /// 汎用モデルへの事前重み（分）。これだけ観測すると個人の中央値と半々になる
    public static let priorMinutes = 90.0
    public static let defaultRestMinutesPerHour = 6.0

    public static let generic = PaceProfile(classes: [:], overallFactor: 1, totalObservedMinutes: 0, hikeCount: 0,
                                            restMinutesPerHour: defaultRestMinutesPerHour, fatigueMultipliers: [:],
                                            errorSpreadP80: nil, builtFrom: nil)

    public var confidence: ModelConfidence {
        switch totalObservedMinutes {
        case ..<30: .generic
        case ..<240: .low
        case ..<900: .medium
        default: .high
        }
    }

    /// 傾斜区分の係数（汎用 = 1.0）
    public func factor(for c: GradeClass) -> Double {
        classes[c]?.blendedFactor ?? overallFactor
    }

    public func fatigueMultiplier(elapsedHours h: Double) -> Double {
        fatigueMultipliers[Self.fatigueBucket(h)] ?? 1
    }

    static func fatigueBucket(_ h: Double) -> Int { min(4, max(0, Int(h / 2))) } // 0-2,2-4,4-6,6-8,8+

    /// 実績から構築する。`before` より前の登山の実績だけを使う（将来の予測で未来の実績を使わない）
    public static func build(observations: [PaceObservation], rests: [RestObservation] = [], errors: [PredictionErrorRecord] = [],
                             before: Date? = nil) -> PaceProfile {
        let obs = observations.filter { o in before.map { o.date < $0 } ?? true }
            .filter { $0.factor.isFinite && $0.factor > 0.25 && $0.factor < 5 && $0.genericSeconds > 0 }
        let rs = rests.filter { r in before.map { r.date < $0 } ?? true }
        let es = errors.filter { e in before.map { e.actualArrival < $0 } ?? true }
        guard !obs.isEmpty else {
            var g = generic
            g.restMinutesPerHour = restRate(rs)
            g.errorSpreadP80 = errorSpread(es)
            g.builtFrom = before
            return g
        }
        let totalMin = obs.reduce(0) { $0 + $1.genericSeconds } / 60
        let allMedian = weightedQuantile(obs.map { ($0.factor, $0.genericSeconds) }, 0.5)
        let wAll = totalMin / (totalMin + priorMinutes)
        let overall = exp(wAll * log(allMedian))

        var classes: [GradeClass: ClassStats] = [:]
        for c in GradeClass.allCases {
            let o = obs.filter { $0.gradeClass == c }
            guard !o.isEmpty else { continue }
            let pairs = o.map { ($0.factor, $0.genericSeconds) }
            let minutes = o.reduce(0) { $0 + $1.genericSeconds } / 60
            let med = weightedQuantile(pairs, 0.5)
            // 区分の観測が少ない間は全体の係数へ寄せる（階層的な縮約）
            let w = minutes / (minutes + priorMinutes)
            let blended = exp(w * log(med) + (1 - w) * log(overall))
            classes[c] = ClassStats(observedMinutes: minutes, median: med, p25: weightedQuantile(pairs, 0.25),
                                    p75: weightedQuantile(pairs, 0.75), blendedFactor: blended)
        }

        // 疲労：各登山の係数の中央値に対する、経過時間帯ごとの比
        var fatigue: [Int: [(Double, Double)]] = [:]
        var fatigueHikes: [Int: Set<UUID>] = [:]
        for (hike, group) in Dictionary(grouping: obs, by: \.hikeID) {
            let hikeMedian = weightedQuantile(group.map { ($0.factor, $0.genericSeconds) }, 0.5)
            for (b, g) in Dictionary(grouping: group, by: { fatigueBucket($0.elapsedHours) }) {
                for x in g { fatigue[b, default: []].append((x.factor / hikeMedian, x.genericSeconds)) }
                fatigueHikes[b, default: []].insert(hike)
            }
        }
        var multipliers: [Int: Double] = [:]
        for (b, pairs) in fatigue where b > 0 {
            let minutes = pairs.reduce(0) { $0 + $1.1 } / 60
            guard minutes >= 120, (fatigueHikes[b]?.count ?? 0) >= 2 else { continue }
            let m = weightedQuantile(pairs, 0.5)
            let w = minutes / (minutes + priorMinutes * 2)
            multipliers[b] = exp(w * log(m))
        }

        return PaceProfile(classes: classes, overallFactor: overall, totalObservedMinutes: totalMin,
                           hikeCount: Set(obs.map(\.hikeID)).count, restMinutesPerHour: restRate(rs),
                           fatigueMultipliers: multipliers, errorSpreadP80: errorSpread(es), builtFrom: before)
    }

    static func restRate(_ rs: [RestObservation]) -> Double {
        let rates = rs.filter { $0.movingSeconds > 1800 }.map { $0.stoppedSeconds / ($0.movingSeconds / 3600) / 60 }
        guard rates.count >= 2 else { return defaultRestMinutesPerHour }
        let med = weightedQuantile(rates.map { ($0, 1) }, 0.5)
        // 実績が少ない間は既定値へ寄せる
        let w = Double(rates.count) / Double(rates.count + 3)
        return w * med + (1 - w) * defaultRestMinutesPerHour
    }

    static func errorSpread(_ es: [PredictionErrorRecord]) -> Double? {
        let v = es.map { abs($0.relativeError) }.filter(\.isFinite)
        guard v.count >= 5 else { return nil }
        return weightedQuantile(v.map { ($0, 1) }, 0.8)
    }

    /// 重み付き分位点
    public static func weightedQuantile(_ pairs: [(Double, Double)], _ q: Double) -> Double {
        let s = pairs.filter { $0.1 > 0 }.sorted { $0.0 < $1.0 }
        guard !s.isEmpty else { return 1 }
        let total = s.reduce(0) { $0 + $1.1 }
        var acc = 0.0
        for (v, w) in s {
            acc += w
            if acc >= q * total { return v }
        }
        return s.last!.0
    }
}
