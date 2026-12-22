import Foundation
import Testing
@testable import WatashiCore
@testable import WatashiServices

@Suite("LLMによる候補選択")
struct PlaceChooserTests {
    let p = Provenance(source: "t", verification: .unverified)
    func place(_ id: String, _ name: String, _ lat: Double, _ lon: Double) -> ResolvedPlace {
        ResolvedPlace(id: id, query: name, name: name, coordinate: Coordinate(latitude: lat, longitude: lon), provenance: p)
    }
    var resolutions: [PlaceResolution] {
        let shiro = place("s", "小仏城山", 35.6298, 139.2211)
        return [
            PlaceResolution(place: .init(name: "小仏城山", kind: .summit), role: "start", candidates: [shiro], selected: shiro),
            PlaceResolution(place: .init(name: "高尾", kind: .other), role: "end",
                            candidates: [place("t1", "高尾町", 35.6353, 139.2703), place("t2", "高尾", 35.7216, 139.2393)], selected: nil),
        ]
    }

    @Test("送る内容：確定地点・候補・距離のみ")
    func message() {
        let m = PlaceChooser.userMessage(text: "城山から高尾で3号路", resolutions: resolutions, targets: [1])
        #expect(m.contains("出発地「小仏城山」→ 小仏城山 (35.6298, 139.2211)"))
        #expect(m.contains("place 1: 目的地「高尾」"))
        #expect(m.contains("  1: 高尾 / 35.7216, 139.2393 / 確定地点から約10.3km"))
        #expect(!m.contains("place 0"))
    }

