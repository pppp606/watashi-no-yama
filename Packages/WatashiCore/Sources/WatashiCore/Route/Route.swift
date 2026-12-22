import Foundation

public enum ElevationSource: String, Codable, Sendable {
    case gpx          // GPXファイル内の標高
    case routingEngine // BRouter等の出力に含まれる標高
    case gsiDEM       // 国土地理院DEMで補完
    case interpolated // 前後から線形補間
    case missing
}

public struct RoutePoint: Codable, Hashable, Sendable {
    public var coordinate: Coordinate
    public var elevation: Double?
    public var elevationSource: ElevationSource
    /// 始点からの累積水平距離（m）
    public var distance: Double

    public init(coordinate: Coordinate, elevation: Double?, elevationSource: ElevationSource = .gpx, distance: Double = 0) {
        self.coordinate = coordinate
        self.elevation = elevation
        self.elevationSource = elevation == nil ? .missing : elevationSource
        self.distance = distance
    }
}

public enum WaypointKind: String, Codable, Sendable, CaseIterable {
    case trailhead, summit, saddle, junction, pass, hut, shelter, rest, water, toilet, viewpoint, busStop, station, user, other
}

public struct Waypoint: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var kind: WaypointKind
    public var coordinate: Coordinate
    public var elevation: Double?
    /// ルートに投影した位置（m）。未投影なら nil
    public var routeDistance: Double?
    public var provenance: Provenance

    public init(id: UUID = UUID(), name: String, kind: WaypointKind, coordinate: Coordinate, elevation: Double? = nil,
                routeDistance: Double? = nil, provenance: Provenance) {
        self.id = id
        self.name = name
        self.kind = kind
        self.coordinate = coordinate
        self.elevation = elevation
        self.routeDistance = routeDistance
        self.provenance = provenance
    }
}

/// 予定ルート（一本の連続した線）。
public struct Route: Codable, Hashable, Sendable {
    public var points: [RoutePoint]
    public var provenance: Provenance

    public init(coordinates: [Coordinate], elevations: [Double?], elevationSource: ElevationSource = .gpx, provenance: Provenance) {
        precondition(coordinates.count == elevations.count)
        var pts: [RoutePoint] = []
        pts.reserveCapacity(coordinates.count)
        var d = 0.0
        for (i, c) in coordinates.enumerated() {
            if i > 0 { d += Geo.distance(coordinates[i - 1], c) }
            pts.append(RoutePoint(coordinate: c, elevation: elevations[i], elevationSource: elevationSource, distance: d))
        }
        self.points = pts
        self.provenance = provenance
    }

    public init(points: [RoutePoint], provenance: Provenance) {
        self.points = points
        self.provenance = provenance
        recomputeDistances()
    }

    public var totalDistance: Double { points.last?.distance ?? 0 }
    public var coordinates: [Coordinate] { points.map(\.coordinate) }
    public var boundingBox: BoundingBox? { BoundingBox(coordinates) }

    public mutating func recomputeDistances() {
        var d = 0.0
        for i in points.indices {
            if i > 0 { d += Geo.distance(points[i - 1].coordinate, points[i].coordinate) }
            points[i].distance = d
        }
    }

    /// 標高を持つ点の割合
    public var elevationCoverage: Double {
        guard !points.isEmpty else { return 0 }
        return Double(points.filter { $0.elevation != nil }.count) / Double(points.count)
    }

    public func reversed() -> Route {
        Route(points: points.reversed(), provenance: provenance)
    }

    /// 指定距離位置の座標（線形補間）
    public func coordinate(at distance: Double) -> Coordinate? {
        guard let i = segmentIndex(containing: distance) else { return points.first?.coordinate }
        let a = points[i], b = points[i + 1]
        let len = b.distance - a.distance
        let t = len > 0 ? (distance - a.distance) / len : 0
        return Geo.interpolate(a.coordinate, b.coordinate, min(1, max(0, t)))
    }

    /// 指定距離位置の標高（線形補間）
    public func elevation(at distance: Double) -> Double? {
        guard let i = segmentIndex(containing: distance) else { return points.first?.elevation }
        let a = points[i], b = points[i + 1]
        guard let ea = a.elevation, let eb = b.elevation else { return a.elevation ?? b.elevation }
        let len = b.distance - a.distance
        let t = len > 0 ? (distance - a.distance) / len : 0
        return ea + (eb - ea) * min(1, max(0, t))
    }

    /// ルート進行方向の方位（度）
    public func bearing(at distance: Double) -> Double? {
        guard let i = segmentIndex(containing: distance) else { return nil }
        return Geo.bearing(points[i].coordinate, points[i + 1].coordinate)
    }

    /// distance を含む区間 [i, i+1] の i（二分探索）
    public func segmentIndex(containing distance: Double) -> Int? {
        guard points.count >= 2 else { return nil }
        if distance <= 0 { return 0 }
        if distance >= totalDistance { return points.count - 2 }
        var lo = 0, hi = points.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if points[mid].distance <= distance { lo = mid } else { hi = mid }
        }
        return lo
    }
}
