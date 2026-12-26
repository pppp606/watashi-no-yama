import Foundation
import SeriesShared
import Testing
@testable import WatashiServices
@testable import WatashiCore

/// 実サービスへの接続テスト。WATASHI_LIVE=1 のときだけ実行する（外部サービスへの負荷を避ける）。
/// APIキーは環境変数 ANTHROPIC_API_KEY / OPENAI_API_KEY から読み、出力しない。
enum Live {
    /// 有効なら、実際に呼んだ分を利用の記録に書く（定期点検では SERIES_CONTAINER_DIR で帳簿に向き、1日の上限に数える）
    static let enabled: Bool = {
        let on = ProcessInfo.processInfo.environment["WATASHI_LIVE"] == "1"
        if on {
            LLMUsageSink.sink = { u in
                SeriesUsageLog.append(SeriesUsage(at: Date(), app: "私の山（テスト）", model: u.model, input: u.input,
                                                  cacheRead: u.cacheRead, cacheWrite: u.cacheWrite, output: u.output))
            }
        }
        return on
    }()
    /// 端末内 BRouter の地図データ（WATASHI_BROUTER_SEGMENTS があればそこ、無ければ一時フォルダに取得）
    static var segments: SegmentStore {
        let env = ProcessInfo.processInfo.environment["WATASHI_BROUTER_SEGMENTS"]
        return SegmentStore(directory: URL(fileURLWithPath: env ?? NSTemporaryDirectory() + "watashi-segments"))
    }

    static func key(_ name: String) -> String? {
        ProcessInfo.processInfo.environment[name].flatMap { $0.isEmpty ? nil : $0 }
    }
    static let planText = "陣馬高原下から陣馬山、一ノ尾根ではなく予定した縦走路を通って景信山、城山、高尾山へ行き、6号路で下山したい。朝8時に登り始める"
}

@Suite("実サービス接続", .enabled(if: Live.enabled), .serialized)
struct LiveTests {
    @Test func anthropicModelsAndStructuredPlan() async throws {
        let key = try #require(Live.key("ANTHROPIC_API_KEY"))
        let client = AnthropicClient(apiKey: key)
        let models = try await client.listModels()
        #expect(!models.isEmpty)
        let model = models.contains { $0.id == AnthropicClient.suggestedModel } ? AnthropicClient.suggestedModel : models[0].id
        print("[live] Anthropic models: \(models.count), using \(model)")
        let intent = try await PlanInterpreter(client: client, model: model).interpret(Live.planText)
        print("[live] Anthropic intent: start=\(intent.start.name) via=\(intent.via.map(\.name)) end=\(intent.end.name) prefs=\(intent.trailPreferences.map { "\($0.name):\($0.use)" }) time=\(intent.startTime ?? "-") amb=\(intent.ambiguities)")
        #expect(intent.start.name.contains("陣馬"))
        #expect(intent.startTime == "08:00")
        #expect(intent.trailPreferences.contains { $0.name.contains("一ノ尾根") && !$0.use })
    }

    @Test func openAIModelsAndStructuredPlan() async throws {
        let key = try #require(Live.key("OPENAI_API_KEY"))
        let client = OpenAIClient(apiKey: key)
        let models = try await client.listModels()
        #expect(!models.isEmpty)
        let model = ProcessInfo.processInfo.environment["OPENAI_MODEL"] ?? Self.pickOpenAIModel(models.map(\.id))
        print("[live] OpenAI models: \(models.count), using \(model)")
        let intent = try await PlanInterpreter(client: client, model: model).interpret(Live.planText)
        print("[live] OpenAI intent: start=\(intent.start.name) via=\(intent.via.map(\.name)) end=\(intent.end.name) prefs=\(intent.trailPreferences.map { "\($0.name):\($0.use)" }) time=\(intent.startTime ?? "-")")
        #expect(intent.start.name.contains("陣馬"))
        #expect(intent.trailPreferences.contains { $0.name.contains("6号路") && $0.use })
    }

