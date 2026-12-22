import Foundation
import WatashiCore

/// 経路探索エンジンの交換可能なインターフェース
public protocol RouteEngine: Sendable {
    var name: String { get }
    func route(through points: [Coordinate]) async throws -> BRouterResponse.Parsed
}

/// BRouter（OSM登山道データ）。公開サーバーを利用。APIキー不要、可用性は保証されない
public struct BRouterEngine: RouteEngine {
    public let name = "BRouter"
    public static let defaultEndpoint = URL(string: "https://brouter.de/brouter")!
    public static let profile = "hiking-mountain"
    public static let attribution = "Routing: BRouter / © OpenStreetMap contributors (ODbL)"
    let endpoint: URL
    let http: HTTPClient

    public init(endpoint: URL = BRouterEngine.defaultEndpoint, http: HTTPClient = URLSessionHTTPClient()) {
        self.endpoint = endpoint
        self.http = http
    }

    public func url(for points: [Coordinate]) -> URL {
        var c = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        let lonlats = points.map { String(format: "%.6f,%.6f", $0.longitude, $0.latitude) }.joined(separator: "|")
        c.queryItems = [
            URLQueryItem(name: "lonlats", value: lonlats),
            URLQueryItem(name: "profile", value: Self.profile),
            URLQueryItem(name: "alternativeidx", value: "0"),
            URLQueryItem(name: "format", value: "geojson"),
        ]
        return c.url!
    }

    public func route(through points: [Coordinate]) async throws -> BRouterResponse.Parsed {
        precondition(points.count >= 2)
        let req = AppHTTP.request(url(for: points), timeout: 90)
        let data: Data, resp: HTTPURLResponse
        do { (data, resp) = try await http.send(req) } catch { throw ServiceError.from(error) }
        switch resp.statusCode {
        case 200: break
        case 403: throw ServiceError.blocked("BRouter公開サーバーの負荷制限（403）。GPXの取り込みをご利用ください")
        case 429: throw ServiceError.rateLimited(retryAfter: nil)
        default:
            throw ServiceError.http(status: resp.statusCode, message: String(data: data.prefix(200), encoding: .utf8) ?? "")
        }
        let prov = Provenance(source: "BRouter（\(Self.profile)）/ OpenStreetMap", url: req.url?.absoluteString,
                              attribution: Self.attribution, fetchedAt: Date(), verification: .unverified,
                              note: "OSMの登山道データから自動生成。通行可否・安全性は保証されません")
        return try BRouterResponse.parse(data: data, provenance: prov)
    }
}

/// Overpass API（OSMのPOI・登山道ネットワーク）。計画作成時に1回だけ取得し端末に保存する
public struct OverpassService: Sendable {
    public static let defaultEndpoint = URL(string: "https://overpass-api.de/api/interpreter")!
    public static let attribution = "© OpenStreetMap contributors (ODbL)"
    let endpoint: URL
    let http: HTTPClient

    public init(endpoint: URL = OverpassService.defaultEndpoint, http: HTTPClient = URLSessionHTTPClient()) {
        self.endpoint = endpoint
        self.http = http
    }

    /// ルート周辺の休憩候補と、登山道ネットワークから検出した分岐
    public struct Enrichment: Sendable {
        public var pois: [PointOfInterest]
        public var junctions: [Junction]
        public var provenance: Provenance
    }

    public func enrich(route: Route) async throws -> Enrichment {
        guard let bbox = route.boundingBox?.expanded(byMeters: 300) else {
            return Enrichment(pois: [], junctions: [], provenance: Provenance(source: "OpenStreetMap（Overpass API）", verification: .unverified))
        }
        let osm = try await fetch(bbox: bbox)
        let prov = Provenance(source: "OpenStreetMap（Overpass API）", url: endpoint.absoluteString, attribution: Self.attribution,
                              fetchedAt: Date(), verification: .unverified)
        return Enrichment(pois: osm.pois, junctions: JunctionDetector.detect(route: route, ways: osm.ways, provenance: prov), provenance: prov)
    }

    /// 名前で地点を探す（周辺に限定）。国土地理院の地名検索に無いバス停・登山口などの補完に使う
    public func searchName(_ name: String, near bbox: BoundingBox, maxAttempts: Int = 3) async throws -> [ResolvedPlace] {
        let data = try await post(OSMNameSearch.query(name: name, bbox: bbox), timeout: 60, maxAttempts: maxAttempts)
        return OSMNameSearch.parse(data: data, query: name, fetchedAt: Date())
    }

    public func fetch(bbox: BoundingBox, maxAttempts: Int = 3) async throws -> OverpassResponse.Parsed {
        let data = try await post(OverpassResponse.query(bbox: bbox), timeout: 90, maxAttempts: maxAttempts)
        return try OverpassResponse.parse(data: data, provenance: Provenance(
            source: "OpenStreetMap（Overpass API）", url: endpoint.absoluteString, attribution: Self.attribution,
            fetchedAt: Date(), verification: .unverified))
    }

    /// 混雑（429/502/503/504）は 2秒・4秒… と間隔を広げて再試行する
    func post(_ query: String, timeout: TimeInterval, maxAttempts: Int) async throws -> Data {
        var req = AppHTTP.request(endpoint, method: "POST", timeout: timeout)
        req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        req.httpBody = Data(("data=" + (query.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")).utf8)
        var delay: UInt64 = 2_000_000_000
        for attempt in 1...maxAttempts {
            let data: Data, resp: HTTPURLResponse
            do { (data, resp) = try await http.send(req) } catch { throw ServiceError.from(error) }
            if resp.statusCode == 200 { return data }
            if [429, 502, 503, 504].contains(resp.statusCode) && attempt < maxAttempts {
                try await Task.sleep(nanoseconds: delay)
                delay *= 2
                continue
            }
            if resp.statusCode == 429 { throw ServiceError.rateLimited(retryAfter: nil) }
            if [502, 503, 504].contains(resp.statusCode) { throw ServiceError.http(status: resp.statusCode, message: "OSMの公開サーバーが混雑しています。時間をおいて再取得してください") }
            throw ServiceError.http(status: resp.statusCode, message: String(data: data.prefix(120), encoding: .utf8) ?? "")
        }
        throw ServiceError.rateLimited(retryAfter: nil)
    }
}

/// 地名検索の交換可能なインターフェース
public protocol PlaceSearch: Sendable {
    func search(_ query: String) async throws -> [ResolvedPlace]
}

/// 国土地理院 地名検索（地理院地図が使う検索。公開仕様・利用規約の明記がないため控えめに利用）
public struct GSIPlaceSearch: PlaceSearch {
    let http: HTTPClient
    public init(http: HTTPClient = URLSessionHTTPClient()) { self.http = http }

    public func search(_ query: String) async throws -> [ResolvedPlace] {
        var c = URLComponents(string: "https://msearch.gsi.go.jp/address-search/AddressSearch")!
        c.queryItems = [URLQueryItem(name: "q", value: query)]
        let data: Data, resp: HTTPURLResponse
        do { (data, resp) = try await http.send(AppHTTP.request(c.url!, timeout: 20)) } catch { throw ServiceError.from(error) }
        guard resp.statusCode == 200 else { throw ServiceError.http(status: resp.statusCode, message: "") }
        return GSIPlaceSearchResponse.parse(data: data, query: query, fetchedAt: Date())
    }
}
