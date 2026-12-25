// 「私の〇〇」シリーズで共有するもの。私のAPI が管理し、各アプリが読む・書く。
// このファイルは各アプリに同じ内容で置く（正本は watashi-no-api/Packages/APIKit/Sources/SeriesShared/SeriesShared.swift）。
// 変えるときは版（SeriesShared.version）を上げ、全アプリへ同じものを写す。
import Foundation
import Security

public enum SeriesShared {
    public static let version = 1
    /// 開発チーム。キーチェーンのアクセスグループの頭に付く
    public static let teamID = "X533C52QFM"
    /// API キーを置くキーチェーンのアクセスグループ（各アプリの entitlements の keychain-access-groups に $(AppIdentifierPrefix)watashi.shared）
    public static let keychainGroup = teamID + ".watashi.shared"
    public static let keychainService = "watashi.llm"
    /// 利用の記録と設定（単価・上限）を置く App Group
    public static let appGroup = "group.local.watashi.shared"

    /// キーの名前。provider は "anthropic" / "openAI" / "gemini"
    public static func keyAccount(_ provider: String) -> String { "apiKey.\(provider)" }

    public static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }
}

// MARK: - キー

/// シリーズ共有のキーチェーン。キーはこの端末だけ・一度ロックを解除した後に読める
public struct SeriesKeychain: Sendable {
    public enum KeychainError: Error, LocalizedError {
        case status(OSStatus)
        public var errorDescription: String? {
            if case .status(let s) = self { return "キーチェーンのエラー（\(s)）" }
            return nil
        }
    }

    public let group: String?
    public let service: String
    public init(group: String? = SeriesShared.keychainGroup, service: String = SeriesShared.keychainService) {
        self.group = group
        self.service = service
    }

    private func base(_ account: String) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        if let group { q[kSecAttrAccessGroup as String] = group }
        return q
    }

    public func read(_ account: String) throws -> String? {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let s = SecItemCopyMatching(q as CFDictionary, &out)
        if s == errSecItemNotFound { return nil }
        guard s == errSecSuccess, let d = out as? Data else { throw KeychainError.status(s) }
        return String(data: d, encoding: .utf8)
    }

    public func write(_ account: String, value: String) throws {
        let data = Data(value.utf8)
        let s = SecItemUpdate(base(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if s == errSecItemNotFound {
            var add = base(account)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let a = SecItemAdd(add as CFDictionary, nil)
            guard a == errSecSuccess else { throw KeychainError.status(a) }
        } else if s != errSecSuccess {
            throw KeychainError.status(s)
        }
    }

    public func delete(_ account: String) throws {
        let s = SecItemDelete(base(account) as CFDictionary)
        guard s == errSecSuccess || s == errSecItemNotFound else { throw KeychainError.status(s) }
    }
}

// MARK: - 利用の記録

/// LLM を1回呼んだときのトークン数。input はキャッシュの読み書きを含む入力の合計、output は考える分（thinking）を含む出力。
/// 各社の数え方からの写し方：Anthropic は input_tokens + cache_read + cache_creation を input に、
/// OpenAI は input_tokens を input・cached_tokens を cacheRead に、
/// Gemini は promptTokenCount を input・cachedContentTokenCount を cacheRead・candidatesTokenCount + thoughtsTokenCount を output に入れる
public struct SeriesUsage: Codable, Sendable, Equatable {
    public var at: Date
    /// アプリの表示名（例「私のラン」）
    public var app: String
    public var model: String
    public var input: Int
    public var cacheRead: Int
    public var cacheWrite: Int
    public var output: Int

    public init(at: Date, app: String, model: String, input: Int, cacheRead: Int = 0, cacheWrite: Int = 0, output: Int) {
        self.at = at; self.app = app; self.model = model
        self.input = input; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite; self.output = output
    }
}

/// 利用の記録。アプリごとに usage/<アプリ名>.jsonl へ1行ずつ足す（アプリどうしで同じファイルに書かない）
public enum SeriesUsageLog {
    private static let lock = NSLock()

    static func directory(_ base: URL?) -> URL? { base?.appendingPathComponent("usage", isDirectory: true) }

    public static func append(_ u: SeriesUsage, in base: URL? = SeriesShared.container) {
        guard let dir = directory(base) else { return }
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(u.app).jsonl")
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        guard var line = try? enc.encode(u) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: line)
        } else {
            try? line.write(to: url)
        }
    }

    /// すべてのアプリの記録（古い順とは限らない）
    public static func load(in base: URL? = SeriesShared.container) -> [SeriesUsage] {
        guard let dir = directory(base),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        var out: [SeriesUsage] = []
        for f in files where f.pathExtension == "jsonl" {
            guard let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                if let u = try? dec.decode(SeriesUsage.self, from: Data(line.utf8)) { out.append(u) }
            }
        }
        return out
    }
}

