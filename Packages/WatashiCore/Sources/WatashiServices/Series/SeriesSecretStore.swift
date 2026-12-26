import Foundation
import SeriesShared

/// API キーはシリーズ共有のキーチェーン（私のAPI が管理）から読む。
/// 共有の場所になく、このアプリだけの場所（前の版で保存したキー）にあれば、共有の場所へ写してから返す
public struct SeriesSecretStore: SecretStore {
    let shared: SeriesKeychain
    let legacy: SecretStore

    public init(shared: SeriesKeychain = SeriesKeychain(), legacy: SecretStore = KeychainStore()) {
        self.shared = shared
        self.legacy = legacy
    }

    /// key は LLMProvider.keychainKey（"apiKey.anthropic" など）。共有の名前と同じ
    public func read(_ key: String) throws -> String? {
        if let v = try? shared.read(key), !v.isEmpty { return v }
        guard let old = try legacy.read(key), !old.isEmpty else { return nil }
        // 共有の場所に書けなければ（entitlements がないなど）、前の場所のキーをそのまま使う
        try? shared.write(key, value: old)
        return old
    }

    public func write(_ key: String, value: String) throws { try shared.write(key, value: value) }

    public func delete(_ key: String) throws {
        try shared.delete(key)
        try? legacy.delete(key)
    }
}

/// LLM を呼ぶたびに渡すトークン数。アプリが起動時に sink へシリーズ共有の記録（SeriesUsageLog）に書く関数を入れる
public enum LLMUsageSink {
    public struct Usage: Sendable, Equatable {
        public var model: String, input: Int, cacheRead: Int, cacheWrite: Int, output: Int
    }
    nonisolated(unsafe) public static var sink: (@Sendable (Usage) -> Void)?

    /// Anthropic Messages：input はキャッシュの読み書きを含む合計にする
    static func anthropic(_ obj: [String: Any]) {
        guard let sink, let u = anthropicUsage(obj) else { return }
        sink(u)
    }

    static func anthropicUsage(_ obj: [String: Any]) -> Usage? {
        guard let u = obj["usage"] as? [String: Any] else { return nil }
        let plain = u["input_tokens"] as? Int ?? 0, cr = u["cache_read_input_tokens"] as? Int ?? 0, cw = u["cache_creation_input_tokens"] as? Int ?? 0
        return Usage(model: obj["model"] as? String ?? "", input: plain + cr + cw, cacheRead: cr, cacheWrite: cw, output: u["output_tokens"] as? Int ?? 0)
    }

    /// OpenAI Responses：input_tokens はキャッシュ分を含む
    static func openAI(_ obj: [String: Any]) {
        guard let sink, let u = openAIUsage(obj) else { return }
        sink(u)
    }

    static func openAIUsage(_ obj: [String: Any]) -> Usage? {
        guard let u = obj["usage"] as? [String: Any] else { return nil }
        let cr = (u["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
        return Usage(model: obj["model"] as? String ?? "", input: u["input_tokens"] as? Int ?? 0, cacheRead: cr, cacheWrite: 0, output: u["output_tokens"] as? Int ?? 0)
    }

    static func anthropicUsage(_ data: Data) -> Usage? { json(data).flatMap(anthropicUsage) }
    static func openAIUsage(_ data: Data) -> Usage? { json(data).flatMap(openAIUsage) }
    private static func json(_ data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }
}

/// 月の上限に達していたら呼ばない LLM。上限は私のAPI で決める
public struct BudgetedLLMClient: LLMClient {
    let inner: LLMClient
    let isOver: @Sendable () -> Bool
    public init(_ inner: LLMClient, isOver: @escaping @Sendable () -> Bool = { SeriesBudget.isOver() }) {
        self.inner = inner
        self.isOver = isOver
    }
    public var provider: LLMProvider { inner.provider }
    public func listModels() async throws -> [LLMModel] { try await inner.listModels() }
    public func structuredJSON(system: String, user: String, schemaName: String, schema: [String: Any], model: String) async throws -> String {
        if isOver() {
            SeriesLog.llm(purpose: schemaName, model: model, seconds: 0, result: SeriesLog.kind(of: LLMError.overBudget))
            throw LLMError.overBudget
        }
        return try await inner.structuredJSON(system: system, user: user, schemaName: schemaName, schema: schema, model: model)
    }
}
