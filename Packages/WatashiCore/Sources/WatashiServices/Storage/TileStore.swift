import Foundation
import ImageIO
import CoreGraphics
import WatashiCore

/// 端末内のタイル保存（地図・標高）。オフラインで読み出す
public final class TileStore: @unchecked Sendable {
    public enum Layer: String, Sendable, CaseIterable {
        /// 地理院タイル 標準地図
        case gsiStd = "std"
        /// 地理院タイル 淡色地図
        case gsiPale = "pale"
        case dem10b = "dem_png"
        case dem5a = "dem5a_png"

        public var fileExtension: String { "png" }
        public func url(_ t: TileID) -> URL {
            URL(string: "https://cyberjapandata.gsi.go.jp/xyz/\(rawValue)/\(t.z)/\(t.x)/\(t.y).png")!
        }
        public var attribution: String {
            switch self {
            case .gsiStd, .gsiPale: "地理院タイル（国土地理院）"
            case .dem10b, .dem5a: GSIDEM.attribution
            }
        }
    }

    public let root: URL
    private let fm = FileManager.default
    private var demCache: [TileID: GSIDEM.Grid] = [:]
    private var missingDEM = Set<TileID>()
    private let lock = NSLock()

    public init(root: URL) {
        self.root = root
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    public static func appDefault() -> TileStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return TileStore(root: base.appendingPathComponent("tiles", isDirectory: true))
    }

    public func path(_ layer: Layer, _ t: TileID) -> URL {
        root.appendingPathComponent("\(layer.rawValue)/\(t.z)/\(t.x)/\(t.y).\(layer.fileExtension)")
    }

    public func has(_ layer: Layer, _ t: TileID) -> Bool { fm.fileExists(atPath: path(layer, t).path) }

    public func data(_ layer: Layer, _ t: TileID) -> Data? { try? Data(contentsOf: path(layer, t)) }

    public func save(_ data: Data, _ layer: Layer, _ t: TileID) throws {
        let p = path(layer, t)
        try fm.createDirectory(at: p.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: p, options: .atomic)
    }

    /// 保存済み容量（バイト）
    public func totalBytes() -> Int {
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total = 0
        for case let u as URL in e { total += (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        return total
    }

    /// 標高タイルのデコード（メモリにキャッシュ）
    public func demGrid(_ layer: GSIDEM.Layer, _ t: TileID) -> GSIDEM.Grid? {
        lock.lock(); defer { lock.unlock() }
        if let g = demCache[t] { return g }
        if missingDEM.contains(t) { return nil }
        let l: Layer = layer == .dem5a ? .dem5a : .dem10b
        guard let d = data(l, t), let rgba = Self.decodeRGBA(d) else { missingDEM.insert(t); return nil }
        let g = GSIDEM.Grid(tile: t, rgba: rgba)
        if demCache.count > 64 { demCache.removeAll() }
        demCache[t] = g
        return g
    }

    /// PNG → RGBA8（256×256）
    public static func decodeRGBA(_ data: Data) -> [UInt8]? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
              img.width == 256, img.height == 256 else { return nil }
        var buf = [UInt8](repeating: 0, count: 256 * 256 * 4)
        let ok = buf.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(data: ptr.baseAddress, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 256 * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: 256, height: 256))
            return true
        }
        return ok ? buf : nil
    }
}

/// タイルの事前ダウンロード（ルート沿いの帯のみ、逐次・少数並列で取得）
public struct TileDownloader: Sendable {
    let store: TileStore
    let http: HTTPClient
    public init(store: TileStore, http: HTTPClient = URLSessionHTTPClient()) {
        self.store = store
        self.http = http
    }

    public struct Progress: Sendable {
        public var done: Int
        public var total: Int
        public var failed: Int
    }

    /// 地理院の標高タイルは範囲外（海など）で404を返すため、失敗ではなくデータなしとして扱う
    public func download(_ layer: TileStore.Layer, tiles: [TileID], concurrency: Int = 3,
                         progress: @Sendable (Progress) -> Void = { _ in }) async throws -> Progress {
        let todo = tiles.filter { !store.has(layer, $0) }
        var p = Progress(done: tiles.count - todo.count, total: tiles.count, failed: 0)
        progress(p)
        var index = 0
        while index < todo.count {
            try Task.checkCancellation()
            let batch = Array(todo[index..<min(todo.count, index + concurrency)])
            index += batch.count
            let results = await withTaskGroup(of: Bool.self) { group -> [Bool] in
                for t in batch {
                    group.addTask {
                        do {
                            let (data, resp) = try await http.send(AppHTTP.request(layer.url(t), timeout: 30))
                            if resp.statusCode == 200 { try store.save(data, layer, t); return true }
                            return resp.statusCode == 404
                        } catch { return false }
                    }
                }
                var out: [Bool] = []
                for await r in group { out.append(r) }
                return out
            }
            p.done += results.count
            p.failed += results.filter { !$0 }.count
            progress(p)
            if p.failed > 0 && p.failed == p.done { throw ServiceError.offline }
        }
        return p
    }
}