// MARK: - 単価と上限

/// 100万トークンあたりの単価（USD）
public struct SeriesPrice: Codable, Sendable, Equatable {
    public var input: Double
    public var cacheRead: Double
    public var cacheWrite: Double
    public var output: Double
    public init(input: Double, cacheRead: Double, cacheWrite: Double, output: Double) {
        self.input = input; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite; self.output = output
    }
}

/// 単価・為替・月の上限。settings.json に置き、私のAPI で変える
public struct SeriesSettings: Codable, Sendable, Equatable {
    public var yenPerUSD: Double
    /// 月の上限（円）。nil は上限なし
    public var monthlyLimitYen: Double?
    /// モデルIDの頭の文字列 → 単価。いちばん長く一致したものを使う（"gpt-5.4-mini" と "gpt-5.4" など）
    public var prices: [String: SeriesPrice]

    public init(yenPerUSD: Double = 150, monthlyLimitYen: Double? = nil, prices: [String: SeriesPrice] = SeriesSettings.defaultPrices) {
        self.yenPerUSD = yenPerUSD; self.monthlyLimitYen = monthlyLimitYen; self.prices = prices
    }

    /// 各社の公開単価（2026-12-25 に確認）。Anthropic のキャッシュの書き込みは1時間キャッシュ（入力の2倍）
    public static let defaultPrices: [String: SeriesPrice] = [
        "claude-opus-5-6": .init(input: 4, cacheRead: 0.2, cacheWrite: 8, output: 20),
        "claude-opus-5-5": .init(input: 4, cacheRead: 0.2, cacheWrite: 8, output: 20),
        "claude-sonnet-5-6": .init(input: 2, cacheRead: 0.1, cacheWrite: 4, output: 10),
        "claude-sonnet-5-5": .init(input: 2, cacheRead: 0.1, cacheWrite: 4, output: 10),
        "claude-haiku-5-5": .init(input: 0.1, cacheRead: 0.01, cacheWrite: 0.2, output: 0.5),
        "claude-fable-5-2": .init(input: 8, cacheRead: 0.2, cacheWrite: 16, output: 40),
        // Gemini（2026-12-25 に確認）。3.8 / 3.6 Flash は 2027-01-01 からの単価（それまでは半額）
        "gemini-4-carbon": .init(input: 4, cacheRead: 0.2, cacheWrite: 5, output: 20),
        "gemini-4-neon": .init(input: 3, cacheRead: 0.15, cacheWrite: 3.75, output: 15),
        "gemini-4-hydrogen": .init(input: 1.5, cacheRead: 0.075, cacheWrite: 1.875, output: 7.5),
        "gemini-helium": .init(input: 1.5, cacheRead: 0.075, cacheWrite: 1.875, output: 7.5),
        "gemini-3.8-flash": .init(input: 1.5, cacheRead: 0.15, cacheWrite: 1.5, output: 7.5),
        "gemini-3.6-flash": .init(input: 1.5, cacheRead: 0.15, cacheWrite: 1.5, output: 7.5),
        "gemini-3.5-flash-lite": .init(input: 0.3, cacheRead: 0.03, cacheWrite: 0.3, output: 2.5),
        "gemini-3.1-pro-preview": .init(input: 2, cacheRead: 0.2, cacheWrite: 2, output: 12),
        "gemini-3.1-flash-lite": .init(input: 0.25, cacheRead: 0.025, cacheWrite: 0.25, output: 1.5),
        "gpt-5.4": .init(input: 2.5, cacheRead: 0.25, cacheWrite: 2.5, output: 15),
        "gpt-5.4-mini": .init(input: 0.75, cacheRead: 0.075, cacheWrite: 0.75, output: 4.5),
        "gpt-5.5": .init(input: 5, cacheRead: 0.5, cacheWrite: 5, output: 30),
        "gpt-5.6-luna": .init(input: 0.2, cacheRead: 0.02, cacheWrite: 0.2, output: 1.2),
        "gpt-5.6-sol": .init(input: 5, cacheRead: 0.5, cacheWrite: 5, output: 30),
        "gpt-5.6-terra": .init(input: 2, cacheRead: 0.2, cacheWrite: 2, output: 12),
        "gpt-6-astra": .init(input: 10, cacheRead: 1, cacheWrite: 10, output: 50),
        "gpt-6.1-terra": .init(input: 1, cacheRead: 0.05, cacheWrite: 1, output: 5),
        "gpt-6.2-astra": .init(input: 8, cacheRead: 0.4, cacheWrite: 8, output: 40),
        "gpt-6.3-astra": .init(input: 8, cacheRead: 0.4, cacheWrite: 8, output: 40),
    ]

