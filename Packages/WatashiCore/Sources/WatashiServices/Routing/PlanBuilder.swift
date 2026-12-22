import Foundation
import WatashiCore

/// 地名1つの解決状況
public struct PlaceResolution: Hashable, Sendable, Identifiable {
    public enum Status: Hashable, Sendable { case resolved, ambiguous, notFound }
    public var id: String { "\(role)-\(place.name)" }
    public var place: PlanIntent.Place
    /// "start" / "via0" / "end"
    public var role: String
    public var candidates: [ResolvedPlace]
    public var selected: ResolvedPlace?
    /// 検索の補足（OSM検索の失敗理由など）
    public var note: String? = nil
    /// LLM が選んだ（利用者の確認前）
    public var suggested = false
    public init(place: PlanIntent.Place, role: String, candidates: [ResolvedPlace], selected: ResolvedPlace?, note: String? = nil) {
        self.place = place
        self.role = role
        self.candidates = candidates
        self.selected = selected
        self.note = note
    }
    public var status: Status {
        if selected != nil { return .resolved }
        return candidates.isEmpty ? .notFound : .ambiguous
    }
}

/// 計画のプレビュー（保存前に利用者が確認する）
public struct PlanDraft: Sendable {
    public var title: String
    public var intent: PlanIntent?
    public var resolutions: [PlaceResolution]
    public var route: Route
    public var wayInfo: [WayInfo]
    public var waypoints: [Waypoint]
    public var junctions: [Junction]
    public var pois: [PointOfInterest]
    public var issues: [RouteCheckIssue]
    public var notes: [String]
    public var sources: [Provenance]
    public var plannedStart: Date?

    public init(title: String, intent: PlanIntent?, resolutions: [PlaceResolution], route: Route, wayInfo: [WayInfo], waypoints: [Waypoint],
                junctions: [Junction], pois: [PointOfInterest], issues: [RouteCheckIssue], notes: [String], sources: [Provenance], plannedStart: Date?) {
        self.title = title
        self.intent = intent
        self.resolutions = resolutions
        self.route = route
        self.wayInfo = wayInfo
        self.waypoints = waypoints
        self.junctions = junctions
        self.pois = pois
        self.issues = issues
        self.notes = notes
        self.sources = sources
        self.plannedStart = plannedStart
    }
}

/// 自然言語の計画 → 実在の地点 → 実在の登山道に基づくルート候補。
/// LLMは地名の抽出のみに使い、座標・経路は地名検索と経路探索エンジンから得る。
public struct PlanBuilder: Sendable {
    public let engine: RouteEngine
    public let places: PlaceSearch
    public let overpass: OverpassService
    public let dem: DEMElevationService
    /// 国土地理院に無い地名の補完（Apple マップ）。nil なら使わない
    public let mapKit: MapKitPlaceSearch?

    public init(engine: RouteEngine, places: PlaceSearch, overpass: OverpassService, dem: DEMElevationService,
                mapKit: MapKitPlaceSearch? = MapKitPlaceSearch()) {
        self.engine = engine
        self.places = places
        self.overpass = overpass
        self.dem = dem
        self.mapKit = mapKit
    }

    /// 周辺に限った補完検索：Apple マップ → OSM の順。名前が一致するものを優先し、
    /// 表記が近いだけの候補（例：「平標登山口」に対する「平標山登山口」）は自動選択しない
    func searchNearby(_ name: String, in area: BoundingBox, useOSM: Bool = true) async -> (candidates: [ResolvedPlace], note: String?) {
        var notes: [String] = []
        var near: [ResolvedPlace] = []
        if let mapKit {
            do {
                let found = try await mapKit.search(name, in: area)
                let exact = found.filter { Self.sameName($0.name, name) }
                if !exact.isEmpty { return (Array(exact.prefix(10)), nil) }
                near = found
            } catch {
                notes.append("Apple マップ失敗：\(error.localizedDescription)")
            }
        }
        if useOSM { do {
            let found = try await overpass.searchName(name, near: area)
            if !found.isEmpty { return (Array(found.prefix(10)), notes.isEmpty ? nil : notes.joined(separator: "。")) }
        } catch {
            notes.append("OSM失敗：\(error.localizedDescription)")
        } }
        if !near.isEmpty { notes.append("近い名前の候補") }
        return (Array(near.prefix(10)), notes.isEmpty ? nil : notes.joined(separator: "。"))
    }

