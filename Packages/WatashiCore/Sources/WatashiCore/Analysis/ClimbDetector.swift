import Foundation

/// 鞍部（谷）から次のピークまでの主な登り。
public struct ClimbSegment: Codable, Hashable, Sendable {
    public var startDistance: Double
    public var endDistance: Double
    public var startElevation: Double
    public var endElevation: Double
    public var gain: Double { endElevation - startElevation }
    public var length: Double { endDistance - startDistance }
}

/// 標高列の平滑化結果から登り返しを検出する。
///
/// ヒステリシス方式：直近の最低点から minGain 以上上がったら「登り開始（鞍部確定）」、
/// 直近の最高点から minDrop 以上下がったら「ピーク確定」とする。
/// これより小さな上下動は無視されるため、数 m のノイズで回数は増えない。
public struct ClimbDetector: Sendable {
    public struct Options: Codable, Hashable, Sendable {
        /// 登りとして数える最低標高差（m）
        public var minGain: Double = 30
        /// ピークを確定する下りの標高差（m）。小さな下りで登りが分割されないように
        public var minDrop: Double = 20
        /// 登りとして数える最小の水平距離（m）
        public var minLength: Double = 150
        public init(minGain: Double = 30, minDrop: Double = 20, minLength: Double = 150) {
            self.minGain = minGain
            self.minDrop = minDrop
            self.minLength = minLength
        }
    }

    public var options: Options
    public init(options: Options = Options()) { self.options = options }

    public func detect(profile: ElevationProfile) -> [ClimbSegment] {
        detect(distances: profile.distances, elevations: profile.smoothed)
    }

    public func detect(distances: [Double], elevations: [Double]) -> [ClimbSegment] {
        guard distances.count == elevations.count, elevations.count >= 2 else { return [] }
        var climbs: [ClimbSegment] = []
        enum State { case seekingClimb, climbing }
        var state = State.seekingClimb
        var minIdx = 0
        var maxIdx = 0
        var valleyIdx = 0

        for i in 1..<elevations.count {
            let e = elevations[i]
            switch state {
            case .seekingClimb:
                if e < elevations[minIdx] { minIdx = i }
                if e - elevations[minIdx] >= options.minGain {
                    valleyIdx = minIdx
                    maxIdx = i
                    state = .climbing
                }
            case .climbing:
                if e > elevations[maxIdx] { maxIdx = i }
                if elevations[maxIdx] - e >= options.minDrop {
                    append(&climbs, valleyIdx, maxIdx, distances, elevations)
                    minIdx = i
                    state = .seekingClimb
                }
            }
        }
        if state == .climbing { append(&climbs, valleyIdx, maxIdx, distances, elevations) }
        return climbs
    }

    private func append(_ climbs: inout [ClimbSegment], _ s: Int, _ e: Int, _ d: [Double], _ h: [Double]) {
        let c = ClimbSegment(startDistance: d[s], endDistance: d[e], startElevation: h[s], endElevation: h[e])
        guard c.gain >= options.minGain, c.length >= options.minLength else { return }
        climbs.append(c)
    }
}

/// 現在位置以降の残りの登り返し
public struct RemainingClimbs: Hashable, Sendable {
    public struct Item: Hashable, Sendable {
        public var climb: ClimbSegment
        /// 現在地から登り始めまでの距離（登り途中なら 0）
        public var distanceToStart: Double
        /// この登りで残っている標高差
        public var remainingGain: Double
        public var isInProgress: Bool
    }
    public var items: [Item]
    /// 残りの累積上昇（平滑化標高、全ての上り）
    public var remainingAscent: Double
    public var remainingDescent: Double
    public var count: Int { items.count }
    public var next: Item? { items.first }

    /// - Parameter minRemainingGain: 登り途中の残り標高差がこれ未満なら「もう越えた」とみなす
    public init(climbs: [ClimbSegment], profile: ElevationProfile, at distance: Double, minRemainingGain: Double = 10) {
        var items: [Item] = []
        let here = profile.elevation(at: distance)
        for c in climbs where c.endDistance > distance {
            if c.startDistance <= distance {
                let remaining = c.endElevation - max(here, c.startElevation)
                if remaining >= minRemainingGain {
                    items.append(Item(climb: c, distanceToStart: 0, remainingGain: remaining, isInProgress: true))
                }
            } else {
                items.append(Item(climb: c, distanceToStart: c.startDistance - distance, remainingGain: c.gain, isInProgress: false))
            }
        }
        self.items = items
        let ad = profile.ascentDescent(from: distance)
        remainingAscent = ad.ascent
        remainingDescent = ad.descent
    }
}
