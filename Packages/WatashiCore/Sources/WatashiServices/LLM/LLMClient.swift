import Foundation
import SeriesShared
import WatashiCore

public enum LLMProvider: String, Codable, Sendable, CaseIterable, Identifiable {
    case openAI, anthropic
    public var id: String { rawValue }
    public var label: String { self == .openAI ? "OpenAI" : "Anthropic" }
    public var keychainKey: String { "apiKey.\(rawValue)" }
}

public struct LLMModel: Hashable, Sendable, Identifiable {
    public var id: String
    public var displayName: String?
    public init(id: String, displayName: String? = nil) { self.id = id; self.displayName = displayName }
}

public enum LLMError: Error, LocalizedError, Equatable {
    case missingKey
    case missingModel
    case unauthorized
    case permissionDenied(String)
    case modelNotFound(String)
    case rateLimited(retryAfter: TimeInterval?)
    case overloaded
    case badRequest(String)
    case server(Int)
    case network(String)
    case refused(String?)
    case truncated
    case invalidResponse(String)
    case overBudget

    public var errorDescription: String? {
        switch self {
        case .missingKey: "APIキーが設定されていません"
        case .missingModel: "モデルIDが設定されていません"
        case .unauthorized: "認証に失敗しました。APIキーを確認してください"
        case .permissionDenied(let m): "このキーでは利用できません: \(m)"
        case .modelNotFound(let m): "モデルが見つかりません: \(m)"
        case .rateLimited(let r): "レート制限に達しました" + (r.map { "（約\(Int($0))秒後に再試行できます）" } ?? "")
        case .overloaded: "サービスが混雑しています。時間をおいて再試行してください"
        case .badRequest(let m): "リクエストが受け付けられませんでした: \(m)"
        case .server(let s): "サービス側のエラーです（\(s)）"
        case .network(let m): "通信エラー: \(m)"
        case .refused(let m): "応答を拒否されました" + (m.map { ": \($0)" } ?? "")
        case .truncated: "応答が途中で切れました"
        case .invalidResponse(let m): "応答を読み取れません: \(m)"
        case .overBudget: "今月の上限に達しています"
        }
    }
}

/// 各社LLMの共通インターフェース。計画作成の準備段階でのみ使う（登山中の機能は使わない）
public protocol LLMClient: Sendable {
    var provider: LLMProvider { get }
    func listModels() async throws -> [LLMModel]
    /// JSON Schema に従う構造化出力（JSON文字列）を返す
    func structuredJSON(system: String, user: String, schemaName: String, schema: [String: Any], model: String) async throws -> String
}

extension LLMClient {
    /// 接続テスト：モデル一覧の取得（課金のない呼び出し）
    public func testConnection() async throws -> Int { try await listModels().count }
}

enum LLMHTTP {
    static func mapStatus(_ status: Int, data: Data, headers: HTTPURLResponse) -> LLMError? {
        guard !(200..<300).contains(status) else { return nil }
        let message = Self.errorMessage(data)
        switch status {
        case 401: return .unauthorized
        case 403: return .permissionDenied(message)
        case 404: return .modelNotFound(message)
        case 429:
            let retry = (headers.value(forHTTPHeaderField: "retry-after")).flatMap(TimeInterval.init)
            return .rateLimited(retryAfter: retry)
        case 529, 503: return .overloaded
        case 400, 413, 422: return .badRequest(message)
        default: return .server(status)
        }
    }

    static func errorMessage(_ data: Data) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return String(data: data.prefix(200), encoding: .utf8) ?? ""
        }
        if let e = obj["error"] as? [String: Any], let m = e["message"] as? String { return String(m.prefix(300)) }
        return ""
    }

    static func send(_ http: HTTPClient, _ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, resp) = try await http.send(req)
            if let e = mapStatus(resp.statusCode, data: data, headers: resp) { throw e }
            return (data, resp)
        } catch let e as LLMError {
            throw e
        } catch {
            throw LLMError.network((error as? URLError)?.localizedDescription ?? error.localizedDescription)
        }
    }
}

/// Anthropic Messages API（公式REST）。https://platform.claude.com/docs
public struct AnthropicClient: LLMClient {
    public let provider = LLMProvider.anthropic
    let apiKey: String
    let http: HTTPClient
    let base = URL(string: "https://api.anthropic.com/v1/")!
    public static let apiVersion = "2026-10-21"
    /// 既定の候補（設定で変更可能。存在確認はモデル一覧で行う）
    public static let suggestedModel = "claude-opus-5-5"

    public init(apiKey: String, http: HTTPClient = URLSessionHTTPClient()) {
        self.apiKey = apiKey
        self.http = http
    }

