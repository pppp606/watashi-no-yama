import Foundation
import SeriesShared
import Testing
@testable import WatashiServices
@testable import WatashiCore

struct MockHTTP: HTTPClient {
    let status: Int
    let body: String
    var headers: [String: String] = [:]
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
}

@Suite("LLMクライアント（通信なし）")
struct LLMClientTests {
    /// 利用状況ログを Mac の Library/Logs に書かない
    init() { SeriesLog.useDirectory(nil) }

    @Test func anthropicExtractsTextAndHandlesRefusal() throws {
        let ok = #"{"content":[{"type":"thinking","thinking":""},{"type":"text","text":"{\"a\":1}"}],"stop_reason":"end_turn"}"#
        #expect(try AnthropicClient.extractText(Data(ok.utf8)) == #"{"a":1}"#)
        let refusal = #"{"content":[],"stop_reason":"refusal","stop_details":{"type":"refusal","category":null,"explanation":"x"}}"#
        #expect(throws: LLMError.refused("x")) { try AnthropicClient.extractText(Data(refusal.utf8)) }
        #expect(throws: LLMError.truncated) { try AnthropicClient.extractText(Data(#"{"content":[],"stop_reason":"max_tokens"}"#.utf8)) }
    }

    @Test func openAIExtractsTextAndHandlesRefusal() throws {
        let ok = #"{"status":"completed","output":[{"type":"reasoning"},{"type":"message","content":[{"type":"output_text","text":"{}"}]}]}"#
        #expect(try OpenAIClient.extractText(Data(ok.utf8)) == "{}")
        let refusal = #"{"status":"completed","output":[{"type":"message","content":[{"type":"refusal","refusal":"no"}]}]}"#
        #expect(throws: LLMError.refused("no")) { try OpenAIClient.extractText(Data(refusal.utf8)) }
        #expect(throws: LLMError.truncated) { try OpenAIClient.extractText(Data(#"{"status":"incomplete","output":[]}"#.utf8)) }
    }

