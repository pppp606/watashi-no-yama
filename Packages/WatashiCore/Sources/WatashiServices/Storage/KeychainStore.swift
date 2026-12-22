import Foundation
import Security

/// APIキー等の秘密情報を Keychain に保存する（UserDefaults・ファイル・ログには出さない）
public protocol SecretStore: Sendable {
    func read(_ key: String) throws -> String?
    func write(_ key: String, value: String) throws
    func delete(_ key: String) throws
}

public struct KeychainStore: SecretStore {
    public let service: String
    public init(service: String = "watashi-no-yama.llm") { self.service = service }

    public enum KeychainError: Error, LocalizedError {
        case status(OSStatus)
        public var errorDescription: String? {
            if case .status(let s) = self { return "Keychainエラー（\(s)）" }
            return nil
        }
    }

    private func base(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    public func read(_ key: String) throws -> String? {
        var q = base(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let s = SecItemCopyMatching(q as CFDictionary, &out)
        if s == errSecItemNotFound { return nil }
        guard s == errSecSuccess, let d = out as? Data else { throw KeychainError.status(s) }
        return String(data: d, encoding: .utf8)
    }

    public func write(_ key: String, value: String) throws {
        let data = Data(value.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        let s = SecItemUpdate(base(key) as CFDictionary, update as CFDictionary)
        if s == errSecItemNotFound {
            var add = base(key)
            add[kSecValueData as String] = data
            // 端末のロック解除後のみ、バックアップで他端末へ移らない
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let a = SecItemAdd(add as CFDictionary, nil)
            guard a == errSecSuccess else { throw KeychainError.status(a) }
        } else if s != errSecSuccess {
            throw KeychainError.status(s)
        }
    }

    public func delete(_ key: String) throws {
        let s = SecItemDelete(base(key) as CFDictionary)
        guard s == errSecSuccess || s == errSecItemNotFound else { throw KeychainError.status(s) }
    }
}

/// テスト・プレビュー用
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private var values: [String: String] = [:]
    private let lock = NSLock()
    public init(_ initial: [String: String] = [:]) { values = initial }
    public func read(_ key: String) throws -> String? { lock.withLock { values[key] } }
    public func write(_ key: String, value: String) throws { lock.withLock { values[key] = value } }
    public func delete(_ key: String) throws { _ = lock.withLock { values.removeValue(forKey: key) } }
}
