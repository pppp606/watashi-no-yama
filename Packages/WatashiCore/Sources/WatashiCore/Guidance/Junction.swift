import Foundation

/// 登山道ネットワーク上の分岐
public struct Junction: Codable, Hashable, Sendable, Identifiable {
    public struct Branch: Codable, Hashable, Sendable {
        /// 分岐点から見た方位（度）
        public var bearing: Double
        public var name: String?
        /// 行き先（道標の情報など）。分かる場合のみ
        public var destination: String?
        public init(bearing: Double, name: String? = nil, destination: String? = nil) {
            self.bearing = bearing
            self.name = name
            self.destination = destination
        }
    }

    public var id: UUID
    public var routeDistance: Double
    public var coordinate: Coordinate
    public var name: String?
    /// 予定ルート以外の道
    public var otherBranches: [Branch]
    public var provenance: Provenance
    /// 本人が現地で確認したメモ（任意）
    public var note: String?

    public init(id: UUID = UUID(), routeDistance: Double, coordinate: Coordinate, name: String? = nil,
                otherBranches: [Branch], provenance: Provenance, note: String? = nil) {
        self.id = id
        self.routeDistance = routeDistance
        self.coordinate = coordinate
        self.name = name
        self.otherBranches = otherBranches
        self.provenance = provenance
        self.note = note
    }
}

public enum TurnDirection: String, Codable, Sendable {
    case straight, slightLeft, slightRight, left, right, sharpLeft, sharpRight

    public var label: String {
        switch self {
        case .straight: "直進"
        case .slightLeft: "やや左へ"
        case .slightRight: "やや右へ"
        case .left: "左へ"
        case .right: "右へ"
        case .sharpLeft: "左へ折り返す"
        case .sharpRight: "右へ折り返す"
        }
    }

    public init(relativeAngle a: Double) {
        switch a {
        case -25...25: self = .straight
        case 25..<60: self = .slightRight
        case 60..<135: self = .right
        case 135...180: self = .sharpRight
        case -60..<(-25): self = .slightLeft
        case -135..<(-60): self = .left
        default: self = .sharpLeft
        }
    }
}

public enum JunctionInstruction: Hashable, Sendable {
    /// 方向に確信がある
    case turn(TurnDirection, otherBranches: [(direction: TurnDirection, name: String?)])
    /// 確信がない：現地の道標を確認
    case checkSignpost(reason: String)

    public static func == (l: Self, r: Self) -> Bool {
        switch (l, r) {
        case (.turn(let a, let ob), .turn(let b, let rb)):
            a == b && ob.map(\.direction) == rb.map(\.direction) && ob.map(\.name) == rb.map(\.name)
        case (.checkSignpost(let a), .checkSignpost(let b)): a == b
        default: false
        }
    }

    public func hash(into h: inout Hasher) {
        switch self {
        case .turn(let d, let ob): h.combine(d); h.combine(ob.count)
        case .checkSignpost(let r): h.combine(r)
        }
    }

    public var headline: String {
        switch self {
        case .turn(let d, _): d.label
        case .checkSignpost: "分岐・現地の道標を確認"
        }
    }
}

public enum JunctionGuidance {
    /// 予定ルートの進入・退出方位と他の道の方位から案内を作る。
    /// - 他の道と方位が近すぎる、出典が推定、ルート形状が短すぎる場合は道標確認を促す
    public static func instruction(for j: Junction, on route: Route, sampleLength: Double = 25, minSeparation: Double = 35) -> JunctionInstruction {
        if j.provenance.verification == .estimated { return .checkSignpost(reason: "分岐の情報が推定です") }
        guard j.routeDistance - sampleLength >= 0, j.routeDistance + sampleLength <= route.totalDistance,
              let here = route.coordinate(at: j.routeDistance),
              let before = route.coordinate(at: j.routeDistance - sampleLength),
              let after = route.coordinate(at: j.routeDistance + sampleLength) else {
            return .checkSignpost(reason: "ルートの端に近い分岐です")
        }
        guard !j.otherBranches.isEmpty else { return .checkSignpost(reason: "分岐の道の向きが不明です") }
        let inBearing = Geo.bearing(before, here)
        let outBearing = Geo.bearing(here, after)
        let incomingReverse = Geo.normalizeDegrees(inBearing + 180)
        // 他の道（来た道の逆方向に近いものは除外）
        let others = j.otherBranches.filter { abs(Geo.signedAngle(from: incomingReverse, to: $0.bearing)) > 20 }
        guard !others.isEmpty else { return .checkSignpost(reason: "分岐の道の向きが不明です") }
        for o in others where abs(Geo.signedAngle(from: outBearing, to: o.bearing)) < minSeparation {
            return .checkSignpost(reason: "進む道と他の道の向きが近いです")
        }
        let dir = TurnDirection(relativeAngle: Geo.signedAngle(from: inBearing, to: outBearing))
        let otherDirs = others.map { (TurnDirection(relativeAngle: Geo.signedAngle(from: inBearing, to: $0.bearing)), $0.destination ?? $0.name) }
        // 進む方向と他の道が同じ言葉になる場合は案内しない
        if otherDirs.contains(where: { $0.0 == dir }) {
            return .checkSignpost(reason: "他の道も同じ方向にあります")
        }
        return .turn(dir, otherBranches: otherDirs)
    }
}

