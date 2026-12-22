import Foundation

public enum DeviationState: Codable, Hashable, Sendable {
    /// まだ測位がない
    case noFix
    case onRoute
    /// 離れ始めている（確定前）
    case suspected(since: Date)
    case offRoute(since: Date)
    /// 精度が悪く判定できない（直前の判定は保持しない）
    case degraded(accuracy: Double)
    /// 一定時間測位が得られていない
    case lost(lastFix: Date)

    public var isOffRoute: Bool { if case .offRoute = self { true } else { false } }
}

public enum DeviationEvent: Hashable, Sendable {
    case leftRoute(distance: Double)
    case returnedToRoute
    case signalLost(lastFix: Date)
}

/// 逸脱判定。連続サンプル数・継続時間・ヒステリシスで、瞬間的な測位誤差では警告しない。
public struct DeviationDetector: Sendable {
    public struct Options: Codable, Hashable, Sendable {
        /// 逸脱とみなす最小の横距離（m）
        public var baseThreshold: Double = 35
        /// 精度に掛ける係数（閾値 = max(base, 20 + k*accuracy)）
        public var accuracyFactor: Double = 1.5
        /// 復帰判定は閾値のこの割合まで近づいたとき（ヒステリシス）
        public var returnRatio: Double = 0.6
        /// 連続でこの回数以上
        public var requiredSamples: Int = 3
        /// かつこの秒数以上離れ続けたら確定
        public var requiredDuration: TimeInterval = 45
        /// これより精度が悪いサンプルでは判定しない
        public var maxUsableAccuracy: Double = 80
        /// 最後の測位からこの秒数で「測位なし」
        public var lostAfter: TimeInterval = 180
        public init() {}
    }

    public var options: Options
    public private(set) var state: DeviationState = .noFix
    public private(set) var lastFixTime: Date?
    public private(set) var lastAccuracy: Double?
    private var consecutiveOff = 0
    private var consecutiveOn = 0
    private var confirmedOff = false

    public init(options: Options = Options()) { self.options = options }

    public func threshold(forAccuracy acc: Double) -> Double {
        max(options.baseThreshold, 20 + options.accuracyFactor * max(0, acc))
    }

    /// 測位ごとに呼ぶ。状態遷移でイベントを返す
    @discardableResult
    public mutating func update(match: RouteMatch, accuracy: Double) -> DeviationEvent? {
        lastFixTime = match.timestamp
        lastAccuracy = accuracy
        guard accuracy >= 0, accuracy <= options.maxUsableAccuracy else {
            // 精度不良：連続カウントを進めない。確定済みの逸脱は保持する
            if !confirmedOff { state = .degraded(accuracy: accuracy) }
            return nil
        }
        let th = threshold(forAccuracy: accuracy)
        let d = match.lateralDistance

        if confirmedOff {
            if d <= th * options.returnRatio {
                consecutiveOn += 1
                if consecutiveOn >= 2 {
                    confirmedOff = false
                    consecutiveOff = 0
                    state = .onRoute
                    return .returnedToRoute
                }
            } else {
                consecutiveOn = 0
            }
            return nil
        }

        if d > th {
            consecutiveOff += 1
            let since: Date
            if case .suspected(let s) = state { since = s } else { since = match.timestamp }
            if consecutiveOff >= options.requiredSamples && match.timestamp.timeIntervalSince(since) >= options.requiredDuration {
                confirmedOff = true
                consecutiveOn = 0
                state = .offRoute(since: since)
                return .leftRoute(distance: d)
            }
            state = .suspected(since: since)
        } else {
            consecutiveOff = 0
            state = .onRoute
        }
        return nil
    }

    /// 測位が来ないときに定期的に呼ぶ（画面表示時など）
    @discardableResult
    public mutating func checkTimeout(now: Date) -> DeviationEvent? {
        guard let last = lastFixTime else { return nil }
        if now.timeIntervalSince(last) >= options.lostAfter {
            if case .lost = state { return nil }
            state = .lost(lastFix: last)
            return .signalLost(lastFix: last)
        }
        return nil
    }

    /// 状態の復元（アプリ再起動時）
    public mutating func restore(lastFix: Date?) {
        lastFixTime = lastFix
        state = lastFix.map { .lost(lastFix: $0) } ?? .noFix
    }
}
