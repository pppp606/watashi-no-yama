import Foundation

/// 通信の抽象（テストで差し替える）
public protocol HTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionHTTPClient: HTTPClient {
    public let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, resp) = try await session.data(for: request)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

public enum AppHTTP {
    /// 外部サービスへ送る User-Agent。個人情報を含めない
    public static let userAgent = "watashi-no-yama/0.1 (personal hiking planner; iOS)"

    public static func request(_ url: URL, method: String = "GET", timeout: TimeInterval = 30) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = method
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return r
    }
}

/// 外部サービス呼び出しの共通エラー
public enum ServiceError: Error, LocalizedError, Equatable {
    case offline
    case http(status: Int, message: String)
    case rateLimited(retryAfter: TimeInterval?)
    case blocked(String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .offline: "通信できません。圏外・機内モードを確認してください"
        case .http(let s, let m): "通信エラー（\(s)）\(m.isEmpty ? "" : ": \(m)")"
        case .rateLimited(let r): "利用制限に達しました" + (r.map { "（約\(Int($0))秒後に再試行）" } ?? "。時間をおいて再試行してください")
        case .blocked(let m): "サービスに拒否されました: \(m)"
        case .invalidResponse(let m): "応答を読み取れません: \(m)"
        }
    }

    static func from(_ error: Error) -> Error {
        if let u = error as? URLError, [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .timedOut, .cannotFindHost].contains(u.code) {
            return ServiceError.offline
        }
        return error
    }
}