    /// 一覧から、構造化出力に対応する汎用チャットモデルらしいものを選ぶ（テスト専用の簡易選択）
    static func pickOpenAIModel(_ ids: [String]) -> String {
        let chat = ids.filter { $0.hasPrefix("gpt-") && !$0.contains("audio") && !$0.contains("realtime") && !$0.contains("image")
            && !$0.contains("transcribe") && !$0.contains("tts") && !$0.contains("search") && !$0.contains("codex") && !$0.contains("instruct") }
        let mini = chat.filter { $0.contains("mini") && !$0.contains("nano") }
        return (mini.sorted().last ?? chat.sorted().last) ?? ids[0]
    }

    @Test func invalidKeyIsUnauthorized() async {
        await #expect(throws: LLMError.unauthorized) { try await AnthropicClient(apiKey: "sk-ant-invalid").listModels() }
        await #expect(throws: LLMError.unauthorized) { try await OpenAIClient(apiKey: "sk-invalid").listModels() }
    }

    /// 実データでのルート検証：高尾山口駅 → 高尾山（6号路経由、BRouter）＋国土地理院DEM＋OSM
    @Test func realRouteTakaoViaBRouterGSIAndOSM() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("live-tiles")
        let store = TileStore(root: dir)
        let builder = PlanBuilder(engine: OnDeviceBRouterEngine(segments: Live.segments), places: GSIPlaceSearch(), overpass: OverpassService(),
                                  dem: DEMElevationService(store: store))
        let p = Provenance(source: "テスト入力", verification: .userProvided)
        // 高尾山口駅付近 → 6号路の途中（琵琶滝付近）→ 高尾山山頂（座標は地理院地図で確認した値）
        let station = ResolvedPlace(id: "s", query: "高尾山口", name: "高尾山口", coordinate: Coordinate(latitude: 35.6323, longitude: 139.2700), provenance: p)
        let biwa = ResolvedPlace(id: "b", query: "琵琶滝", name: "琵琶滝", coordinate: Coordinate(latitude: 35.6287, longitude: 139.2569), provenance: p)
        let summit = ResolvedPlace(id: "t", query: "高尾山", name: "高尾山", coordinate: Coordinate(latitude: 35.6251, longitude: 139.2437), provenance: p)
        let rs = [
            PlaceResolution(place: .init(name: "高尾山口", kind: .station), role: "start", candidates: [station], selected: station),
            PlaceResolution(place: .init(name: "琵琶滝", kind: .other), role: "via0", candidates: [biwa], selected: biwa),
            PlaceResolution(place: .init(name: "高尾山", kind: .summit), role: "end", candidates: [summit], selected: summit),
        ]
        let draft = try await builder.build(title: "高尾山 6号路", intent: nil, resolutions: rs)
        let plan = HikePlanData(title: draft.title, route: draft.route, waypoints: draft.waypoints, junctions: draft.junctions, pois: draft.pois)
        let a = PlanAnalysis(plan: plan)
        let pred = ETAPredictor.predict(.init(segments: a.segments, profile: .generic, progress: 0, now: Date()))
        print("[live] route \(Int(draft.route.totalDistance))m, points \(draft.route.points.count), ascent \(Int(a.totalAscent))m, climbs \(a.climbs.count), junctions \(draft.junctions.count), pois \(draft.pois.count), rest \(a.restCandidates.count), generic time \(Int(pred.remainingSeconds / 60))min")
        print("[live] elevation sources: \(Set(draft.route.points.map(\.elevationSource.rawValue))) quality \(a.profile.quality)")
        print("[live] trail names: \(Set(draft.wayInfo.compactMap { $0.tags["name"] }))")
        print("[live] issues: \(draft.issues.map(\.message)) notes: \(draft.notes)")
        // 高尾山口駅(約200m)から山頂(599m)。距離はおよそ3〜5km
        #expect((2500...6000).contains(draft.route.totalDistance))
        #expect((300...600).contains(a.totalAscent))
        #expect(draft.route.points.allSatisfy { $0.elevation != nil })
        #expect(a.profile.quality == .good)
        if let top = draft.route.points.last?.elevation { #expect((560...610).contains(top)) }
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func gsiPlaceSearchFindsJinba() async throws {
        let r = try await GSIPlaceSearch().search("陣馬山")
        print("[live] 陣馬山 candidates: \(r.map { "\($0.name) \($0.coordinate.latitude),\($0.coordinate.longitude)" })")
        #expect(r.contains { $0.name == "陣馬山" && abs($0.coordinate.latitude - 35.652) < 0.02 })
    }
}

@Suite("実通信：地名解決", .enabled(if: ProcessInfo.processInfo.environment["WATASHI_LIVE"] == "1"))
struct LivePlaceResolutionTests {
    @Test("平標山・仙ノ倉山・平標登山口（国土地理院＋OSMの補完）")
    func tairappyo() async throws {
        let http = URLSessionHTTPClient()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let builder = PlanBuilder(engine: OnDeviceBRouterEngine(segments: SegmentStore(directory: dir)), places: GSIPlaceSearch(http: http),
                                  overpass: OverpassService(http: http), dem: DEMElevationService(store: TileStore(root: dir), http: http))
        let intent = PlanIntent(title: "平標山・仙ノ倉山", start: .init(name: "平標登山口", kind: .trailhead),
                                via: [.init(name: "平標山", kind: .summit), .init(name: "仙ノ倉山", kind: .summit)],
                                end: .init(name: "平標登山口", kind: .trailhead), isRoundTrip: true, trailPreferences: [],
                                date: nil, dateExpression: nil, startTime: nil, returnTransport: nil,
                                notes: [], ambiguities: [])
        let rs = await builder.resolve(intent)
        for r in rs {
            print("[resolve] \(r.role) \(r.place.name): \(r.status) selected=\(r.selected.map { "\($0.name) \($0.coordinate.latitude),\($0.coordinate.longitude) [\($0.provenance.source)] \($0.detail ?? "")" } ?? "-") candidates=\(r.candidates.map(\.name)) note=\(r.note ?? "-")")
        }
        #expect(rs.first { $0.place.name == "平標山" }?.selected != nil)
        #expect(rs.first { $0.place.name == "仙ノ倉山" }?.selected != nil)
        #expect(rs.first { $0.place.name == "平標登山口" }?.candidates.isEmpty == false)
    }