    func request(_ path: String, method: String = "GET") -> URLRequest {
        var r = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: 120)
        r.httpMethod = method
        r.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        r.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        return r
    }

    public func listModels() async throws -> [LLMModel] {
        guard !apiKey.isEmpty else { throw LLMError.missingKey }
        var models: [LLMModel] = []
        var after: String?
        repeat {
            var comps = URLComponents(url: base.appendingPathComponent("models"), resolvingAgainstBaseURL: false)!
            comps.queryItems = [URLQueryItem(name: "limit", value: "100")] + (after.map { [URLQueryItem(name: "after_id", value: $0)] } ?? [])
            var r = request("models")
            r.url = comps.url
            let (data, _) = try await LLMHTTP.send(http, r)
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any], let arr = obj["data"] as? [[String: Any]] else {
                throw LLMError.invalidResponse("models")
            }
            models += arr.compactMap { m in (m["id"] as? String).map { LLMModel(id: $0, displayName: m["display_name"] as? String) } }
            after = (obj["has_more"] as? Bool) == true ? obj["last_id"] as? String : nil
        } while after != nil && models.count < 1000
        return models
    }

    /// 拒否時にサーバー側で別モデルへ切り替える機能（対応モデルのみ）
    static func supportsServerFallback(_ model: String) -> Bool {
        ["claude-opus-5-5", "claude-opus-5", "claude-fable-5-1", "claude-fable-5-2", "claude-sonnet-5-5"].contains(model)
    }

    public func structuredJSON(system: String, user: String, schemaName: String, schema: [String: Any], model: String) async throws -> String {
        let started = Date()
        var usage: LLMUsageSink.Usage?
        do {
            let data = try await send(system: system, user: user, schema: schema, model: model)
            usage = LLMUsageSink.anthropicUsage(data)
            let text = try Self.extractText(data)
            LLMCallLog.record(schemaName, model: model, since: started, usage: usage)
            return text
        } catch {
            LLMCallLog.record(schemaName, model: model, since: started, usage: usage, error: error)
            throw error
        }
    }

    private func send(system: String, user: String, schema: [String: Any], model: String) async throws -> Data {
        guard !apiKey.isEmpty else { throw LLMError.missingKey }
        guard !model.isEmpty else { throw LLMError.missingModel }
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": system,
            "messages": [["role": "user", "content": user]],
            "output_config": ["format": ["type": "json_schema", "schema": schema]],
        ]
        var r = request("messages", method: "POST")
        if Self.supportsServerFallback(model) {
            body["fallbacks"] = "default"
            r.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await LLMHTTP.send(http, r)
        return data
    }

    static func extractText(_ data: Data) throws -> String {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LLMError.invalidResponse("JSONではありません") }
        let stop = obj["stop_reason"] as? String
        if stop == "refusal" {
            let d = obj["stop_details"] as? [String: Any]
            throw LLMError.refused(d?["explanation"] as? String)
        }
        LLMUsageSink.anthropic(obj)
        if stop == "max_tokens" { throw LLMError.truncated }
        let content = obj["content"] as? [[String: Any]] ?? []
        let text = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else { throw LLMError.invalidResponse("テキストがありません") }
        return text
    }
}

/// OpenAI Responses API（公式REST）。https://developers.openai.com/api/docs
public struct OpenAIClient: LLMClient {
    public let provider = LLMProvider.openAI
    let apiKey: String
    let http: HTTPClient
    let base = URL(string: "https://api.openai.com/v1/")!

    public init(apiKey: String, http: HTTPClient = URLSessionHTTPClient()) {
        self.apiKey = apiKey
        self.http = http
    }