    @Test("応答の検証：範囲外・対象外・重複を捨てる")
    func validate() throws {
        let rs = resolutions
        let ok = try PlaceChooser.decodeAndValidate(#"{"choices":[{"place":1,"candidate":0,"better_query":"x"}]}"#, resolutions: rs, targets: [1])
        #expect(ok == [.init(place: 1, candidate: 0, betterQuery: nil)])
        let out = try PlaceChooser.decodeAndValidate(#"{"choices":[{"place":1,"candidate":5,"better_query":"高尾山口駅"},{"place":1,"candidate":0,"better_query":null},{"place":0,"candidate":0,"better_query":null},{"place":9,"candidate":0,"better_query":null}]}"#, resolutions: rs, targets: [1])
        #expect(out == [.init(place: 1, candidate: nil, betterQuery: "高尾山口駅")])
        #expect(throws: LLMError.self) { try PlaceChooser.decodeAndValidate("not json", resolutions: rs, targets: [1]) }
    }

    @Test("未選択がなければ問い合わせない")
    func noTargets() async throws {
        struct Fail: LLMClient {
            var provider: LLMProvider { .anthropic }
            func listModels() async throws -> [LLMModel] { [] }
            func structuredJSON(system: String, user: String, schemaName: String, schema: [String: Any], model: String) async throws -> String { Issue.record("called"); return "" }
        }
        var rs = resolutions
        rs[1].selected = rs[1].candidates[0]
        #expect(try await PlaceChooser(client: Fail(), model: "m").choose(text: "", resolutions: rs).isEmpty)
    }
}

@Suite("実通信：LLMによる候補選択", .enabled(if: Live.enabled))
struct LivePlaceChooserTests {
    /// 「小仏城山から高尾で3号路を下る」の「高尾」は、10km北の地名でなく高尾山（または高尾山口）を選ぶか、より良い検索語を返す
    @Test("高尾（3号路）")
    func takao() async throws {
        let key = try #require(Live.key("ANTHROPIC_API_KEY"))
        let http = URLSessionHTTPClient()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let builder = PlanBuilder(engine: OnDeviceBRouterEngine(segments: SegmentStore(directory: dir)), places: GSIPlaceSearch(http: http),
                                  overpass: OverpassService(http: http), dem: DEMElevationService(store: TileStore(root: dir), http: http))
        let intent = PlanIntent(title: "城山", start: .init(name: "小仏バス停", kind: .busStop), via: [.init(name: "小仏城山", kind: .summit)],
                                end: .init(name: "高尾", kind: .other), isRoundTrip: false, trailPreferences: [.init(name: "3号路", use: true)],
                                date: nil, dateExpression: nil, startTime: nil, returnTransport: nil, notes: [], ambiguities: [])
        var rs = await builder.resolve(intent)
        let text = "明日高尾駅からバスで小仏峠まで行き、小仏城山から高尾で3号路を下ります"
        let chooser = PlaceChooser(client: AnthropicClient(apiKey: key), model: AnthropicClient.suggestedModel)
        let choices = try await chooser.choose(text: text, resolutions: rs)
        print("[chooser] \(choices.map { "place \($0.place) cand=\($0.candidate.map(String.init) ?? "nil") query=\($0.betterQuery ?? "nil")" }) candidates=\(rs.last!.candidates.prefix(5).map(\.name))")
        let end = try #require(choices.first { rs[$0.place].role == "end" })
        if let c = end.candidate {
            let picked = rs[end.place].candidates[c]
            print("[chooser] picked \(picked.name) \(picked.coordinate)")
            // 城山から6km以内（10km北の「高尾」ではない）
            #expect(Geo.distance(picked.coordinate, Coordinate(latitude: 35.6298, longitude: 139.2211)) < 6_000)
        } else {
            let q = try #require(end.betterQuery)
            #expect(q.contains("高尾山"))
            let r = await builder.search(q, near: rs.compactMap(\.selected?.coordinate))
            print("[chooser] requery \(q): \(r.candidates.prefix(3).map { "\($0.name) \($0.coordinate)" })")
            rs[end.place].candidates = r.candidates
            #expect(!r.candidates.isEmpty)
        }
    }
}

@Suite("遠い候補を除く")
struct PruneTests {
    let p = Provenance(source: "t", verification: .unverified)
    func place(_ id: String, _ lat: Double, _ lon: Double) -> ResolvedPlace {
        ResolvedPlace(id: id, query: "x", name: "x", coordinate: Coordinate(latitude: lat, longitude: lon), provenance: p)
    }

    @Test("確定地点から30km超の同名の地名を除く")
    func anchored() {
        let shiro = place("s", 35.6298, 139.2211)
        let rs = PlanBuilder.prune([
            PlaceResolution(place: .init(name: "城山", kind: .summit), role: "start", candidates: [shiro], selected: shiro),
            PlaceResolution(place: .init(name: "高尾", kind: .other), role: "end",
                            candidates: [place("a", 35.6353, 139.2703), place("b", 35.7216, 139.2393), place("c", 35.3474, 139.1856), place("d", 34.29, 134.12)], selected: nil),
        ])
        #expect(rs[1].candidates.map(\.id) == ["a", "b"])
    }

    @Test("確定地点がなければ互いの候補の近さで除く・全部消えるなら残す")
    func mutual() {
        let rs = PlanBuilder.prune([
            PlaceResolution(place: .init(name: "A", kind: .other), role: "start", candidates: [place("a1", 35.63, 139.22), place("a2", 33.0, 131.0)], selected: nil),
            PlaceResolution(place: .init(name: "B", kind: .other), role: "end", candidates: [place("b1", 35.62, 139.24), place("b2", 43.0, 141.0)], selected: nil),
        ])
        #expect(rs[0].candidates.map(\.id) == ["a1"])
        #expect(rs[1].candidates.map(\.id) == ["b1"])
        let far = PlanBuilder.prune([
            PlaceResolution(place: .init(name: "A", kind: .other), role: "start", candidates: [place("a1", 35.63, 139.22)], selected: place("a1", 35.63, 139.22)),
            PlaceResolution(place: .init(name: "B", kind: .other), role: "end", candidates: [place("b1", 43.0, 141.0), place("b2", 33.0, 131.0)], selected: nil),
        ])
        #expect(far[1].candidates.count == 2)
    }
}
