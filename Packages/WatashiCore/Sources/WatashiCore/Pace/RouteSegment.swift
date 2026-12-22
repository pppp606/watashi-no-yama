import Foundation

/// 傾斜区分。勾配 = 標高差 / 水平距離
public enum GradeClass: String, Codable, Sendable, CaseIterable, Comparable {
    case steepDown, down, flat, up, steepUp

    public static let steepThreshold = 0.20
    public static let flatThreshold = 0.06

    public init(grade g: Double) {
        if g <= -Self.steepThreshold { self = .steepDown }
        else if g <= -Self.flatThreshold { self = .down }
        else if g < Self.flatThreshold { self = .flat }
        else if g < Self.steepThreshold { self = .up }
        else { self = .steepUp }
    }

    public var label: String {
        switch self {
        case .steepDown: "急な下り"
        case .down: "緩い下り"
        case .flat: "平坦"
        case .up: "緩い登り"
        case .steepUp: "急な登り"
        }
    }

    private var order: Int { Self.allCases.firstIndex(of: self)! }
    public static func < (a: Self, b: Self) -> Bool { a.order < b.order }
}

/// 予測・学習の単位となるルート区間
public struct RouteSegment: Codable, Hashable, Sendable {
    public var startDistance: Double
    public var endDistance: Double
    public var ascent: Double
    public var descent: Double
    public var length: Double { endDistance - startDistance }
    public var netGrade: Double { length > 0 ? (ascent - descent) / length : 0 }
    public var gradeClass: GradeClass { GradeClass(grade: netGrade) }
    /// 標高が長い欠損区間の補間値
    public var elevationUncertain: Bool

    public init(startDistance: Double, endDistance: Double, ascent: Double, descent: Double, elevationUncertain: Bool = false) {
        self.startDistance = startDistance
        self.endDistance = endDistance
        self.ascent = ascent
        self.descent = descent
        self.elevationUncertain = elevationUncertain
    }

    /// 標高断面から一定長の区間に分割する
    public static func split(profile: ElevationProfile, length: Double = 100) -> [RouteSegment] {
        let total = profile.totalDistance
        guard total > 0 else { return [] }
        var out: [RouteSegment] = []
        var a = 0.0
        while a < total - 0.01 {
            var b = min(total, a + length)
            if total - b < length * 0.3 { b = total } // 端数は前の区間に含める
            let ad = profile.ascentDescent(from: a, to: b)
            out.append(RouteSegment(startDistance: a, endDistance: b, ascent: ad.ascent, descent: ad.descent,
                                    elevationUncertain: profile.isInLongGap((a + b) / 2)))
            a = b
        }
        return out
    }

    /// 区間の一部（from..to）を同じ傾斜で按分
    public func portion(from: Double, to: Double) -> RouteSegment {
        let s = max(startDistance, from), e = min(endDistance, to)
        guard e > s, length > 0 else { return RouteSegment(startDistance: s, endDistance: s, ascent: 0, descent: 0) }
        let r = (e - s) / length
        return RouteSegment(startDistance: s, endDistance: e, ascent: ascent * r, descent: descent * r, elevationUncertain: elevationUncertain)
    }
}

/// 説明可能な汎用モデル：DIN 33466（ドイツ・オーストリア山岳会等で用いられる歩行時間の目安）。
/// 水平 4 km/h、登り 300 m/h、下り 500 m/h として、
/// 時間 = 大きい方 + 小さい方 / 2
public enum GenericPaceModel {
    public static let horizontalSpeedKmh = 4.0
    public static let ascentRateMh = 300.0
    public static let descentRateMh = 500.0

    public static let explanation = "汎用モデル：水平4km/h・登り300m/h・下り500m/h（DIN 33466の目安、休憩を含まない）"

    /// 秒
    public static func movingTime(_ s: RouteSegment) -> TimeInterval {
        let th = s.length / 1000 / horizontalSpeedKmh
        let tv = s.ascent / ascentRateMh + s.descent / descentRateMh
        return (max(th, tv) + min(th, tv) / 2) * 3600
    }
}
