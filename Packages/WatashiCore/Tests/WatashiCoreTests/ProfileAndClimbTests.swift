import Foundation
import Testing
@testable import WatashiCore

@Suite("標高断面・登り返し")
struct ClimbTests {
    /// 2つの大きな登り（+200m, +150m）に ±4m のノイズ
    static func twoClimbRoute(noise: Double = 4, seed: UInt64 = 7) -> Route {
        var rng = TS.RNG(state: seed)
        return TS.route([(0, 0), (6000, 0)]) { d in
            let base: Double
            switch d {
            case ..<1000: base = 400
            case ..<2000: base = 400 + (d - 1000) * 0.2   // → 600
            case ..<3000: base = 600 - (d - 2000) * 0.15  // → 450
            case ..<4000: base = 450 + (d - 3000) * 0.15  // → 600
            default: base = 600 - (d - 4000) * 0.1        // → 400
            }
            return base + (rng.next() - 0.5) * 2 * noise
        }
    }

    @Test func detectsMajorClimbsIgnoringNoise() {
        let p = ElevationProfile(route: Self.twoClimbRoute())
        let climbs = ClimbDetector().detect(profile: p)
        #expect(climbs.count == 2)
        #expect(abs(climbs[0].gain - 200) < 15)
        #expect(abs(climbs[1].gain - 150) < 15)
    }

    @Test func countStableAcrossNoiseSeeds() {
        for seed in 1...20 as ClosedRange<UInt64> {
            let p = ElevationProfile(route: Self.twoClimbRoute(noise: 8, seed: seed))
            #expect(ClimbDetector().detect(profile: p).count == 2, "seed \(seed)")
        }
    }

    @Test func smallBumpsAreNotClimbs() {
        // 15m の起伏の繰り返し（閾値30m未満）
        let r = TS.route([(0, 0), (5000, 0)]) { 500 + 7.5 * sin($0 / 200) }
        #expect(ClimbDetector().detect(profile: ElevationProfile(route: r)).isEmpty)
    }

    @Test func thresholdsAreAdjustable() {
        let r = TS.route([(0, 0), (5000, 0)]) { 500 + 15 * sin($0 / 300) }
        #expect(ClimbDetector().detect(profile: ElevationProfile(route: r)).isEmpty)
        let lenient = ClimbDetector(options: .init(minGain: 20, minDrop: 10, minLength: 100))
        #expect(lenient.detect(profile: ElevationProfile(route: r)).count >= 2)
    }

    @Test func remainingClimbsFromPosition() {
        let p = ElevationProfile(route: Self.twoClimbRoute(noise: 0))
        let climbs = ClimbDetector().detect(profile: p)
        #expect(RemainingClimbs(climbs: climbs, profile: p, at: 0).count == 2)
        let mid = RemainingClimbs(climbs: climbs, profile: p, at: 1500) // 1本目の途中
        #expect(mid.count == 2)
        #expect(mid.next!.isInProgress)
        #expect(abs(mid.next!.remainingGain - 100) < 10)
        #expect(RemainingClimbs(climbs: climbs, profile: p, at: 2500).count == 1)
        let end = RemainingClimbs(climbs: climbs, profile: p, at: 4500)
        #expect(end.count == 0)
        #expect(end.remainingAscent < 5)
        let total = RemainingClimbs(climbs: climbs, profile: p, at: 0).remainingAscent
        // 平滑化で尖った頂点・鞍部が数mずつ丸められる
        #expect(abs(total - 350) < 15, "\(total)")
    }

    @Test func missingElevationInterpolatedAndFlagged() {
        // 1000〜1600m が欠損
        let r = TS.route([(0, 0), (3000, 0)]) { d in (1000...1600).contains(d) ? nil : 400 + d * 0.05 }
        let p = ElevationProfile(route: r)
        #expect(p.quality == .partial)
        #expect(p.isInLongGap(1300))
        #expect(abs(p.elevation(at: 1300) - (400 + 1300 * 0.05)) < 3) // 線形補間
        let none = ElevationProfile(route: TS.route([(0, 0), (1000, 0)]) { _ in nil })
        #expect(none.quality == .unavailable)
        // 標高が全くない場合は登り返しを推定しない（UIで不明表示）
        #expect(ClimbDetector().detect(profile: none).isEmpty)
    }

    @Test func spikeRemovedByMedian() {
        let r = TS.route([(0, 0), (2000, 0)]) { d in abs(d - 1000) < 15 ? 900 : 500 }
        let p = ElevationProfile(route: r)
        #expect(p.smoothed.max()! < 520)
        #expect(ClimbDetector().detect(profile: p).isEmpty)
    }
}
