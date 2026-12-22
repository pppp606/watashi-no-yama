import Foundation

/// ルート方向に等間隔で再サンプルした標高列。欠損補間・平滑化・品質情報を持つ。
public struct ElevationProfile: Codable, Hashable, Sendable {
    public struct Gap: Codable, Hashable, Sendable {
        public var startDistance: Double
        public var endDistance: Double
        public var length: Double { endDistance - startDistance }
    }

    public enum Quality: String, Codable, Sendable {
        case good        // 欠損なし、またはごく短い欠損のみ
        case partial     // 一部の区間で長い欠損を補間
        case unavailable // 標高がほぼ得られていない
    }

    public var step: Double
    public var distances: [Double]
    /// 補間後・平滑化前
    public var raw: [Double]
    /// 平滑化後
    public var smoothed: [Double]
    /// 元データで標高がなかった区間
    public var gaps: [Gap]
    public var quality: Quality

    public var count: Int { distances.count }
    public var totalDistance: Double { distances.last ?? 0 }

    public struct Options: Sendable {
        public var step: Double = 10
        /// メディアン窓（m）。スパイク状のノイズを除く
        public var medianWindow: Double = 50
        /// 移動平均窓（m）
        public var meanWindow: Double = 80
        /// この長さを超える欠損は「長い欠損」とする
        public var longGapThreshold: Double = 200
        public init() {}
    }

    public init(route: Route, options: Options = Options()) {
        let total = route.totalDistance
        let step = max(1, options.step)
        let n = max(2, Int((total / step).rounded(.up)) + 1)
        var dists: [Double] = []
        dists.reserveCapacity(n)
        for i in 0..<n { dists.append(min(total, Double(i) * step)) }

        // 元点のうち標高を持つ点を (distance, elevation) にする
        let known = route.points.compactMap { p in p.elevation.map { (p.distance, $0) } }
        var gaps: [Gap] = []
        // 欠損区間（元点基準）
        var gapStart: Double?
        for (i, p) in route.points.enumerated() {
            if p.elevation == nil {
                if gapStart == nil { gapStart = i > 0 ? route.points[i - 1].distance : p.distance }
            } else if let s = gapStart {
                gaps.append(Gap(startDistance: s, endDistance: p.distance))
                gapStart = nil
            }
        }
        if let s = gapStart { gaps.append(Gap(startDistance: s, endDistance: total)) }

        var raw = [Double](repeating: 0, count: dists.count)
        if known.isEmpty {
            self.step = step; self.distances = dists; self.raw = raw; self.smoothed = raw
            self.gaps = [Gap(startDistance: 0, endDistance: total)]
            self.quality = .unavailable
            return
        }
        // 既知点の線形補間（端は最寄り値で保持）
        var k = 0
        for (i, d) in dists.enumerated() {
            while k + 1 < known.count && known[k + 1].0 < d { k += 1 }
            if d <= known[0].0 { raw[i] = known[0].1; continue }
            if k + 1 >= known.count { raw[i] = known[known.count - 1].1; continue }
            let (d0, e0) = known[k], (d1, e1) = known[k + 1]
            raw[i] = d1 > d0 ? e0 + (e1 - e0) * (d - d0) / (d1 - d0) : e0
        }
        let medianHalf = max(0, Int((options.medianWindow / step / 2).rounded()))
        let meanHalf = max(0, Int((options.meanWindow / step / 2).rounded()))
        let smoothed = Self.movingMean(Self.movingMedian(raw, half: medianHalf), half: meanHalf)

        let missingLength = gaps.reduce(0) { $0 + $1.length }
        let longGaps = gaps.filter { $0.length > options.longGapThreshold }
        let quality: Quality
        if total > 0 && missingLength / total > 0.5 { quality = .unavailable }
        else if !longGaps.isEmpty { quality = .partial }
        else { quality = .good }

        self.step = step
        self.distances = dists
        self.raw = raw
        self.smoothed = smoothed
        self.gaps = gaps
        self.quality = quality
    }

    /// 平滑化標高を距離で補間して返す
    public func elevation(at distance: Double) -> Double {
        guard count > 0 else { return 0 }
        let x = min(max(0, distance), totalDistance) / step
        let i = min(count - 1, Int(x))
        let j = min(count - 1, i + 1)
        let t = x - Double(i)
        return smoothed[i] + (smoothed[j] - smoothed[i]) * t
    }

    public func isInLongGap(_ distance: Double, threshold: Double = 200) -> Bool {
        gaps.contains { $0.length > threshold && $0.startDistance <= distance && distance <= $0.endDistance }
    }

    /// 区間の累積上昇・下降（平滑化後）
    public func ascentDescent(from a: Double = 0, to b: Double? = nil) -> (ascent: Double, descent: Double) {
        let end = b ?? totalDistance
        guard end > a else { return (0, 0) }
        var up = 0.0, down = 0.0
        var prev = elevation(at: a)
        var d = (floor(a / step) + 1) * step
        while d < end {
            let e = elevation(at: d)
            if e > prev { up += e - prev } else { down += prev - e }
            prev = e
            d += step
        }
        let e = elevation(at: end)
        if e > prev { up += e - prev } else { down += prev - e }
        return (up, down)
    }

    static func movingMedian(_ v: [Double], half: Int) -> [Double] {
        guard half > 0, v.count > 2 else { return v }
        var out = v
        for i in v.indices {
            let lo = max(0, i - half), hi = min(v.count - 1, i + half)
            let w = v[lo...hi].sorted()
            out[i] = w[w.count / 2]
        }
        return out
    }

    static func movingMean(_ v: [Double], half: Int) -> [Double] {
        guard half > 0, v.count > 2 else { return v }
        var prefix = [0.0]
        prefix.reserveCapacity(v.count + 1)
        for x in v { prefix.append(prefix.last! + x) }
        var out = v
        for i in v.indices {
            let lo = max(0, i - half), hi = min(v.count - 1, i + half)
            out[i] = (prefix[hi + 1] - prefix[lo]) / Double(hi - lo + 1)
        }
        return out
    }
}
