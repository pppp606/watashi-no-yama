import Foundation

/// Webメルカトルのタイル座標
public struct TileID: Codable, Hashable, Sendable, Comparable {
    public var z: Int, x: Int, y: Int
    public init(z: Int, x: Int, y: Int) { self.z = z; self.x = x; self.y = y }
    public static func < (a: Self, b: Self) -> Bool { (a.z, a.x, a.y) < (b.z, b.x, b.y) }

    /// 座標を含むタイルと、タイル内のピクセル位置（0..<256 の実数）
    public static func locate(_ c: Coordinate, zoom z: Int, tileSize: Double = 256) -> (TileID, px: Double, py: Double) {
        let n = pow(2.0, Double(z))
        let xf = (c.longitude + 180) / 360 * n
        let φ = c.latitude * .pi / 180
        let yf = (1 - log(tan(φ) + 1 / cos(φ)) / .pi) / 2 * n
        let x = Int(floor(xf)), y = Int(floor(yf))
        return (TileID(z: z, x: x, y: y), (xf - Double(x)) * tileSize, (yf - Double(y)) * tileSize)
    }

    /// 範囲を覆うタイル
    public static func covering(_ b: BoundingBox, zoom z: Int) -> [TileID] {
        let a = locate(Coordinate(latitude: b.maxLatitude, longitude: b.minLongitude), zoom: z).0
        let c = locate(Coordinate(latitude: b.minLatitude, longitude: b.maxLongitude), zoom: z).0
        var out: [TileID] = []
        for x in a.x...c.x { for y in a.y...c.y { out.append(TileID(z: z, x: x, y: y)) } }
        return out
    }

    /// ルートの両側 bufferMeters の帯を覆うタイル（矩形全体より少ない）
    public static func corridor(_ coords: [Coordinate], bufferMeters: Double, zoom z: Int) -> [TileID] {
        var set = Set<TileID>()
        var prev: Coordinate?
        for c in coords {
            // 点間を補間して、タイルの取りこぼしを防ぐ
            var samples = [c]
            if let p = prev {
                let d = Geo.distance(p, c)
                let n = Int(d / 100)
                if n > 0 { samples = (1...n).map { Geo.interpolate(p, c, Double($0) / Double(n + 1)) } + [c] }
            }
            for s in samples {
                if let bb = BoundingBox([s])?.expanded(byMeters: bufferMeters) { set.formUnion(covering(bb, zoom: z)) }
            }
            prev = c
        }
        return set.sorted()
    }
}

/// 国土地理院 標高タイル（PNG）。出典：国土地理院（標高タイル・基盤地図情報数値標高モデル）
public enum GSIDEM {
    public enum Layer: String, Codable, Sendable, CaseIterable {
        /// DEM5A（航空レーザ測量、z15）
        case dem5a = "dem5a_png"
        /// DEM10B（z14）。全国を覆う
        case dem10b = "dem_png"

        public var zoom: Int { self == .dem5a ? 15 : 14 }
        public var label: String { self == .dem5a ? "DEM5A" : "DEM10B" }
    }

    public static func url(layer: Layer, tile: TileID) -> URL {
        URL(string: "https://cyberjapandata.gsi.go.jp/xyz/\(layer.rawValue)/\(tile.z)/\(tile.x)/\(tile.y).png")!
    }

    public static let attribution = "地理院タイル（標高タイル（基盤地図情報数値標高モデル））を加工して作成"

    /// PNGのRGBから標高（m）。無効値は nil
    public static func elevation(r: UInt8, g: UInt8, b: UInt8) -> Double? {
        let x = Int(r) << 16 | Int(g) << 8 | Int(b)
        let two23 = 1 << 23
        if x == two23 { return nil }
        return x < two23 ? Double(x) * 0.01 : Double(x - (1 << 24)) * 0.01
    }

    /// デコード済みの標高タイル（256×256、無効値は NaN）
    public struct Grid: Sendable {
        public var tile: TileID
        public var values: [Float]
        public init(tile: TileID, values: [Float]) {
            precondition(values.count == 256 * 256)
            self.tile = tile
            self.values = values
        }

        /// RGBA8 バイト列（256×256）から作る
        public init(tile: TileID, rgba: [UInt8]) {
            var v = [Float](repeating: .nan, count: 256 * 256)
            for i in 0..<(256 * 256) {
                if rgba[i * 4 + 3] == 0 { continue } // 透過 = データなし
                if let e = GSIDEM.elevation(r: rgba[i * 4], g: rgba[i * 4 + 1], b: rgba[i * 4 + 2]) { v[i] = Float(e) }
            }
            self.tile = tile
            self.values = v
        }

        public func value(px: Int, py: Int) -> Float {
            values[min(255, max(0, py)) * 256 + min(255, max(0, px))]
        }

        public var data: Data { values.withUnsafeBufferPointer { Data(buffer: $0) } }
        public init?(tile: TileID, data: Data) {
            guard data.count == 256 * 256 * 4 else { return nil }
            self.tile = tile
            self.values = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
    }

    /// 双線形補間で標高を得る。近傍に無効値がある場合は有効な値の平均、全て無効なら nil
    public static func sample(_ c: Coordinate, layer: Layer, grid: (TileID) -> Grid?) -> Double? {
        let (tile, px, py) = TileID.locate(c, zoom: layer.zoom)
        guard let g = grid(tile) else { return nil }
        let x0 = Int(floor(px - 0.5)), y0 = Int(floor(py - 0.5))
        let tx = px - 0.5 - Double(x0), ty = py - 0.5 - Double(y0)
        let vals = [(x0, y0, (1 - tx) * (1 - ty)), (x0 + 1, y0, tx * (1 - ty)), (x0, y0 + 1, (1 - tx) * ty), (x0 + 1, y0 + 1, tx * ty)]
        var sum = 0.0, wsum = 0.0
        for (x, y, w) in vals {
            let v = g.value(px: x, py: y)
            if v.isFinite { sum += Double(v) * w; wsum += w }
        }
        return wsum > 0 ? sum / wsum : nil
    }

    /// ルートの標高を補完する。
    /// - policy: .fillMissing は欠損のみ、.replaceAll は全点をDEMで置き換え（GPS記録の標高は誤差が大きいため）
    public enum Policy: Sendable { case fillMissing, replaceAll }

    public static func apply(to route: Route, policy: Policy, sampler: (Coordinate) -> Double?) -> (Route, filled: Int, failed: Int) {
        var r = route
        var filled = 0, failed = 0
        for i in r.points.indices {
            if policy == .fillMissing && r.points[i].elevation != nil { continue }
            if let e = sampler(r.points[i].coordinate) {
                r.points[i].elevation = e
                r.points[i].elevationSource = .gsiDEM
                filled += 1
            } else if r.points[i].elevation == nil {
                failed += 1
            }
        }
        return (r, filled, failed)
    }
}
