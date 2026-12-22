import Foundation

/// 外部情報・ルートの出典、取得日時、検証状態。全ての外部由来データに付ける。
public struct Provenance: Codable, Hashable, Sendable {
    public enum Verification: String, Codable, Sendable {
        /// 公式情報や本人の現地確認で確認済み
        case verified
        /// 取得したが内容を確認していない
        case unverified
        /// 本人が手入力・取り込みしたもの
        case userProvided
        /// 地形などからの推定
        case estimated
        /// デモ用の架空データ
        case demo
    }

    public var source: String
    public var url: String?
    public var attribution: String?
    public var fetchedAt: Date?
    public var verification: Verification
    public var note: String?

    public init(source: String, url: String? = nil, attribution: String? = nil, fetchedAt: Date? = nil,
                verification: Verification, note: String? = nil) {
        self.source = source
        self.url = url
        self.attribution = attribution
        self.fetchedAt = fetchedAt
        self.verification = verification
        self.note = note
    }

    public static let demo = Provenance(source: "デモデータ（架空）", verification: .demo)
}
