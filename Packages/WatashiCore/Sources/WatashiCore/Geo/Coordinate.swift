import Foundation

/// 緯度経度（WGS84, 度）。CoreLocation に依存しない純粋な値型。
public struct Coordinate: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    /// 地球上の座標として妥当か（NaN、範囲外、0,0 の欠損値を除外）。
    public var isValid: Bool {
        latitude.isFinite && longitude.isFinite
            && (-90...90).contains(latitude) && (-180...180).contains(longitude)
            && !(latitude == 0 && longitude == 0)
    }

    /// 日本周辺（離島を含むおおよその範囲）か。
    public var isInJapanRegion: Bool {
        (20...46.5).contains(latitude) && (122...154.5).contains(longitude)
    }
}

public enum Geo {
    public static let earthRadius = 6_371_008.8

    /// 大圏距離（m）。
    public static func distance(_ a: Coordinate, _ b: Coordinate) -> Double {
        let φ1 = a.latitude * .pi / 180, φ2 = b.latitude * .pi / 180
        let dφ = φ2 - φ1
        let dλ = (b.longitude - a.longitude) * .pi / 180
        let h = sin(dφ / 2) * sin(dφ / 2) + cos(φ1) * cos(φ2) * sin(dλ / 2) * sin(dλ / 2)
        return 2 * earthRadius * asin(min(1, sqrt(h)))
    }

    /// 方位角（度, 北=0, 時計回り, 0..<360）。
    public static func bearing(_ a: Coordinate, _ b: Coordinate) -> Double {
        let φ1 = a.latitude * .pi / 180, φ2 = b.latitude * .pi / 180
        let dλ = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dλ) * cos(φ2)
        let x = cos(φ1) * sin(φ2) - sin(φ1) * cos(φ2) * cos(dλ)
        return normalizeDegrees(atan2(y, x) * 180 / .pi)
    }

    public static func normalizeDegrees(_ d: Double) -> Double {
        let r = d.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }

    /// 2つの方位の差（-180..180, 正は時計回り＝右）。
    public static func signedAngle(from a: Double, to b: Double) -> Double {
        var d = normalizeDegrees(b - a)
        if d > 180 { d -= 360 }
        return d
    }

    public static func interpolate(_ a: Coordinate, _ b: Coordinate, _ t: Double) -> Coordinate {
        Coordinate(latitude: a.latitude + (b.latitude - a.latitude) * t,
                   longitude: a.longitude + (b.longitude - a.longitude) * t)
    }
}

/// 狭い範囲（数十km）での平面近似（正距円筒、m単位）。ルート照合の計算に使う。
public struct LocalProjection: Sendable {
    public let origin: Coordinate
    private let mPerDegLat: Double
    private let mPerDegLon: Double

    public init(origin: Coordinate) {
        self.origin = origin
        // Geo.distance（球面）と整合させるため、同じ地球半径の球で近似する
        let φ = origin.latitude * .pi / 180
        mPerDegLat = Geo.earthRadius * .pi / 180
        mPerDegLon = mPerDegLat * cos(φ)
    }

    public func project(_ c: Coordinate) -> SIMD2<Double> {
        SIMD2((c.longitude - origin.longitude) * mPerDegLon, (c.latitude - origin.latitude) * mPerDegLat)
    }

    public func unproject(_ p: SIMD2<Double>) -> Coordinate {
        Coordinate(latitude: origin.latitude + p.y / mPerDegLat, longitude: origin.longitude + p.x / mPerDegLon)
    }
}

public struct BoundingBox: Codable, Hashable, Sendable {
    public func contains(_ c: Coordinate) -> Bool {
        (minLatitude...maxLatitude).contains(c.latitude) && (minLongitude...maxLongitude).contains(c.longitude)
    }

    public var minLatitude: Double
    public var minLongitude: Double
    public var maxLatitude: Double
    public var maxLongitude: Double

    public init(minLatitude: Double, minLongitude: Double, maxLatitude: Double, maxLongitude: Double) {
        self.minLatitude = minLatitude
        self.minLongitude = minLongitude
        self.maxLatitude = maxLatitude
        self.maxLongitude = maxLongitude
    }

    public init?(_ coords: [Coordinate]) {
        guard let f = coords.first else { return nil }
        var b = BoundingBox(minLatitude: f.latitude, minLongitude: f.longitude, maxLatitude: f.latitude, maxLongitude: f.longitude)
        for c in coords.dropFirst() {
            b.minLatitude = min(b.minLatitude, c.latitude); b.maxLatitude = max(b.maxLatitude, c.latitude)
            b.minLongitude = min(b.minLongitude, c.longitude); b.maxLongitude = max(b.maxLongitude, c.longitude)
        }
        self = b
    }

    /// 指定メートル分だけ外側に広げる。
    public func expanded(byMeters m: Double) -> BoundingBox {
        let dLat = m / 111_320
        let midLat = (minLatitude + maxLatitude) / 2
        let dLon = m / (111_320 * max(0.1, cos(midLat * .pi / 180)))
        return BoundingBox(minLatitude: minLatitude - dLat, minLongitude: minLongitude - dLon,
                           maxLatitude: maxLatitude + dLat, maxLongitude: maxLongitude + dLon)
    }

    public var center: Coordinate {
        Coordinate(latitude: (minLatitude + maxLatitude) / 2, longitude: (minLongitude + maxLongitude) / 2)
    }
}