    func request(_ path: String, method: String = "GET") -> URLRequest {
        var r = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: 120)
        r.httpMethod = method
        r.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return r
    }

    public func listModels() async throws -> [LLMModel] {
        guard !apiKey.isEmpty else { throw LLMError.missingKey }
        let (data, _) = try await LLMHTTP.send(http, request("models"))
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any], let arr = obj["data"] as? [[String: Any]] else {
            throw LLMError.invalidResponse("models")
        }
        return arr.compactMap { ($0["id"] as? String).map { LLMModel(id: $0) } }.sorted { $0.id < $1.id }
    }

    public func structuredJSON(system: String, user: String, schemaName: String, schema: [String: Any], model: String) async throws -> String {
        let started = Date()
        var usage: LLMUsageSink.Usage?
        do {
            let data = try await send(system: system, user: user, schemaName: schemaName, schema: schema, model: model)
            usage = LLMUsageSink.openAIUsage(data)
            let text = try Self.extractText(data)
            LLMCallLog.record(schemaName, model: model, since: started, usage: usage)
            return text
        } catch {
            LLMCallLog.record(schemaName, model: model, since: started, usage: usage, error: error)
            throw error
        }
    }

    private func send(system: String, user: String, schemaName: String, schema: [String: Any], model: String) async throws -> Data {
        guard !apiKey.isEmpty else { throw LLMError.missingKey }
        guard !model.isEmpty else { throw LLMError.missingModel }
        let body: [String: Any] = [
            "model": model,
            "input": [["role": "developer", "content": system], ["role": "user", "content": user]],
            "text": ["format": ["type": "json_schema", "name": schemaName, "schema": schema, "strict": true]],
            "max_output_tokens": 16000,
            "store": false,
        ]
        var r = request("responses", method: "POST")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await LLMHTTP.send(http, r)
        return data
    }

    static func extractText(_ data: Data) throws -> String {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LLMError.invalidResponse("JSONではありません") }
        LLMUsageSink.openAI(obj)
        if obj["status"] as? String == "incomplete" { throw LLMError.truncated }
        let output = obj["output"] as? [[String: Any]] ?? []
        var text = ""
        for item in output where item["type"] as? String == "message" {
            for c in item["content"] as? [[String: Any]] ?? [] {
                if c["type"] as? String == "refusal" { throw LLMError.refused(c["refusal"] as? String) }
                if c["type"] as? String == "output_text", let t = c["text"] as? String { text += t }
            }
        }
        guard !text.isEmpty else { throw LLMError.invalidResponse("テキストがありません") }
        return text
    }
}

/// LLM の呼び出し1回ごとの利用状況ログ（用途・モデル・秒・結果・トークン数だけ。文章・応答は書かない）
enum LLMCallLog {
    static func record(_ purpose: String, model: String, since: Date, usage: LLMUsageSink.Usage?, error: Error? = nil) {
        SeriesLog.llm(purpose: purpose, model: model, seconds: Date().timeIntervalSince(since),
                      result: error.map { SeriesLog.kind(of: $0) } ?? "ok",
                      input: usage?.input, output: usage?.output, cacheRead: usage?.cacheRead)
    }
}

/// 設定（秘密情報以外）。UserDefaults に保存
public struct LLMSettings: Codable, Hashable, Sendable {
    public var provider: LLMProvider
    public var modelIDs: [LLMProvider: String]

    public init(provider: LLMProvider = .anthropic, modelIDs: [LLMProvider: String] = [.anthropic: AnthropicClient.suggestedModel]) {
        self.provider = provider
        self.modelIDs = modelIDs
    }

    public var currentModel: String { modelIDs[provider] ?? "" }

    static let defaultsKey = "llmSettings.v1"

    public static func load(_ defaults: UserDefaults = .standard) -> LLMSettings {
        guard let d = defaults.data(forKey: defaultsKey), let s = try? JSONDecoder().decode(LLMSettings.self, from: d) else { return LLMSettings() }
        return s
    }

    public func save(_ defaults: UserDefaults = .standard) {
        if let d = try? JSONEncoder().encode(self) { defaults.set(d, forKey: Self.defaultsKey) }
    }
}

public enum LLMFactory {
    public static func client(for provider: LLMProvider, secrets: SecretStore, http: HTTPClient = URLSessionHTTPClient()) throws -> LLMClient {
        guard let key = try secrets.read(provider.keychainKey), !key.isEmpty else { throw LLMError.missingKey }
        switch provider {
        case .anthropic: return BudgetedLLMClient(AnthropicClient(apiKey: key, http: http))
        case .openAI: return BudgetedLLMClient(OpenAIClient(apiKey: key, http: http))
        }
    }
}

/// 自然言語の計画文を構造化する。送信するのは入力文と今日の日付のみ（位置情報・GPS履歴は送らない）
public struct PlanInterpreter: Sendable {
    public let client: LLMClient
    public let model: String
    public init(client: LLMClient, model: String) { self.client = client; self.model = model }

    public func interpret(_ text: String, today: Date = Date()) async throws -> PlanIntent {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "ja_JP")
        f.timeZone = TimeZone(identifier: "Asia/Tokyo")
        f.dateFormat = "yyyy-MM-dd（EEE）"
        let out = try await client.structuredJSON(system: PlanIntentSchema.systemPrompt(today: f.string(from: today)),
                                                  user: "<plan_text>\n\(text)\n</plan_text>",
                                                  schemaName: "hike_plan_intent", schema: PlanIntentSchema.jsonSchema, model: model)
        return try PlanIntentValidator.decodeAndValidate(out)
    }
}
