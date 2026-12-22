import Foundation

/// 測位1回分（CoreLocation 非依存）
public struct LocationFix: Codable, Hashable, Sendable {
    public var coordinate: Coordinate
    /// 水平精度（m, 68%）。負値は無効
    public var horizontalAccuracy: Double
    public var altitude: Double?
    public var verticalAccuracy: Double?
    public var timestamp: Date
    /// 進行方位（度）。不明なら nil
    public var course: Double?
    /// 速度（m/s）。不明なら nil
    public var speed: Double?

    public init(coordinate: Coordinate, horizontalAccuracy: Double, altitude: Double? = nil, verticalAccuracy: Double? = nil,
                timestamp: Date, course: Double? = nil, speed: Double? = nil) {
        self.coordinate = coordinate
        self.horizontalAccuracy = horizontalAccuracy
        self.altitude = altitude
        self.verticalAccuracy = verticalAccuracy
        self.timestamp = timestamp
        self.course = course
        self.speed = speed
    }

    public var isUsable: Bool { horizontalAccuracy >= 0 && coordinate.isValid }
}

public struct RouteMatch: Codable, Hashable, Sendable {
    /// ルート始点からの進行距離（m）
    public var progress: Double
    /// 予定ルートからの横方向の距離（m）
    public var lateralDistance: Double
    public var segmentIndex: Int
    public var projected: Coordinate
    public var timestamp: Date
    /// 別の通過位置（往復・周回・つづら折り）とも解釈できた
    public var isAmbiguous: Bool
}

/// 現在位置を予定ルートへ投影する。
///
/// 単純な最近傍ではなく、前回の進行距離・経過時間・進行方向をコストに含めて、
/// つづら折り・往復・周回で別の通過位置へ飛ばないようにする。
public final class RouteMatcher: @unchecked Sendable {
    public struct Options: Sendable {
        /// 想定する最大の前進速度（m/s）。走っても登山道でこれを超えない
        public var maxForwardSpeed: Double = 2.5
        /// 想定する最大の後退（逆戻り）速度（m/s）
        public var maxBackwardSpeed: Double = 2.0
        public var slack: Double = 60
        public var searchRadius: Double = 250
        /// この時間以上前回照合がなければ、進行距離の制約を弱める
        public var staleAfter: TimeInterval = 20 * 60
        public init() {}
    }

    public let route: Route
    public let options: Options
    private let proj: LocalProjection
    private let pts: [SIMD2<Double>]
    private let cellSize: Double = 100
    private var grid: [SIMD2<Int>: [Int]] = [:]

    public init(route: Route, options: Options = Options()) {
        precondition(route.points.count >= 2, "ルートには2点以上が必要です")
        self.route = route
        self.options = options
        let projection = LocalProjection(origin: route.points[0].coordinate)
        self.proj = projection
        self.pts = route.points.map { projection.project($0.coordinate) }
        for i in 0..<(pts.count - 1) {
            let a = pts[i], b = pts[i + 1]
            let x0 = Int(floor(min(a.x, b.x) / cellSize)), x1 = Int(floor(max(a.x, b.x) / cellSize))
            let y0 = Int(floor(min(a.y, b.y) / cellSize)), y1 = Int(floor(max(a.y, b.y) / cellSize))
            for x in x0...x1 { for y in y0...y1 { grid[SIMD2(x, y), default: []].append(i) } }
        }
    }

    struct Candidate {
        var segment: Int
        var t: Double
        var lateral: Double
        var progress: Double
        var cost: Double
    }