    /// 国土地理院に無い地名だけの計画（周辺に確定した地点が無い）でも、Apple マップで日本全体から探す。
    /// 地名検索の住所の部分一致（「奈良県東吉野村小」）は候補にしない
    @Test("小仏バス停〜小仏城山（国土地理院に無い地名だけ）")
    func kobotoke() async throws {
        let http = URLSessionHTTPClient()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let builder = PlanBuilder(engine: OnDeviceBRouterEngine(segments: SegmentStore(directory: dir)), places: GSIPlaceSearch(http: http),
                                  overpass: OverpassService(http: http), dem: DEMElevationService(store: TileStore(root: dir), http: http))
        let intent = PlanIntent(title: "小仏城山", start: .init(name: "小仏バス停", kind: .busStop),
                                via: [.init(name: "小仏城山", kind: .summit)],
                                end: .init(name: "小仏バス停", kind: .busStop), isRoundTrip: true, trailPreferences: [],
                                date: nil, dateExpression: nil, startTime: nil, returnTransport: nil,
                                notes: [], ambiguities: [])
        let rs = await builder.resolve(intent)
        for r in rs {
            print("[resolve] \(r.role) \(r.place.name): selected=\(r.selected.map { "\($0.name) \($0.coordinate.latitude),\($0.coordinate.longitude) [\($0.provenance.source)]" } ?? "-") candidates=\(r.candidates.prefix(5).map(\.name)) note=\(r.note ?? "-")")
        }
        #expect(rs.allSatisfy { $0.candidates.allSatisfy { !$0.name.contains("奈良") } })
        let bus = try #require(rs.first { $0.place.name == "小仏バス停" }?.selected)
        #expect(Geo.distance(bus.coordinate, Coordinate(latitude: 35.6397, longitude: 139.2321)) < 500)
        let peak = try #require(rs.first { $0.place.name == "小仏城山" }?.selected)
        #expect(Geo.distance(peak.coordinate, Coordinate(latitude: 35.6298, longitude: 139.2211)) < 500)
        // 表記を変えた再検索も同じ（周辺の地点なし）
        let again = await builder.search("小仏バス停", near: [])
        print("[search] \(again.candidates.map { "\($0.name) \($0.coordinate.latitude),\($0.coordinate.longitude)" }) \(again.note ?? "")")
        #expect(again.candidates.contains { $0.name == "小仏" })
    }
}


@Suite("実通信：文章から計画まで", .enabled(if: Live.enabled), .serialized)
struct LiveEndToEndTests {
    /// 文章 → LLM（Anthropic）→ 地名解決 → 端末内の経路探索 → 標高 → OSM → 検証 を通す
    func run(_ text: String) async throws -> PlanDraft {
        let key = try #require(Live.key("ANTHROPIC_API_KEY"))
        let intent = try await PlanInterpreter(client: AnthropicClient(apiKey: key), model: AnthropicClient.suggestedModel).interpret(text)
        print("[e2e] intent: start=\(intent.start.name) via=\(intent.via.map(\.name)) end=\(intent.end.name) round=\(intent.isRoundTrip) prefs=\(intent.trailPreferences.map { "\($0.name):\($0.use)" }) time=\(intent.startTime ?? "-") return=\(intent.returnTransport.map { "\($0.stopName ?? "-")/\($0.mustCatchLastService)" } ?? "-") amb=\(intent.ambiguities)")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("live-e2e-tiles")
        let builder = PlanBuilder(engine: OnDeviceBRouterEngine(segments: Live.segments), places: GSIPlaceSearch(), overpass: OverpassService(),
                                  dem: DEMElevationService(store: TileStore(root: dir)))
        let rs = await builder.resolve(intent)
        for r in rs { print("[e2e] place \(r.role) \(r.place.name): \(r.status) \(r.selected.map { "\($0.name) [\($0.provenance.source)] \($0.detail ?? "")" } ?? "") candidates=\(r.candidates.count) \(r.note ?? "")") }
        let draft = try await builder.build(title: intent.title, intent: intent, resolutions: rs)
        let plan = HikePlanData(title: draft.title, route: draft.route, waypoints: draft.waypoints, junctions: draft.junctions, pois: draft.pois)
        let a = PlanAnalysis(plan: plan)
        let pred = ETAPredictor.predict(.init(segments: a.segments, profile: .generic, progress: 0, now: Date()))
        print("[e2e] route \(String(format: "%.1f", draft.route.totalDistance / 1000))km ascent \(Int(a.totalAscent))m climbs \(a.climbs.count) junctions \(draft.junctions.count) pois \(draft.pois.count) rest \(a.restCandidates.count) generic \(Int(pred.remainingSeconds / 60))min quality \(a.profile.quality)")
        print("[e2e] waypoints: \(draft.waypoints.map { "\($0.name)@\($0.routeDistance.map { String(format: "%.1fkm", $0 / 1000) } ?? "-")" })")
        print("[e2e] issues: \(draft.issues.map(\.message))")
        print("[e2e] notes: \(draft.notes)")
        return draft
    }

