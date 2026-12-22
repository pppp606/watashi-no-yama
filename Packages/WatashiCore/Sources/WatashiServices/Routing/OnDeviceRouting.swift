import BRouterKit
import Foundation
import WatashiCore

/// BRouter の地図データ（5°×5°の *.rd5）を端末に保存・管理する。
/// 計画作成時に必要な範囲だけを brouter.de から取得する（1ファイル数MB〜約100MB）。以後の探索は通信不要
public final class SegmentStore: @unchecked Sendable {
    public static let defaultBaseURL = URL(string: "https://brouter.de/brouter/segments4/")!
    /// これより古いファイルは、通信できれば取り直す（配布元は毎週更新）
    public static let refreshAge: TimeInterval = 30 * 86_400

    public let directory: URL
    let baseURL: URL
    let session: URLSession

    public init(directory: URL, baseURL: URL = SegmentStore.defaultBaseURL, session: URLSession = .shared) {
        self.directory = directory
        self.baseURL = baseURL
        self.session = session
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// 既定の保存先（Application Support/brouter/segments4。バックアップ対象外）
    public static func makeDefault() -> SegmentStore {
        var dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("brouter/segments4", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return SegmentStore(directory: dir)
    }

    public struct Info: Sendable, Equatable {
        public let name: String
        public let bytes: Int64
        public let modified: Date
    }

    public func info(_ name: String) -> Info? {
        let url = directory.appendingPathComponent(name)
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (a[.size] as? NSNumber)?.int64Value, size > 0,
              let date = a[.modificationDate] as? Date else { return nil }
        return Info(name: name, bytes: size, modified: date)
    }

    public func installed() -> [Info] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".rd5") }.compactMap(info).sorted { $0.name < $1.name }
    }

    public func totalBytes() -> Int64 { installed().reduce(0) { $0 + $1.bytes } }

    public func delete(_ name: String) throws {
        try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }

    /// 必要なファイルを揃える。保存済みで新しければ通信しない。
    /// 古いファイルは取り直しを試み、失敗したら保存済みのものを使う。無くて取得もできなければエラー
    public func ensure(_ names: [String], now: Date = Date(),
                       progress: (@Sendable (String) -> Void)? = nil) async throws {
        for name in names {
            if let i = info(name), now.timeIntervalSince(i.modified) < Self.refreshAge { continue }
            let existing = info(name)
            do {
                try await download(name, progress: progress)
            } catch {
                if existing != nil { continue } // 古くても使える
                throw ServiceError.from(error)
            }
        }
    }

    func download(_ name: String, progress: (@Sendable (String) -> Void)?) async throws {
        let url = baseURL.appendingPathComponent(name)
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.setValue(AppHTTP.userAgent, forHTTPHeaderField: "User-Agent")
        let delegate = ProgressDelegate { fraction, total in
            let mb = total > 0 ? String(format: "（%.0fMB）", Double(total) / 1_048_576) : ""
            progress?("地図データ \(name) を取得中 \(Int(fraction * 100))%\(mb)")
        }
        progress?("地図データ \(name) を取得中")
        let (tmp, resp) = try await session.download(for: req, delegate: delegate)
        guard let http = resp as? HTTPURLResponse else { throw ServiceError.invalidResponse("応答がありません") }
        guard http.statusCode == 200 else {
            try? FileManager.default.removeItem(at: tmp)
            if http.statusCode == 404 { throw ServiceError.invalidResponse("地図データ \(name) は配布されていません（範囲外）") }
            throw ServiceError.http(status: http.statusCode, message: "地図データ \(name) を取得できません")
        }
        let dest = directory.appendingPathComponent(name)
        _ = try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
    }

    private final class ProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let report: (Double, Int64) -> Void
        private var observation: NSKeyValueObservation?
        private var lastPercent = -1
        init(report: @escaping (Double, Int64) -> Void) { self.report = report }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            observation = task.progress.observe(\.fractionCompleted) { [weak self] p, _ in
                guard let self else { return }
                let percent = Int(p.fractionCompleted * 100)
                guard percent / 5 != self.lastPercent / 5 else { return }
                self.lastPercent = percent
                self.report(p.fractionCompleted, task.countOfBytesExpectedToReceive)
            }
        }
    }
}

/// 端末内で動く BRouter（J2ObjC で変換した Java 版）。公開サーバーと同じ結果を通信なしで得る
public struct OnDeviceBRouterEngine: RouteEngine {
    public let name = "BRouter（端末内）"
    public static let attribution = "Routing: BRouter (MIT) / © OpenStreetMap contributors (ODbL)"
    let segments: SegmentStore
    let progress: (@Sendable (String) -> Void)?

    public init(segments: SegmentStore, progress: (@Sendable (String) -> Void)? = nil) {
        self.segments = segments
        self.progress = progress
    }

    /// 経由地の範囲から必要な地図データ（周囲0.1°の余裕を含む）
    public static func requiredSegments(for points: [Coordinate]) -> [String] {
        BRouterKit.segmentNames(longitudes: points.map(\.longitude), latitudes: points.map(\.latitude), marginDegrees: 0.1)
    }

    public func route(through points: [Coordinate]) async throws -> BRouterResponse.Parsed {
        guard points.count >= 2 else { throw ServiceError.invalidResponse("地点が2つ以上必要です") }
        let names = Self.requiredSegments(for: points)
        try await segments.ensure(names, progress: progress)
        progress?("登山道を探索中")
        let dir = segments.directory
        let pts = points.map { (longitude: $0.longitude, latitude: $0.latitude) }
        let json: String, network: String
        do {
            (json, network) = try await Task.detached(priority: .userInitiated) {
                try BRouterKit.routeWithNetwork(segmentDirectory: dir, points: pts, timeout: 60)
            }.value
        } catch let f as BRouterKit.Failure {
            throw ServiceError.invalidResponse(Self.explain(f.message))
        }
        let dataDate = names.compactMap { segments.info($0)?.modified }.min()
        let prov = Provenance(source: "BRouter（hiking-mountain・端末内）/ OpenStreetMap", url: nil,
                              attribution: Self.attribution, fetchedAt: dataDate ?? Date(), verification: .unverified,
                              note: "OSMの登山道データから自動生成。地図データ取得日を取得日時としています。通行可否・安全性は保証されません")
        var parsed = try BRouterResponse.parse(data: Data(json.utf8), provenance: prov)
        parsed.network = BRouterNetwork.parse(network)
        return parsed
    }

    static func explain(_ message: String) -> String {
        if message.contains("not mapped in existing datafile") || message.contains("map data missing") {
            return "地点の近くに地図データ上の道が見つかりません（地図データの範囲外か、道から離れた地点）"
        }
        if message.contains("no track found") { return "登山道でつながる経路が見つかりません" }
        if message.contains("operation killed") || message.contains("timeout") { return "探索が時間内に終わりませんでした" }
        return "経路探索に失敗しました：\(message)"
    }
}