    public func price(for model: String) -> SeriesPrice? {
        prices.filter { model.hasPrefix($0.key) }.max { $0.key.count < $1.key.count }?.value
    }

    /// 1回の費用（円）。単価が分からないモデルは nil
    public func costYen(_ u: SeriesUsage) -> Double? {
        guard let p = price(for: u.model) else { return nil }
        let plain = max(0, u.input - u.cacheRead - u.cacheWrite)
        let usd = (Double(plain) * p.input + Double(u.cacheRead) * p.cacheRead + Double(u.cacheWrite) * p.cacheWrite + Double(u.output) * p.output) / 1_000_000
        return usd * yenPerUSD
    }

    static func url(_ base: URL?) -> URL? { base?.appendingPathComponent("settings.json") }

    public static func load(in base: URL? = SeriesShared.container) -> SeriesSettings {
        guard let url = url(base), let d = try? Data(contentsOf: url),
              var s = try? JSONDecoder().decode(SeriesSettings.self, from: d) else { return SeriesSettings() }
        // 新しく足した既定の単価は、保存済みの表になければ足す
        for (k, v) in defaultPrices where s.prices[k] == nil { s.prices[k] = v }
        return s
    }

    public func save(in base: URL? = SeriesShared.container) throws {
        guard let url = Self.url(base) else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: url, options: .atomic)
    }
}

// MARK: - 今月の使用額と上限

public enum SeriesBudget {
    /// その月（端末の暦）の記録
    public static func month(_ usage: [SeriesUsage], containing now: Date, calendar: Calendar = .current) -> [SeriesUsage] {
        usage.filter { calendar.isDate($0.at, equalTo: now, toGranularity: .month) }
    }

    /// 今月の使用額（円）。単価の分からないモデルは数えない
    public static func spentYen(now: Date = Date(), in base: URL? = SeriesShared.container, calendar: Calendar = .current) -> Double {
        let s = SeriesSettings.load(in: base)
        return month(SeriesUsageLog.load(in: base), containing: now, calendar: calendar).compactMap(s.costYen).reduce(0, +)
    }

    /// 上限に達していれば true（LLM を呼ばない）
    public static func isOver(now: Date = Date(), in base: URL? = SeriesShared.container) -> Bool {
        guard let limit = SeriesSettings.load(in: base).monthlyLimitYen else { return false }
        return spentYen(now: now, in: base) >= limit
    }
}