/// 登山道ネットワーク（OSMのway列など）から、予定ルート上の分岐を検出する
public enum JunctionDetector {
    public struct Way: Sendable {
        public var coordinates: [Coordinate]
        public var name: String?
        public init(coordinates: [Coordinate], name: String? = nil) {
            self.coordinates = coordinates
            self.name = name
        }
    }

    /// - Parameters:
    ///   - onRouteTolerance: この距離以内の way の点はルート上とみなす
    ///   - branchDistance: way をこの距離たどってルートから offRouteDistance 以上離れたら別の道
    public static func detect(route: Route, ways: [Way], provenance: Provenance,
                              onRouteTolerance: Double = 6, branchDistance: Double = 50, offRouteDistance: Double = 15,
                              mergeDistance: Double = 30) -> [Junction] {
        guard route.points.count >= 2 else { return [] }
        let matcher = RouteMatcher(route: route)
        struct Hit { var routeDistance: Double; var coordinate: Coordinate; var branch: Junction.Branch }
        var hits: [Hit] = []
        for way in ways where way.coordinates.count >= 2 {
            let lateral = way.coordinates.map { matcher.nearestLateralDistance(to: $0) }
            for i in way.coordinates.indices where lateral[i] <= onRouteTolerance {
                // 両方向にたどって、ルートから離れていくか
                for dir in [-1, 1] {
                    var j = i, walked = 0.0
                    var leaves = false
                    var endpoint = way.coordinates[i]
                    while j + dir >= 0 && j + dir < way.coordinates.count && walked < branchDistance {
                        walked += Geo.distance(way.coordinates[j], way.coordinates[j + dir])
                        j += dir
                        endpoint = way.coordinates[j]
                        if lateral[j] <= onRouteTolerance { break } // まだルートに沿っている
                        if lateral[j] >= offRouteDistance { leaves = true; break }
                    }
                    guard leaves else { continue }
                    // 方位は分岐点から少し先までの向き
                    // 同じ地点を往復で2度通る場合を考慮し、ルート上の全近接位置を対象にする
                    for d in routeDistances(near: way.coordinates[i], route: route, tolerance: onRouteTolerance + 2) ?? [] {
                        hits.append(Hit(routeDistance: d, coordinate: way.coordinates[i],
                                        branch: Junction.Branch(bearing: Geo.bearing(way.coordinates[i], endpoint), name: way.name)))
                    }
                }
            }
        }
        hits.sort { $0.routeDistance < $1.routeDistance }
        var junctions: [Junction] = []
        for h in hits {
            if var last = junctions.last, h.routeDistance - last.routeDistance < mergeDistance {
                if !last.otherBranches.contains(where: { abs(Geo.signedAngle(from: $0.bearing, to: h.branch.bearing)) < 15 }) {
                    last.otherBranches.append(h.branch)
                    junctions[junctions.count - 1] = last
                }
                continue
            }
            junctions.append(Junction(routeDistance: h.routeDistance, coordinate: h.coordinate, otherBranches: [h.branch], provenance: provenance))
        }
        return junctions
    }

    /// ルート上で座標に近い全ての通過位置（往復・周回対策）。
    /// 連続して tolerance 内にある区間をひとまとまりとし、その中で最も近い位置を返す
    static func routeDistances(near c: Coordinate, route: Route, tolerance: Double) -> [Double]? {
        let proj = LocalProjection(origin: c)
        var out: [Double] = []
        var best: (lateral: Double, distance: Double)?
        var lastHitIndex = -2
        for i in 0..<(route.points.count - 1) {
            let a = proj.project(route.points[i].coordinate), b = proj.project(route.points[i + 1].coordinate)
            let ab = b - a
            let len2 = ab.x * ab.x + ab.y * ab.y
            var t = len2 > 0 ? (-(a.x * ab.x + a.y * ab.y)) / len2 : 0
            t = min(1, max(0, t))
            let q = a + ab * t
            let lateral = (q.x * q.x + q.y * q.y).squareRoot()
            guard lateral <= tolerance else { continue }
            let d = route.points[i].distance + (route.points[i + 1].distance - route.points[i].distance) * t
            if i == lastHitIndex + 1, let b0 = best {
                if lateral < b0.lateral { best = (lateral, d) }
            } else {
                if let b0 = best { out.append(b0.distance) }
                best = (lateral, d)
            }
            lastHitIndex = i
        }
        if let b0 = best { out.append(b0.distance) }
        return out.isEmpty ? nil : out
    }
}

/// 次の分岐
public struct UpcomingJunction: Hashable, Sendable {
    public var junction: Junction
    public var distanceAhead: Double
    public var instruction: JunctionInstruction

    public static func next(after progress: Double, junctions: [Junction], route: Route, passedTolerance: Double = 15) -> UpcomingJunction? {
        guard let j = junctions.filter({ $0.routeDistance > progress - passedTolerance })
            .min(by: { $0.routeDistance < $1.routeDistance }) else { return nil }
        return UpcomingJunction(junction: j, distanceAhead: max(0, j.routeDistance - progress),
                                instruction: JunctionGuidance.instruction(for: j, on: route))
    }
}

/// ルート上の通過位置の検索（公開API）
public enum RoutePlacement {
    /// 座標から tolerance 以内にあるルート上の全通過位置（m）。往復・周回では複数
    public static func routeDistances(near c: Coordinate, route: Route, tolerance: Double) -> [Double]? {
        JunctionDetector.routeDistances(near: c, route: route, tolerance: tolerance)
    }
}
