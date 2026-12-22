import Foundation

/// 解決済みの地点（地名検索などから得た実在の候補）
public struct ResolvedPlace: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var query: String
    public var name: String
    public var coordinate: Coordinate
    public var detail: String?
    public var provenance: Provenance
    public init(id: String, query: String, name: String, coordinate: Coordinate, detail: String? = nil, provenance: Provenance) {
        self.id = id
        self.query = query
        self.name = name
        self.coordinate = coordinate
        self.detail = detail
        self.provenance = provenance
    }
}

public enum RouteCheckIssue: Hashable, Sendable {
    /// 経由地からルートが離れている
    case viaNotOnRoute(name: String, distance: Double)
    /// 経由地の通過順序が入れ替わっている
    case viaOrderMismatch(name: String)
    /// 経路探索の区間が途切れている
    case disconnected(at: Double, gap: Double)
    /// 登山道以外（車道など）の区間が長い
    case roadSection(length: Double)
    /// 通りたい登山道の名称がルート上のデータで確認できない
    case preferredTrailNotFound(String)
    /// 避けたい登山道の名称がルート上にある
    case avoidedTrailUsed(String)
    /// 通行止め等のタグ
    case accessRestricted(String)
    case elevationIncomplete(Double)

    public var message: String {
        switch self {
        case .viaNotOnRoute(let n, let d): "「\(n)」からルートが約\(Int(d))m離れています"
        case .viaOrderMismatch(let n): "「\(n)」を通る順序が入力と異なります"
        case .disconnected(let at, let g): "\(String(format: "%.1f", at / 1000))km付近で経路が\(Int(g))m途切れています"
        case .roadSection(let l): "車道・舗装路の区間が約\(String(format: "%.1f", l / 1000))kmあります"
        case .preferredTrailNotFound(let n): "「\(n)」を確認できない"
        case .avoidedTrailUsed(let n): "避けたい「\(n)」をルートが通っている可能性があります"
        case .accessRestricted(let s): "通行制限の記載がある区間があります（\(s)）"
        case .elevationIncomplete(let f): "標高データが\(Int((1 - f) * 100))%欠けています"
        }
    }

    public var isBlocking: Bool {
        switch self {
        case .viaNotOnRoute, .disconnected, .avoidedTrailUsed, .accessRestricted, .viaOrderMismatch: true
        default: false
        }
    }
}

/// 経路探索の結果の、区間ごとの道の情報（BRouterの WayTags 等）
public struct WayInfo: Codable, Hashable, Sendable {
    public var fromDistance: Double
    public var toDistance: Double
    public var tags: [String: String]
    public init(fromDistance: Double, toDistance: Double, tags: [String: String]) {
        self.fromDistance = fromDistance
        self.toDistance = toDistance
        self.tags = tags
    }
}

public enum RouteChecker {
    public static func check(route: Route, via: [(name: String, coordinate: Coordinate)], wayInfo: [WayInfo],
                             preferred: [String], avoided: [String], viaTolerance: Double = 120) -> [RouteCheckIssue] {
        var issues: [RouteCheckIssue] = []
        var lastDistance = -1.0
        for v in via {
            let ds = JunctionDetector.routeDistances(near: v.coordinate, route: route, tolerance: viaTolerance)
            guard let ds, !ds.isEmpty else {
                let lateral = RouteMatcher(route: route).nearestLateralDistance(to: v.coordinate)
                issues.append(.viaNotOnRoute(name: v.name, distance: lateral))
                continue
            }
            if let d = ds.first(where: { $0 >= lastDistance }) { lastDistance = d }
            else { issues.append(.viaOrderMismatch(name: v.name)) }
        }
        for i in route.points.indices.dropFirst() {
            let gap = route.points[i].distance - route.points[i - 1].distance
            if gap > 300 { issues.append(.disconnected(at: route.points[i - 1].distance, gap: gap)) }
        }
        let roadTypes: Set<String> = ["primary", "secondary", "tertiary", "residential", "unclassified", "trunk", "service"]
        let road = wayInfo.filter { roadTypes.contains($0.tags["highway"] ?? "") }.reduce(0) { $0 + ($1.toDistance - $1.fromDistance) }
        if road > 500 { issues.append(.roadSection(length: road)) }
        let names = Set(wayInfo.compactMap { $0.tags["name"] } + wayInfo.compactMap { $0.tags["ref"] })
        for p in preferred where !names.contains(where: { $0.contains(p) || p.contains($0) }) {
            issues.append(.preferredTrailNotFound(p))
        }
        for a in avoided where names.contains(where: { $0.contains(a) }) {
            issues.append(.avoidedTrailUsed(a))
        }
        let restricted = wayInfo.filter { ["no", "private"].contains($0.tags["access"] ?? "") || ["no", "private"].contains($0.tags["foot"] ?? "") || $0.tags["disused"] == "yes" }
        if let r = restricted.first {
            issues.append(.accessRestricted(r.tags.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ")))
        }
        if route.elevationCoverage < 0.95 { issues.append(.elevationIncomplete(route.elevationCoverage)) }
        return issues
    }
}
