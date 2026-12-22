import Foundation

/// 測位頻度の自動調整（低消費電力はモードではなく常時の動作）。
/// CoreLocation の設定値へは App 側で変換する。
public struct LocationPolicy: Hashable, Sendable {
    public enum Accuracy: String, Sendable {
        /// 最高精度（分岐・逸脱の判定が必要な場面）
        case best
        /// 約10m
        case tenMeters
        /// 約100m（停止中）
        case hundredMeters
    }

    public var accuracy: Accuracy
    /// 前回から何m動いたら通知を受けるか
    public var distanceFilter: Double
    public var reason: String

    public struct Context: Hashable, Sendable {
        public var isScreenActive: Bool
        /// 直近数分の移動速度（m/s）。不明なら nil
        public var recentSpeed: Double?
        /// 停止が続いている時間（秒）
        public var stationarySeconds: TimeInterval
        public var distanceToNextJunction: Double?
        public var deviation: DeviationState
        public var isLowPowerMode: Bool
        public var lastAccuracy: Double?

        public init(isScreenActive: Bool, recentSpeed: Double?, stationarySeconds: TimeInterval, distanceToNextJunction: Double?,
                    deviation: DeviationState, isLowPowerMode: Bool, lastAccuracy: Double?) {
            self.isScreenActive = isScreenActive
            self.recentSpeed = recentSpeed
            self.stationarySeconds = stationarySeconds
            self.distanceToNextJunction = distanceToNextJunction
            self.deviation = deviation
            self.isLowPowerMode = isLowPowerMode
            self.lastAccuracy = lastAccuracy
        }
    }

    public static func decide(_ c: Context) -> LocationPolicy {
        let lowPowerScale = c.isLowPowerMode ? 1.5 : 1.0
        switch c.deviation {
        case .suspected, .offRoute:
            return LocationPolicy(accuracy: .best, distanceFilter: 5, reason: "ルートからの逸脱を確認中")
        case .noFix, .lost, .degraded:
            return LocationPolicy(accuracy: .best, distanceFilter: 10, reason: "測位の回復を待機中")
        default: break
        }
        if let d = c.distanceToNextJunction, d < 250 {
            return LocationPolicy(accuracy: .best, distanceFilter: 5, reason: "分岐に接近中")
        }
        if c.stationarySeconds > 300 {
            // 停止中：歩き出しを検出できる最小限の測位
            return LocationPolicy(accuracy: .hundredMeters, distanceFilter: 40 * lowPowerScale, reason: "停止中")
        }
        if c.isScreenActive {
            return LocationPolicy(accuracy: .tenMeters, distanceFilter: 10, reason: "画面表示中")
        }
        // 画面ロック中の歩行。逸脱判定（35m以上）を失わない間隔
        return LocationPolicy(accuracy: .tenMeters, distanceFilter: 20 * lowPowerScale, reason: "画面ロック中の歩行")
    }
}