    public func match(_ fix: LocationFix, previous: RouteMatch?) -> RouteMatch {
        let p = proj.project(fix.coordinate)
        let acc = max(5, fix.horizontalAccuracy)
        var cands = candidates(near: p, radius: max(options.searchRadius, acc * 3))
        if cands.isEmpty { cands = (0..<(pts.count - 1)).map { project(p, onSegment: $0) } }

        let dt = previous.map { max(0, fix.timestamp.timeIntervalSince($0.timestamp)) }
        let stale = dt.map { $0 > options.staleAfter } ?? true
        for i in cands.indices {
            var c = cands[i]
            let sigma = max(acc, 8)
            c.cost = c.lateral / sigma
            if let prev = previous, let dt, !stale {
                let delta = c.progress - prev.progress
                let fwd = options.maxForwardSpeed * dt + options.slack + acc
                let back = options.maxBackwardSpeed * dt + options.slack + acc
                if delta > fwd { c.cost += 3 + (delta - fwd) / 50 }
                else if delta < -back { c.cost += 3 + (-back - delta) / 50 }
                // 窓の中でも、前回位置に近い解釈を優先（前進をやや優先）
                c.cost += delta >= 0 ? 0.6 * delta / fwd : 1.0 * (-delta) / back
            } else if previous == nil {
                // 初回は始点に近い解釈を弱く優先（往復ルートの開始時）
                c.cost += 0.3 * c.progress / max(1, route.totalDistance)
            } else if let prev = previous {
                c.cost += 0.5 * abs(c.progress - prev.progress) / max(1, route.totalDistance)
            }
            if let course = fix.course, course >= 0, (fix.speed ?? 0) > 0.4 {
                let segBearing = bearing(ofSegment: c.segment)
                let diff = abs(Geo.signedAngle(from: segBearing, to: course))
                // 逆向きに歩いている場合は弱い罰則（逆戻り自体は許容）
                c.cost += 0.8 * (1 - cos(diff * .pi / 180)) / 2
            }
            cands[i] = c
        }
        cands.sort { $0.cost < $1.cost }
        let best = cands[0]
        // 別の通過位置の解釈が近いコストで存在するか
        let ambiguous = cands.dropFirst().contains { abs($0.progress - best.progress) > 200 && $0.cost - best.cost < 0.5 }
        let a = pts[best.segment], b = pts[best.segment + 1]
        let projected = proj.unproject(a + (b - a) * best.t)
        return RouteMatch(progress: best.progress, lateralDistance: best.lateral, segmentIndex: best.segment,
                          projected: projected, timestamp: fix.timestamp, isAmbiguous: ambiguous)
    }

    /// 最近傍の横距離のみ（逸脱判定の参考）
    public func nearestLateralDistance(to coordinate: Coordinate) -> Double {
        let p = proj.project(coordinate)
        let c = candidates(near: p, radius: options.searchRadius)
        if let m = c.map(\.lateral).min() { return m }
        return (0..<(pts.count - 1)).map { project(p, onSegment: $0).lateral }.min() ?? .infinity
    }

    private func candidates(near p: SIMD2<Double>, radius: Double) -> [Candidate] {
        let r = Int((radius / cellSize).rounded(.up))
        let cx = Int(floor(p.x / cellSize)), cy = Int(floor(p.y / cellSize))
        var seen = Set<Int>()
        var out: [Candidate] = []
        for x in (cx - r)...(cx + r) { for y in (cy - r)...(cy + r) {
            for s in grid[SIMD2(x, y)] ?? [] where !seen.contains(s) {
                seen.insert(s)
                let c = project(p, onSegment: s)
                if c.lateral <= radius { out.append(c) }
            }
        }}
        // 連続する区間で同じ通過位置を表す候補は、最も近いものだけ残す（局所最小）
        out.sort { $0.progress < $1.progress }
        var reduced: [Candidate] = []
        for c in out {
            if let last = reduced.last, c.progress - last.progress < 30 {
                if c.lateral < last.lateral { reduced[reduced.count - 1] = c }
            } else {
                reduced.append(c)
            }
        }
        return reduced
    }

    private func project(_ p: SIMD2<Double>, onSegment i: Int) -> Candidate {
        let a = pts[i], b = pts[i + 1]
        let ab = b - a
        let len2 = ab.x * ab.x + ab.y * ab.y
        var t = len2 > 0 ? ((p - a).x * ab.x + (p - a).y * ab.y) / len2 : 0
        t = min(1, max(0, t))
        let q = a + ab * t
        let v = p - q
        let lateral = (v.x * v.x + v.y * v.y).squareRoot()
        let segLen = route.points[i + 1].distance - route.points[i].distance
        return Candidate(segment: i, t: t, lateral: lateral, progress: route.points[i].distance + segLen * t, cost: 0)
    }

    private func bearing(ofSegment i: Int) -> Double {
        let v = pts[i + 1] - pts[i]
        return Geo.normalizeDegrees(atan2(v.x, v.y) * 180 / .pi)
    }
}
