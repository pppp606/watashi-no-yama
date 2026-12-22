import Foundation

/// GPX取り込み時に見つかった問題。UIで利用者に確認を求めるために使う。
public enum GPXImportIssue: Hashable, Sendable {
    case invalidCoordinatesRemoved(count: Int)
    case outsideJapan(count: Int)
    case duplicatePointsRemoved(count: Int)
    case spikesRemoved(count: Int)
    case elevationOutliersRemoved(count: Int)
    /// 点間が大きく離れている（切断）。at はルート上の距離
    case discontinuity(at: Double, gap: Double)
    /// 複数セグメントの接続のため、一部セグメントを逆向きにした
    case segmentReversed(index: Int)
    case elevationMissing(fraction: Double)
    /// 時刻が逆順のため反転した
    case reversedByTimestamps
    case loop
    /// 同じ道を往復・重複して通る割合
    case overlapping(fraction: Double)

    public var message: String {
        switch self {
        case .invalidCoordinatesRemoved(let n): "不正な座標 \(n) 点を除外しました"
        case .outsideJapan(let n): "日本の範囲外の座標が \(n) 点あります"
        case .duplicatePointsRemoved(let n): "重複した点 \(n) 点を除外しました"
        case .spikesRemoved(let n): "飛び値 \(n) 点を除外しました"
        case .elevationOutliersRemoved(let n): "異常な標高 \(n) 点を欠損として扱います"
        case .discontinuity(let at, let gap): "\(String(format: "%.1f", at / 1000)) km 付近で \(Int(gap)) m の途切れがあります"
        case .segmentReversed(let i): "セグメント \(i + 1) を逆向きにして接続しました"
        case .elevationMissing(let f): "標高が \(Int((f * 100).rounded()))% の点で欠けています"
        case .reversedByTimestamps: "記録時刻が逆順だったため、向きを反転しました"
        case .loop: "周回コースです（始点と終点が近い）"
        case .overlapping(let f): "同じ道を往復・重複して通る区間が約 \(Int((f * 100).rounded()))% あります"
        }
    }

    /// 利用者の確認が必要な重大な問題か
    public var needsConfirmation: Bool {
        switch self {
        case .discontinuity, .outsideJapan, .segmentReversed, .reversedByTimestamps: true
        case .elevationMissing(let f): f > 0.2
        default: false
        }
    }
}

public struct GPXImportResult: Sendable {
    public var route: Route
    public var waypoints: [Waypoint]
    public var issues: [GPXImportIssue]
    public var name: String?
    public var isLoop: Bool
    public var overlapFraction: Double
    /// 元が記録トラック（時刻付き）だったか
    public var hasTimestamps: Bool
}

public enum GPXImporter {
    public struct Options: Sendable {
        public var discontinuityThreshold: Double = 300
        public var segmentJoinTolerance: Double = 80
        public var spikeThreshold: Double = 150
        public var duplicateThreshold: Double = 0.5
        public var loopThreshold: Double = 100
        public init() {}
    }

    public static func importGPX(data: Data, fileName: String? = nil, options: Options = Options(), now: Date = Date()) throws -> GPXImportResult {
        let doc = try GPXParser.parse(data: data)
        return try importDocument(doc, fileName: fileName, options: options, now: now)
    }