    @Test("陣馬高原下〜高尾山（縦走・6号路で下山）")
    func jinbaTakao() async throws {
        let d = try await run("陣馬高原下から陣馬山、一ノ尾根ではなく予定した縦走路を通って景信山、城山、高尾山へ行き、6号路で下山したい。朝8時に登り始める")
        #expect((14_000...26_000).contains(d.route.totalDistance))
    }

    @Test("平標山〜仙ノ倉山（往復・最終バス）")
    func tairappyo() async throws {
        let d = try await run("平標山から仙ノ倉山を往復して、平標登山口の最終バスまでに戻りたい")
        #expect(d.route.totalDistance > 5_000)
    }
}

@Suite("実通信：Apple マップ", .enabled(if: ProcessInfo.processInfo.environment["WATASHI_LIVE"] == "1"))
struct LiveMapKitTests {
    @Test("バス停・駅名を周辺に限って探す")
    func busStops() async throws {
        let s = MapKitPlaceSearch()
        let cases: [(String, Coordinate)] = [
            ("平標登山口", Coordinate(latitude: 36.8179, longitude: 138.8219)),
            ("陣馬高原下", Coordinate(latitude: 35.6516, longitude: 139.1660)),
            ("高尾山口駅", Coordinate(latitude: 35.6251, longitude: 139.2437)),
            ("大倉", Coordinate(latitude: 35.4447, longitude: 139.1638)),  // 丹沢・塔ノ岳の登山口のバス停
            ("小仏バス停", Coordinate(latitude: 35.6251, longitude: 139.2437)),
            ("小仏", Coordinate(latitude: 35.6251, longitude: 139.2437)),
            ("小仏城山", Coordinate(latitude: 35.6251, longitude: 139.2437)),
            ("高尾駅", Coordinate(latitude: 35.6251, longitude: 139.2437)),
        ]
        var hits = 0
        for (name, near) in cases {
            let area = BoundingBox([near])!.expanded(byMeters: 20_000)
            let r = try await s.search(name, in: area)
            print("[mapkit] \(name): \(r.prefix(4).map { "\($0.name)(\($0.detail ?? "-")) \(String(format: "%.4f,%.4f", $0.coordinate.latitude, $0.coordinate.longitude))" })")
            if r.contains(where: { $0.name.contains(name.replacingOccurrences(of: "駅", with: "")) }) { hits += 1 }
        }
        #expect(hits >= 2)
    }
}

@Suite("実通信：同名が多い地名", .enabled(if: Live.enabled))
struct LiveAmbiguousNameTests {
    /// 「小仏バス停→小仏城山→高尾」：「高尾」は全国に42件あり、10km先の地名を自動で選ばない。周辺の Apple マップの候補が先頭に来る
    @Test("高尾を自動で遠くに決めない")
    func takao() async throws {
        let http = URLSessionHTTPClient()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let builder = PlanBuilder(engine: OnDeviceBRouterEngine(segments: SegmentStore(directory: dir)), places: GSIPlaceSearch(http: http),
                                  overpass: OverpassService(http: http), dem: DEMElevationService(store: TileStore(root: dir), http: http))
        let intent = PlanIntent(title: "城山", start: .init(name: "小仏バス停", kind: .busStop),
                                via: [.init(name: "小仏城山", kind: .summit)],
                                end: .init(name: "高尾", kind: .other), isRoundTrip: false, trailPreferences: [],
                                date: nil, dateExpression: nil, startTime: nil, returnTransport: nil,
                                notes: [], ambiguities: [])
        let rs = await builder.resolve(intent)
        let end = try #require(rs.last)
        print("[takao] selected=\(end.selected.map(\.name) ?? "-") candidates=\(end.candidates.prefix(6).map { "\($0.name) \(String(format: "%.4f,%.4f", $0.coordinate.latitude, $0.coordinate.longitude)) [\($0.provenance.source)]" })")
        #expect(end.selected == nil)
        #expect(end.candidates.first?.provenance.source == "Apple マップ")
    }
}