    /// 同じ地点の名前とみなす（完全一致、または「駅」「バス停」「停留所」の有無だけの違い）
    public static func sameName(_ a: String, _ b: String) -> Bool {
        func norm(_ s: String) -> String {
            var t = s.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "　", with: "")
            for suffix in ["バス停留所", "停留所", "バス停", "駅"] where t.hasSuffix(suffix) && t.count > suffix.count {
                t.removeLast(suffix.count)
                break
            }
            return t
        }
        return norm(a) == norm(b)
    }

    /// 国土地理院の検索結果のうち、名前が合うものだけを残す（完全一致を優先、なければ前方一致）。
    /// 地名検索は住所の一部だけ一致した結果（例：「小仏バス停」に対する「奈良県東吉野村小」）も返すため、それは除く
    static func matching(_ found: [ResolvedPlace], _ name: String) -> [ResolvedPlace] {
        // 完全一致 →「駅」「バス停」の有無だけの違い → 前方一致 の順（「高尾山」に「高尾山駅」を混ぜない）
        let exact = found.filter { $0.name == name }
        if !exact.isEmpty { return exact }
        // 「高尾駅」で地名の「高尾」（全国に多数）を拾わない：駅・バス停の検索は Apple マップ・OSM に任せる
        let suffixes = ["バス停留所", "停留所", "バス停", "駅"]
        let queryIsStop = suffixes.contains { name.hasSuffix($0) }
        let same = found.filter { r in sameName(r.name, name) && (!queryIsStop || suffixes.contains { r.name.hasSuffix($0) }) }
        if !same.isEmpty { return same }
        // 入力より長い名前だけ（「小仏」→「小仏峠」）。短い名前（「高尾山口駅」→「高尾山」）は別の地点のことが多い
        return found.filter { $0.name.hasPrefix(name) }
    }

    /// 周辺の地点が一つも特定できないときに Apple マップで探す範囲（日本全体）
    static let japan = BoundingBox(minLatitude: 20, minLongitude: 122, maxLatitude: 46, maxLongitude: 154)

    /// 地名を候補へ解決し、確実なものだけ自動選択する
    public func resolve(_ intent: PlanIntent) async -> [PlaceResolution] {
        var list: [(PlanIntent.Place, String)] = [(intent.start, "start")]
        list += intent.via.enumerated().map { ($0.element, "via\($0.offset)") }
        if !intent.isRoundTrip || intent.end.name != intent.start.name { list.append((intent.end, "end")) }
        var out: [PlaceResolution] = []
        for (place, role) in list {
            let found = (try? await places.search(place.name)) ?? []
            let c = Self.matching(found, place.name)
            out.append(PlaceResolution(place: place, role: role, candidates: Array(c.prefix(1000)), selected: c.count == 1 ? c[0] : nil))
        }
        out = Self.autoSelect(out)
        // 国土地理院に無い地点（バス停・登山口など）は、特定できた地点の周辺20kmに限って Apple マップ・OSM で探す
        let known = out.compactMap(\.selected?.coordinate) + out.filter { $0.selected == nil }.flatMap { $0.candidates.count <= 3 ? $0.candidates.map(\.coordinate) : [] }
        // 一つも特定できなければ、日本全体を Apple マップだけで探す（OSM は範囲が広すぎるため使わない）
        let nearArea = BoundingBox(known)?.expanded(byMeters: 20_000)
        do {
            let area = nearArea ?? Self.japan
            for i in out.indices where out[i].candidates.isEmpty {
                let r = await searchNearby(out[i].place.name, in: area, useOSM: nearArea != nil)
                out[i].candidates = r.candidates
                let same = r.candidates.filter { Self.sameName($0.name, out[i].place.name) }
                out[i].selected = same.count == 1 ? same[0] : nil
                out[i].note = r.note
            }
            out = Self.autoSelect(out)
            // 同名の候補が多く決まらない地点（「高尾」など）は、周辺の Apple マップの結果（高尾駅・高尾山など）も候補の先頭に加える
            if let mapKit {
                for i in out.indices where out[i].selected == nil && out[i].candidates.count > 1 {
                    guard let found = try? await mapKit.search(out[i].place.name, in: area), !found.isEmpty else { continue }
                    let extra = found.prefix(5).filter { f in !out[i].candidates.contains { Geo.distance($0.coordinate, f.coordinate) < 100 } }
                    out[i].candidates = Array(extra) + out[i].candidates
                }
            }
        }
        return Self.prune(out)
    }

    /// 日帰りの山行で同じ計画に入るとは考えにくい候補の距離
    public static let pruneRadius = 30_000.0

    /// 決まらない地点の候補から、他の地点から遠いもの（全国の同名の地名など）を除く。
    /// 基準は他の地点の確定位置。どれも確定していなければ他の地点の候補。全部除かれる場合は除かない
    public static func prune(_ rs: [PlaceResolution], radius: Double = pruneRadius) -> [PlaceResolution] {
        var rs = rs
        for i in rs.indices where rs[i].selected == nil && rs[i].candidates.count > 1 {
            let others = rs.indices.filter { $0 != i }
            var anchors = others.compactMap { rs[$0].selected?.coordinate }
            if anchors.isEmpty { anchors = others.flatMap { rs[$0].candidates.map(\.coordinate) } }
            guard !anchors.isEmpty else { continue }
            let kept = rs[i].candidates.filter { c in anchors.contains { Geo.distance($0, c.coordinate) <= radius } }
            if !kept.isEmpty { rs[i].candidates = kept }
        }
        return rs
    }

    /// 表記を変えた再検索。国土地理院で見つからなければ、他の地点の周辺20kmを Apple マップ・OSM で探す
    public func search(_ name: String, near others: [Coordinate]) async -> (candidates: [ResolvedPlace], note: String?) {
        let found = (try? await places.search(name)) ?? []
        let c = Self.matching(found, name)
        if !c.isEmpty {
            // 周辺の地点があれば、遠い候補を除いて近い順に並べる
            if let center = others.first {
                let near = c.filter { r in others.contains { Geo.distance($0, r.coordinate) <= Self.pruneRadius } }
                return (Array((near.isEmpty ? c : near).sorted { Geo.distance($0.coordinate, center) < Geo.distance($1.coordinate, center) }.prefix(10)), nil)
            }
            return (Array(c.prefix(10)), nil)
        }
        guard let area = BoundingBox(others)?.expanded(byMeters: 20_000) else {
            return await searchNearby(name, in: Self.japan, useOSM: false)
        }
        return await searchNearby(name, in: area)
    }

    /// 同名の候補が複数あるとき、ルート上で前後の確定済み地点に明らかに近い候補だけを自動選択する。
    /// 候補は近い順に並べ替え、表示用に10件までに絞る（確定済みの地点が無ければそのまま）
    public static func autoSelect(_ rs: [PlaceResolution]) -> [PlaceResolution] {
        var rs = rs
        for _ in 0..<3 {
            var changed = false
            for i in rs.indices where rs[i].selected == nil && rs[i].candidates.count > 1 {
                let refs = neighbors(rs, i)
                guard !refs.isEmpty else { continue }
                // 前後どちらも確定していれば「寄り道の長さ」、片方だけならその地点からの距離
                let d: (ResolvedPlace) -> Double = { c in
                    if refs.count == 2 {
                        return Geo.distance(refs[0], c.coordinate) + Geo.distance(c.coordinate, refs[1]) - Geo.distance(refs[0], refs[1])
                    }
                    return refs.map { Geo.distance(c.coordinate, $0) }.min()!
                }
                let sorted = rs[i].candidates.map { ($0, d($0)) }.sorted { $0.1 < $1.1 }
                rs[i].candidates = sorted.map(\.0)
                // 寄り道は短いほど確からしい（3km未満、次点は3倍以上かつ2km以上長い）。距離のみなら6km未満（10km先の同名の地名を選ばないため）、次点は3倍以上かつ5km以上遠い
                let clear = refs.count == 2
                    ? sorted[0].1 < 3_000 && sorted[1].1 > max(sorted[0].1 * 3, sorted[0].1 + 2_000)
                    : sorted[0].1 < 6_000 && sorted[1].1 > max(sorted[0].1 * 3, sorted[0].1 + 5_000)
                if clear {
                    rs[i].selected = sorted[0].0
                    changed = true
                }
            }
            if !changed { break }
        }
        for i in rs.indices { rs[i].candidates = Array(rs[i].candidates.prefix(10)) }
        return rs
    }

    /// ルート順で直前・直後の確定済み地点（無ければ確定済み全体の重心）
    static func neighbors(_ rs: [PlaceResolution], _ i: Int) -> [Coordinate] {
        let prev = rs[..<i].last { $0.selected != nil }?.selected?.coordinate
        let next = rs[(i + 1)...].first { $0.selected != nil }?.selected?.coordinate
        let adj = [prev, next].compactMap { $0 }
        if !adj.isEmpty { return adj }
        return BoundingBox(rs.compactMap(\.selected?.coordinate)).map { [$0.center] } ?? []
    }

    /// OSM（分岐・休憩候補）を取得できなかったときの注記。後から再取得できることを示す
    public static let osmFailurePrefix = "休憩候補の取得失敗"
    public static func osmFailureNote(_ error: Error) -> String {
        "\(osmFailurePrefix)：\(error.localizedDescription)"
    }

    /// 再取得のとき、分岐を Overpass の結果で置き換えてよいか（端末内の地図データから検出した分岐は残す）
    public static func shouldReplaceJunctions(_ current: [Junction]) -> Bool {
        current.isEmpty || current.allSatisfy { $0.provenance.source.hasPrefix("OpenStreetMap（Overpass") }
    }

    public enum BuildError: Error, LocalizedError {
        case unresolved([String])
        public var errorDescription: String? {
            if case .unresolved(let n) = self { return "地点を特定できません：\(n.joined(separator: "、"))。候補を選ぶか、GPXを取り込んでください" }
            return nil
        }
    }

    /// 選択済みの地点で経路を探索し、標高・POI・分岐・検証結果を付ける
    public func build(title: String, intent: PlanIntent?, resolutions: [PlaceResolution]) async throws -> PlanDraft {
        let unresolved = resolutions.filter { $0.selected == nil }.map(\.place.name)
        guard unresolved.isEmpty else { throw BuildError.unresolved(unresolved) }
        var points = resolutions.compactMap(\.selected)
        if let intent, intent.isRoundTrip, let first = points.first { points.append(first) }
        let parsed = try await engine.route(through: points.map(\.coordinate))
        var route = parsed.route
        var notes: [String] = []
        var sources: [Provenance] = [route.provenance] + points.map(\.provenance)

        // 標高：国土地理院DEMで置き換え（取得できない点は経路探索の標高を残す）
        do {
            try await dem.prefetch(route: route)
            let (r, filled, failed) = dem.apply(to: route, policy: .replaceAll)
            if Double(filled) / Double(max(1, route.points.count)) >= 0.9 {
                route = r
                sources.append(Provenance(source: "国土地理院 標高タイル", url: "https://maps.gsi.go.jp/development/ichiran.html",
                                          attribution: GSIDEM.attribution, fetchedAt: Date(), verification: .unverified))
            } else {
                notes.append("DEM取得不可 \(failed)点")
            }
        } catch {
            notes.append("DEM取得失敗：\(error.localizedDescription)")
        }

        // POI・登山道ネットワーク（分岐の検出用）
        var pois: [PointOfInterest] = []
        var junctions: [Junction] = []
        // 分岐は端末内の地図データ（経路探索と同じ OSM データ）から検出する。通信しないので混雑で失敗しない
        let networkProvenance = Provenance(source: "OpenStreetMap（BRouter 地図データ・端末内）", attribution: OverpassService.attribution,
                                           fetchedAt: route.provenance.fetchedAt, verification: .unverified)
        if let ways = parsed.network, !ways.isEmpty {
            junctions = JunctionDetector.detect(route: route, ways: ways, provenance: networkProvenance)
            sources.append(networkProvenance)
        }
        // 休憩候補（と、地図データから分岐が得られない場合の分岐）は Overpass から取得する
        do {
            let e = try await overpass.enrich(route: route)
            pois = e.pois
            if parsed.network?.isEmpty ?? true { junctions = e.junctions }
            sources.append(e.provenance)
        } catch {
            notes.append(Self.osmFailureNote(error))
        }

        // 地点をルートへ投影
        var waypoints: [Waypoint] = []
        for (i, p) in points.enumerated() {
            let near = RoutePlacement.routeDistances(near: p.coordinate, route: route, tolerance: 200)
            let d = i == 0 ? near?.first : (i == points.count - 1 ? near?.last : near?.first)
            let kind: WaypointKind
            switch resolutions[safe: i]?.place.kind {
            case .summit: kind = .summit
            case .pass: kind = .pass
            case .hut: kind = .hut
            case .busStop: kind = .busStop
            case .station: kind = .station
            default: kind = i == 0 ? .trailhead : .other
            }
            waypoints.append(Waypoint(name: resolutions[safe: i]?.place.name ?? p.name, kind: kind, coordinate: p.coordinate,
                                      routeDistance: d ?? (i == 0 ? 0 : route.totalDistance), provenance: p.provenance))
        }
        if let intent, intent.isRoundTrip, let first = waypoints.first {
            var back = first
            back.id = UUID()
            back.routeDistance = route.totalDistance
            waypoints.append(back)
        }

        let prefs = intent?.trailPreferences ?? []
        var issues = RouteChecker.check(route: route, via: points.dropFirst().dropLast().map { ($0.name, $0.coordinate) },
                                        wayInfo: parsed.wayInfo, preferred: prefs.filter(\.use).map(\.name),
                                        avoided: prefs.filter { !$0.use }.map(\.name))
        if junctions.isEmpty { notes.append("分岐なし") }
        if (intent?.ambiguities.isEmpty == false) { notes += intent!.ambiguities.map { "確認：\($0)" } }
        issues.sort { $0.isBlocking && !$1.isBlocking }
        return PlanDraft(title: title, intent: intent, resolutions: resolutions, route: route, wayInfo: parsed.wayInfo,
                         waypoints: waypoints, junctions: junctions, pois: pois, issues: issues, notes: notes,
                         sources: sources, plannedStart: intent.flatMap(PlanIntentValidator.startDate))
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
