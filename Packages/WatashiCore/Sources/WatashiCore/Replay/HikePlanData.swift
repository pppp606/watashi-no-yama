import Foundation

/// 端末に保存する登山計画一式（オフラインで主要機能を動かすのに必要なデータ）
public struct HikePlanData: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var createdAt: Date
    public var plannedStart: Date?
    public var sourceText: String?
    public var route: Route
    public var waypoints: [Waypoint]
    public var junctions: [Junction]
    public var pois: [PointOfInterest]
    public var transportStops: [TransportStop]
    public var plannedRests: [PlannedRest]
    public var climbOptions: ClimbDetector.Options
    /// ルート検証で見つかった問題（保存時に利用者が確認したもの）
    public var acknowledgedIssues: [String]
    public var isDemo: Bool

    public init(id: UUID = UUID(), title: String, createdAt: Date = Date(), plannedStart: Date? = nil, sourceText: String? = nil,
                route: Route, waypoints: [Waypoint] = [], junctions: [Junction] = [], pois: [PointOfInterest] = [],
                transportStops: [TransportStop] = [], plannedRests: [PlannedRest] = [],
                climbOptions: ClimbDetector.Options = .init(), acknowledgedIssues: [String] = [], isDemo: Bool = false) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.plannedStart = plannedStart
        self.sourceText = sourceText
        self.route = route
        self.waypoints = waypoints
        self.junctions = junctions
        self.pois = pois
        self.transportStops = transportStops
        self.plannedRests = plannedRests
        self.climbOptions = climbOptions
        self.acknowledgedIssues = acknowledgedIssues
        self.isDemo = isDemo
    }

    public var startName: String { waypoints.first(where: { ($0.routeDistance ?? .infinity) < 50 })?.name ?? "出発地" }
    public var endName: String {
        waypoints.first(where: { abs(($0.routeDistance ?? -1e9) - route.totalDistance) < 50 })?.name ?? "下山口"
    }
}

/// 計画から導出する解析結果（保存せず、読み込み時に再計算）
public struct PlanAnalysis: Sendable {
    public var profile: ElevationProfile
    public var segments: [RouteSegment]
    public var climbs: [ClimbSegment]
    public var restCandidates: [RestCandidate]
    public var totalAscent: Double
    public var totalDescent: Double

    public init(plan: HikePlanData) {
        profile = ElevationProfile(route: plan.route)
        segments = RouteSegment.split(profile: profile)
        climbs = ClimbDetector(options: plan.climbOptions).detect(profile: profile)
        let flats = RestCandidateFinder.estimatedFlatAreas(profile: profile, route: plan.route)
        let userSpots = plan.waypoints.filter { [.rest, .user, .hut, .shelter, .summit, .viewpoint].contains($0.kind) }.map { w in
            PointOfInterest(id: "wp-\(w.id)", name: w.name, kind: Self.poiKind(w.kind), coordinate: w.coordinate, provenance: w.provenance)
        }
        // 経由地が既知のPOIと同じ場所（100m以内）なら重複させない。既知のPOIと重複する推定平坦地も除く
        let distinctSpots = userSpots.filter { u in !plan.pois.contains { $0.kind.isRestCandidate && Geo.distance($0.coordinate, u.coordinate) < 100 } }
        let known = plan.pois + distinctSpots
        let filteredFlats = flats.filter { f in !known.contains { Geo.distance($0.coordinate, f.coordinate) < 150 } }
        restCandidates = RestCandidateFinder.candidates(route: plan.route, pois: known + filteredFlats)
        let ad = profile.ascentDescent()
        totalAscent = ad.ascent
        totalDescent = ad.descent
    }

    static func poiKind(_ k: WaypointKind) -> PointOfInterest.Kind {
        switch k {
        case .hut: .hut
        case .shelter: .shelter
        case .summit: .peak
        case .viewpoint: .viewpoint
        default: .userSpot
        }
    }
}
