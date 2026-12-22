import Foundation

/// 地図データなどから得た地点（POI）
public struct PointOfInterest: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case shelter, hut, bench, picnicTable, peak, viewpoint, toilet, drinkingWater, campSite, saddle, userSpot, flatArea

        public var label: String {
            switch self {
            case .shelter: "東屋・避難小屋"
            case .hut: "山小屋"
            case .bench: "ベンチ"
            case .picnicTable: "テーブル"
            case .peak: "山頂"
            case .viewpoint: "展望地"
            case .toilet: "トイレ"
            case .drinkingWater: "水場"
            case .campSite: "キャンプ指定地"
            case .saddle: "鞍部・峠"
            case .userSpot: "記録した地点"
            case .flatArea: "平坦地（地形から推定）"
            }
        }

        /// 休憩候補として扱うか
        public var isRestCandidate: Bool {
            switch self {
            case .toilet, .drinkingWater: false
            default: true
            }
        }
    }

    public var id: String
    public var name: String?
    public var kind: Kind
    public var coordinate: Coordinate
    /// 元データのタグ（OSM等）
    public var tags: [String: String]
    public var provenance: Provenance

    public init(id: String, name: String?, kind: Kind, coordinate: Coordinate, tags: [String: String] = [:], provenance: Provenance) {
        self.id = id
        self.name = name
        self.kind = kind
        self.coordinate = coordinate
        self.tags = tags
        self.provenance = provenance
    }
}

public struct RestCandidate: Hashable, Sendable, Identifiable {
    public var id: String { poi.id }
    public var poi: PointOfInterest
    public var routeDistance: Double
    public var lateralDistance: Double
    /// 確認済みの地点か（推定ではない）
    public var isConfirmed: Bool { poi.provenance.verification != .estimated && poi.kind != .flatArea }

    public var title: String {
        if let n = poi.name, !n.isEmpty { return "\(n)（\(poi.kind.label)）" }
        return poi.kind.label
    }
}

public enum RestCandidateFinder {
    /// ルート沿いのPOIを候補に変換する
    public static func candidates(route: Route, pois: [PointOfInterest], maxLateral: Double = 80) -> [RestCandidate] {
        guard route.points.count >= 2 else { return [] }
        var out: [RestCandidate] = []
        for p in pois where p.kind.isRestCandidate {
            let limit = p.kind == .hut ? maxLateral * 2 : maxLateral
            for d in JunctionDetector.routeDistances(near: p.coordinate, route: route, tolerance: limit) ?? [] {
                guard let c = route.coordinate(at: d) else { continue }
                let lateral = Geo.distance(c, p.coordinate)
                out.append(RestCandidate(poi: p, routeDistance: d, lateralDistance: lateral))
            }
        }
        return out.sorted { $0.routeDistance < $1.routeDistance }
    }

    /// 平滑化標高から平坦な区間を推定する（未確認の候補）
    public static func estimatedFlatAreas(profile: ElevationProfile, route: Route, minLength: Double = 60, maxGrade: Double = 0.04,
                                          minSpacing: Double = 800) -> [PointOfInterest] {
        guard profile.quality != .unavailable, profile.count > 2 else { return [] }
        var out: [PointOfInterest] = []
        var runStart: Int?
        var lastAdded = -Double.infinity
        let prov = Provenance(source: "標高データからの推定", verification: .estimated, note: "現地の状況は未確認")
        func close(_ s: Int, _ e: Int) {
            let d0 = profile.distances[s], d1 = profile.distances[e]
            guard d1 - d0 >= minLength else { return }
            let mid = (d0 + d1) / 2
            guard mid - lastAdded >= minSpacing, !profile.isInLongGap(mid), let c = route.coordinate(at: mid) else { return }
            lastAdded = mid
            out.append(PointOfInterest(id: "flat-\(Int(mid))", name: nil, kind: .flatArea, coordinate: c, provenance: prov))
        }
        for i in 1..<profile.count {
            let g = abs(profile.smoothed[i] - profile.smoothed[i - 1]) / profile.step
            if g <= maxGrade {
                if runStart == nil { runStart = i - 1 }
            } else if let s = runStart {
                close(s, i - 1)
                runStart = nil
            }
        }
        if let s = runStart { close(s, profile.count - 1) }
        return out
    }
}