    public static func importDocument(_ doc: GPXDocument, fileName: String? = nil, options: Options = Options(), now: Date = Date()) throws -> GPXImportResult {
        var issues: [GPXImportIssue] = []
        var invalid = 0
        var lines: [[GPXPoint]] = doc.allLines.map { line in
            line.filter { p in
                if p.coordinate.isValid { return true }
                invalid += 1
                return false
            }
        }.filter { !$0.isEmpty }
        if invalid > 0 { issues.append(.invalidCoordinatesRemoved(count: invalid)) }
        guard !lines.isEmpty else { throw GPXError.noPoints }

        // 時刻が逆順なら反転（記録トラック）
        let timed = lines.flatMap { $0 }.compactMap(\.time)
        let hasTimestamps = timed.count >= 2
        if hasTimestamps, let f = timed.first, let l = timed.last, l < f {
            lines = lines.reversed().map { $0.reversed() }
            issues.append(.reversedByTimestamps)
        }

        // セグメントを順に接続。前の終点に対して逆向きの方が近ければ反転する
        var merged: [GPXPoint] = lines[0]
        for (i, seg) in lines.enumerated().dropFirst() {
            guard let tail = merged.last, let head = seg.first, let segTail = seg.last else { continue }
            let dForward = Geo.distance(tail.coordinate, head.coordinate)
            let dReverse = Geo.distance(tail.coordinate, segTail.coordinate)
            var s = seg
            if !hasTimestamps && dReverse + 1 < dForward && dForward > options.segmentJoinTolerance {
                s.reverse()
                issues.append(.segmentReversed(index: i))
            }
            merged += s
        }

        // 重複点除去
        var dedup: [GPXPoint] = []
        var dupCount = 0
        for p in merged {
            if let last = dedup.last, Geo.distance(last.coordinate, p.coordinate) < options.duplicateThreshold {
                dupCount += 1
                if last.elevation == nil, let e = p.elevation { dedup[dedup.count - 1].elevation = e }
                continue
            }
            dedup.append(p)
        }
        if dupCount > 0 { issues.append(.duplicatePointsRemoved(count: dupCount)) }

        // 単独の飛び値（前後の点は近いのに、その点だけ大きく外れる）
        var spikes = 0
        var cleaned: [GPXPoint] = []
        for i in dedup.indices {
            if i > 0 && i < dedup.count - 1 {
                let a = dedup[i - 1].coordinate, b = dedup[i].coordinate, c = dedup[i + 1].coordinate
                let ab = Geo.distance(a, b), bc = Geo.distance(b, c), ac = Geo.distance(a, c)
                if ab > options.spikeThreshold && bc > options.spikeThreshold && ac < min(ab, bc) * 0.3 {
                    spikes += 1
                    continue
                }
            }
            cleaned.append(dedup[i])
        }
        if spikes > 0 { issues.append(.spikesRemoved(count: spikes)) }

        // 標高の異常値（日本の地表として不自然な値）
        var eleOutliers = 0
        for i in cleaned.indices {
            if let e = cleaned[i].elevation, !(e.isFinite && (-50...3800).contains(e)) {
                cleaned[i].elevation = nil
                eleOutliers += 1
            }
        }
        if eleOutliers > 0 { issues.append(.elevationOutliersRemoved(count: eleOutliers)) }

        let outside = cleaned.filter { !$0.coordinate.isInJapanRegion }.count
        if outside > 0 { issues.append(.outsideJapan(count: outside)) }

        let provenance = Provenance(source: "GPXファイル" + (fileName.map { "（\($0)）" } ?? ""),
                                    attribution: doc.creator, fetchedAt: now, verification: .userProvided)
        let route = Route(coordinates: cleaned.map(\.coordinate), elevations: cleaned.map(\.elevation),
                          elevationSource: .gpx, provenance: provenance)

        // 切断（点間の大きな跳び）を検出
        for i in route.points.indices.dropFirst() {
            let gap = route.points[i].distance - route.points[i - 1].distance
            if gap > options.discontinuityThreshold {
                issues.append(.discontinuity(at: route.points[i - 1].distance, gap: gap))
            }
        }

        let missing = 1 - route.elevationCoverage
        if missing > 0.01 { issues.append(.elevationMissing(fraction: missing)) }

        let isLoop = route.points.count > 2
            && Geo.distance(route.points.first!.coordinate, route.points.last!.coordinate) < options.loopThreshold
            && route.totalDistance > options.loopThreshold * 5
        if isLoop { issues.append(.loop) }

        let overlap = RouteOverlap.fraction(route: route)
        if overlap > 0.1 { issues.append(.overlapping(fraction: overlap)) }

        let wps = doc.waypoints.filter { $0.coordinate.isValid }.map { p in
            Waypoint(name: p.name ?? "地点", kind: .user, coordinate: p.coordinate, elevation: p.elevation,
                     routeDistance: nil, provenance: provenance)
        }
        return GPXImportResult(route: route, waypoints: wps, issues: issues, name: doc.name ?? doc.tracks.first?.name,
                               isLoop: isLoop, overlapFraction: overlap, hasTimestamps: hasTimestamps)
    }
}

/// 同じ道を往復・重複する割合の推定
public enum RouteOverlap {
    /// ルート上の点のうち、ルート上で separation 以上離れた別の位置と tolerance 以内に近接する点の割合
    public static func fraction(route: Route, tolerance: Double = 15, separation: Double = 300, sampleStep: Double = 25) -> Double {
        guard route.totalDistance > separation * 2 else { return 0 }
        var samples: [(Double, SIMD2<Double>)] = []
        let proj = LocalProjection(origin: route.points[0].coordinate)
        var d = 0.0
        while d <= route.totalDistance {
            if let c = route.coordinate(at: d) { samples.append((d, proj.project(c))) }
            d += sampleStep
        }
        // グリッドで近傍探索
        let cell = max(tolerance, sampleStep)
        var grid: [SIMD2<Int>: [Int]] = [:]
        for (i, s) in samples.enumerated() {
            grid[SIMD2(Int(floor(s.1.x / cell)), Int(floor(s.1.y / cell))), default: []].append(i)
        }
        var overlapped = 0
        for (dist, p) in samples {
            let key = SIMD2(Int(floor(p.x / cell)), Int(floor(p.y / cell)))
            var found = false
            outer: for dx in -1...1 { for dy in -1...1 {
                for j in grid[SIMD2(key.x + dx, key.y + dy)] ?? [] {
                    let (dj, pj) = samples[j]
                    if abs(dj - dist) >= separation {
                        let v = pj - p
                        if (v.x * v.x + v.y * v.y).squareRoot() <= max(tolerance, sampleStep * 0.6) { found = true; break outer }
                    }
                }
            }}
            if found { overlapped += 1 }
        }
        return Double(overlapped) / Double(samples.count)
    }
}