    @Test func errorMapping() async {
        let auth = AnthropicClient(apiKey: "dummy", http: MockHTTP(status: 401, body: #"{"error":{"message":"invalid x-api-key"}}"#))
        await #expect(throws: LLMError.unauthorized) { try await auth.listModels() }
        let rate = OpenAIClient(apiKey: "dummy", http: MockHTTP(status: 429, body: "{}", headers: ["retry-after": "12"]))
        await #expect(throws: LLMError.rateLimited(retryAfter: 12)) { try await rate.listModels() }
        let over = AnthropicClient(apiKey: "dummy", http: MockHTTP(status: 529, body: "{}"))
        await #expect(throws: LLMError.overloaded) { try await over.listModels() }
        let bad = AnthropicClient(apiKey: "dummy", http: MockHTTP(status: 400, body: #"{"error":{"message":"schema"}}"#))
        await #expect(throws: LLMError.badRequest("schema")) {
            try await bad.structuredJSON(system: "", user: "", schemaName: "x", schema: [:], model: "m")
        }
        let nokey = OpenAIClient(apiKey: "", http: MockHTTP(status: 200, body: "{}"))
        await #expect(throws: LLMError.missingKey) { try await nokey.listModels() }
    }

    @Test func secretsAreNotInUserDefaults() throws {
        let defaults = UserDefaults(suiteName: "watashi-test-\(UUID())")!
        var s = LLMSettings()
        s.provider = .openAI
        s.modelIDs[.openAI] = "some-model"
        s.save(defaults)
        #expect(LLMSettings.load(defaults) == s)
        let dump = defaults.dictionaryRepresentation().description
        #expect(!dump.contains("sk-"))
        let mem = InMemorySecretStore()
        try mem.write(LLMProvider.openAI.keychainKey, value: "secret")
        #expect(try LLMFactory.client(for: .openAI, secrets: mem).provider == .openAI)
        #expect(throws: LLMError.missingKey) { try LLMFactory.client(for: .anthropic, secrets: mem) }
    }

    @Test func keychainRoundTrip() throws {
        let store = KeychainStore(service: "watashi-no-yama.test.\(UUID().uuidString)")
        try store.write("k", value: "v1")
        try store.write("k", value: "v2")
        #expect(try store.read("k") == "v2")
        try store.delete("k")
        #expect(try store.read("k") == nil)
    }
}

@Suite("経路探索・地名（通信なし）")
struct RoutingServiceTests {
    @Test func brouterURL() {
        let u = BRouterEngine().url(for: [Coordinate(latitude: 35.6517, longitude: 139.2436), Coordinate(latitude: 35.6252, longitude: 139.2570)])
        let s = u.absoluteString
        #expect(s.contains("profile=hiking-mountain"))
        #expect(s.contains("format=geojson"))
        #expect(s.contains("139.243600,35.651700%7C139.257000,35.625200") || s.contains("139.243600,35.651700|139.257000,35.625200"))
    }

    @Test func brouter403IsReportedAsBlocked() async {
        let e = BRouterEngine(http: MockHTTP(status: 403, body: "load limit"))
        await #expect(throws: ServiceError.self) { try await e.route(through: [TSv.a, TSv.b]) }
    }

    @Test func autoSelectNearCluster() {
        let p = Provenance(source: "t", verification: .unverified)
        let a = ResolvedPlace(id: "a", query: "A", name: "A", coordinate: Coordinate(latitude: 35.65, longitude: 139.17), provenance: p)
        let near = ResolvedPlace(id: "b1", query: "城山", name: "城山", coordinate: Coordinate(latitude: 35.64, longitude: 139.23), provenance: p)
        let far = ResolvedPlace(id: "b2", query: "城山", name: "城山", coordinate: Coordinate(latitude: 34.0, longitude: 135.0), provenance: p)
        let rs = PlanBuilder.autoSelect([
            PlaceResolution(place: .init(name: "A", kind: .summit), role: "start", candidates: [a], selected: a),
            PlaceResolution(place: .init(name: "城山", kind: .summit), role: "via0", candidates: [far, near], selected: nil),
        ])
        #expect(rs[1].selected?.id == "b1")
        // 近くに同名が2つあると自動選択しない
        let near2 = ResolvedPlace(id: "b3", query: "城山", name: "城山", coordinate: Coordinate(latitude: 35.66, longitude: 139.20), provenance: p)
        let amb = PlanBuilder.autoSelect([
            PlaceResolution(place: .init(name: "A", kind: .summit), role: "start", candidates: [a], selected: a),
            PlaceResolution(place: .init(name: "城山", kind: .summit), role: "via0", candidates: [near, near2], selected: nil),
        ])
        #expect(amb[1].status == .ambiguous)
        // 前後の地点に近い候補が11番目以降にあっても選び、近い順に並べる（陣馬〜高尾の「城山」「高尾山」の再現）
        let kagenobu = ResolvedPlace(id: "k", query: "景信山", name: "景信山", coordinate: Coordinate(latitude: 35.6489, longitude: 139.2153), provenance: p)
        let others = (0..<12).map { ResolvedPlace(id: "o\($0)", query: "城山", name: "城山", coordinate: Coordinate(latitude: 33.0 + Double($0) * 0.3, longitude: 131.0), provenance: p) }
        let shiro = ResolvedPlace(id: "s", query: "城山", name: "城山", coordinate: Coordinate(latitude: 35.6383, longitude: 139.2337), provenance: p)
        let shiro2 = ResolvedPlace(id: "s2", query: "城山", name: "城山", coordinate: Coordinate(latitude: 35.59, longitude: 139.29), provenance: p) // 約9km
        let late = PlanBuilder.autoSelect([
            PlaceResolution(place: .init(name: "景信山", kind: .summit), role: "via1", candidates: [kagenobu], selected: kagenobu),
            PlaceResolution(place: .init(name: "城山", kind: .summit), role: "via2", candidates: others + [shiro2, shiro], selected: nil),
        ])
        #expect(late[1].selected?.id == "s")
        #expect(late[1].candidates.count == 10)
        #expect(late[1].candidates.first?.id == "s")
        // 前後が確定していれば寄り道の短い候補を選ぶ（後ろの地点のすぐ近くにある同名は選ばない）
        let takao = ResolvedPlace(id: "t", query: "高尾山", name: "高尾山", coordinate: Coordinate(latitude: 35.6251, longitude: 139.2437), provenance: p)
        let hachioji = ResolvedPlace(id: "h", query: "城山", name: "城山", coordinate: Coordinate(latitude: 35.6545, longitude: 139.2580), provenance: p)
        let between = PlanBuilder.autoSelect([
            PlaceResolution(place: .init(name: "景信山", kind: .summit), role: "via1", candidates: [kagenobu], selected: kagenobu),
            PlaceResolution(place: .init(name: "城山", kind: .summit), role: "via2", candidates: [hachioji, shiro], selected: nil),
            PlaceResolution(place: .init(name: "高尾山", kind: .summit), role: "end", candidates: [takao], selected: takao),
        ])
        #expect(between[1].selected?.id == "s")
    }

    /// 「高尾」は全国に42件。小仏城山から約10km北の「高尾」を自動で選ばない（23kmのルートになった）
    @Test func autoSelectRejectsTenKilometersAway() {
        let p = Provenance(source: "t", verification: .unverified)
        let shiro = ResolvedPlace(id: "s", query: "小仏城山", name: "小仏城山", coordinate: Coordinate(latitude: 35.6298, longitude: 139.2211), provenance: p)
        let t1 = ResolvedPlace(id: "t1", query: "高尾", name: "高尾", coordinate: Coordinate(latitude: 35.7216, longitude: 139.2393), provenance: p)
        let t2 = ResolvedPlace(id: "t2", query: "高尾", name: "高尾", coordinate: Coordinate(latitude: 35.3474, longitude: 139.1856), provenance: p)
        let rs = PlanBuilder.autoSelect([
            PlaceResolution(place: .init(name: "小仏城山", kind: .summit), role: "start", candidates: [shiro], selected: shiro),
            PlaceResolution(place: .init(name: "高尾", kind: .other), role: "end", candidates: [t1, t2], selected: nil),
        ])
        #expect(rs[1].selected == nil)
        #expect(rs[1].candidates.first?.id == "t1")
    }

    @Test func offlineTileStore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tiles-\(UUID())")
        let store = TileStore(root: dir)
        let t = TileID(z: 14, x: 1, y: 2)
        try store.save(Data([1, 2, 3]), .gsiStd, t)
        #expect(store.has(.gsiStd, t))
        #expect(store.totalBytes() == 3)
        try? FileManager.default.removeItem(at: dir)
    }
}

enum TSv {
    static let a = Coordinate(latitude: 35.6517, longitude: 139.2436)
    static let b = Coordinate(latitude: 35.6252, longitude: 139.2570)
}

@Suite("地名の同一視")
struct SameNameTests {
    @Test func suffixes() {
        #expect(PlanBuilder.sameName("高尾山口駅", "高尾山口"))
        #expect(PlanBuilder.sameName("大倉バス停", "大倉"))
        #expect(PlanBuilder.sameName("陣馬高原下", "陣馬高原下"))
        #expect(!PlanBuilder.sameName("平標山登山口", "平標登山口"))
        #expect(!PlanBuilder.sameName("駅", "バス停"))
    }
}

@Suite("地名検索結果の絞り込み")
struct PlaceMatchingTests {
    func place(_ n: String) -> ResolvedPlace {
        ResolvedPlace(id: n, query: n, name: n, coordinate: Coordinate(latitude: 35, longitude: 139),
                      provenance: Provenance(source: "test", verification: .unverified))
    }
    @Test("住所の部分一致を除き、完全一致を優先する")
    func matching() {
        #expect(PlanBuilder.matching([place("奈良県東吉野村小")], "小仏バス停").isEmpty)
        #expect(PlanBuilder.matching([place("高尾山"), place("高尾山駅"), place("高尾山口駅")], "高尾山").map(\.name) == ["高尾山"])
        #expect(PlanBuilder.matching([place("高尾山")], "高尾山口駅").isEmpty)
        #expect(PlanBuilder.matching([place("高尾山口"), place("高尾山")], "高尾山口駅").isEmpty)
        #expect(PlanBuilder.matching([place("小仏峠"), place("小仏山"), place("奈良県東吉野村小")], "小仏").map(\.name) == ["小仏峠", "小仏山"])
        // 駅・バス停の検索で、同じ名前の地名（駅ではない）を拾わない
        #expect(PlanBuilder.matching([place("高尾"), place("高尾"), place("高尾山")], "高尾駅").isEmpty)
        #expect(PlanBuilder.matching([place("高尾"), place("高尾駅")], "高尾駅").map(\.name) == ["高尾駅"])
    }
}

@Suite struct SeriesTests {
    /// 共有の名前は LLMProvider.keychainKey と同じ（私のAPI が保存した名前をそのまま読める）
    @Test func keyNamesMatchSeries() {
        #expect(LLMProvider.anthropic.keychainKey == SeriesShared.keyAccount("anthropic"))
        #expect(LLMProvider.openAI.keychainKey == SeriesShared.keyAccount("openAI"))
    }

    final class Counter: LLMClient, @unchecked Sendable {
        let provider = LLMProvider.anthropic
        var calls = 0
        func listModels() async throws -> [LLMModel] { [] }
        func structuredJSON(system: String, user: String, schemaName: String, schema: [String: Any], model: String) async throws -> String { calls += 1; return "{}" }
    }

    /// 上限に達していたら LLM を呼ばない
    @Test func budgetBlocksCalls() async throws {
        let inner = Counter()
        await #expect(throws: LLMError.overBudget) {
            _ = try await BudgetedLLMClient(inner, isOver: { true }).structuredJSON(system: "", user: "", schemaName: "x", schema: [:], model: "m")
        }
        #expect(inner.calls == 0)
        _ = try await BudgetedLLMClient(inner, isOver: { false }).structuredJSON(system: "", user: "", schemaName: "x", schema: [:], model: "m")
        #expect(inner.calls == 1)
    }

    final class Box: @unchecked Sendable { var items: [LLMUsageSink.Usage] = [] }

    /// 応答を読むたびにトークン数を sink へ渡す（Anthropic は入力にキャッシュ分を足す）
    @Test func usageSink() throws {
        let box = Box()
        LLMUsageSink.sink = { box.items.append($0) }
        defer { LLMUsageSink.sink = nil }
        let a = #"{"model":"claude-opus-5-6","stop_reason":"end_turn","usage":{"input_tokens":10,"cache_read_input_tokens":5,"cache_creation_input_tokens":2,"output_tokens":3},"content":[{"type":"text","text":"{}"}]}"#
        _ = try AnthropicClient.extractText(Data(a.utf8))
        let o = #"{"model":"gpt-5.4","status":"completed","usage":{"input_tokens":20,"input_tokens_details":{"cached_tokens":8},"output_tokens":4},"output":[{"type":"message","content":[{"type":"output_text","text":"{}"}]}]}"#
        _ = try OpenAIClient.extractText(Data(o.utf8))
        #expect(box.items == [.init(model: "claude-opus-5-6", input: 17, cacheRead: 5, cacheWrite: 2, output: 3),
                              .init(model: "gpt-5.4", input: 20, cacheRead: 8, cacheWrite: 0, output: 4)])
    }
}