/// 標高補完サービス（DEM5A を優先し、なければ DEM10B）
public struct DEMElevationService: Sendable {
    let store: TileStore
    let downloader: TileDownloader
    public init(store: TileStore, http: HTTPClient = URLSessionHTTPClient()) {
        self.store = store
        self.downloader = TileDownloader(store: store, http: http)
    }

    public static func tiles(for route: Route, layer: GSIDEM.Layer) -> [TileID] {
        Array(Set(route.coordinates.map { TileID.locate($0, zoom: layer.zoom).0 })).sorted()
    }

    public func prefetch(route: Route) async throws {
        _ = try await downloader.download(.dem10b, tiles: Self.tiles(for: route, layer: .dem10b))
        _ = try? await downloader.download(.dem5a, tiles: Self.tiles(for: route, layer: .dem5a))
    }

    public func sample(_ c: Coordinate) -> Double? {
        GSIDEM.sample(c, layer: .dem5a) { store.demGrid(.dem5a, $0) } ?? GSIDEM.sample(c, layer: .dem10b) { store.demGrid(.dem10b, $0) }
    }

    /// 保存済みタイルでルートの標高を補完・置換する
    public func apply(to route: Route, policy: GSIDEM.Policy) -> (Route, filled: Int, failed: Int) {
        GSIDEM.apply(to: route, policy: policy, sampler: sample)
    }
}

/// オフライン地図の範囲（ルートの帯）
public enum OfflineMapPlan {
    public static let zooms = 12...17
    public static func tiles(for route: Route) -> [TileID] {
        var out: [TileID] = []
        for z in zooms {
            let buffer: Double = z >= 16 ? 300 : (z >= 14 ? 600 : 1500)
            out += TileID.corridor(route.coordinates, bufferMeters: buffer, zoom: z)
        }
        return out
    }
}

/// 計画ごとに保存するタイル（地図・標高）。計画を削除したとき、他の計画で使わないものを消すために使う
public enum OfflinePlanFiles {
    public static func tiles(for route: Route, store: TileStore) -> Set<String> {
        var out = Set<String>()
        let map = OfflineMapPlan.tiles(for: route)
        for t in map { out.insert(TileStore.key(.gsiStd, t)) }
        // 標準地図が揃っていない計画（以前に淡色地図で保存したもの）は淡色地図も残す
        if !map.allSatisfy({ store.has(.gsiStd, $0) }) {
            for t in map { out.insert(TileStore.key(.gsiPale, t)) }
        }
        for t in DEMElevationService.tiles(for: route, layer: .dem10b) { out.insert(TileStore.key(.dem10b, t)) }
        for t in DEMElevationService.tiles(for: route, layer: .dem5a) { out.insert(TileStore.key(.dem5a, t)) }
        return out
    }
}

extension TileStore {
    public static func key(_ layer: Layer, _ t: TileID) -> String { "\(layer.rawValue)/\(t.z)/\(t.x)/\(t.y).\(layer.fileExtension)" }
    /// keep に含まれないタイルを消す（空になったフォルダも消す）。消した数を返す
    @discardableResult
    public func removeAll(except keep: Set<String>) -> Int {
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return 0 }
        var removed = 0
        var dirs: [URL] = []
        for case let u as URL in e {
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { dirs.append(u); continue }
            // 比較は root からの相対パス（"std/16/x/y.png"）。/var と /private/var の違いに左右されないように
            let key = u.pathComponents.suffix(4).joined(separator: "/")
            if !keep.contains(key), (try? FileManager.default.removeItem(at: u)) != nil { removed += 1 }
        }
        for d in dirs.sorted(by: { $0.path.count > $1.path.count }) {
            if (try? FileManager.default.contentsOfDirectory(atPath: d.path))?.isEmpty == true { try? FileManager.default.removeItem(at: d) }
        }
        return removed
    }
}
