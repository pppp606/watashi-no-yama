import Foundation
import Testing
@testable import WatashiCore

@Suite("過去の登山の軌跡の要約")
struct TrackSummaryTests {
    /// 2km：前半1kmで200m登り、後半1kmで100m下る
    let route = TS.route([(0, 0), (2000, 0)]) { d in d <= 1000 ? 500 + d * 0.2 : 700 - (d - 1000) * 0.1 }

    @Test func distanceAndElevationFromDEM() {
        let fixes = TS.walk(route: route, speed: 1, interval: 10, noise: 2)
        let s = TrackSummary(fixes: fixes) { c in
            let x = TS.proj.project(c).x
            return x <= 1000 ? 500 + x * 0.2 : 700 - (x - 1000) * 0.1
        }
        #expect(abs(s.distance - 2000) < 120)
        #expect(abs(s.ascent - 200) < 20)
        #expect(abs(s.descent - 100) < 20)
        #expect(s.elevationSource == .dem)
        #expect(abs(s.elapsedSeconds - 2000) < 20)
    }

    @Test func stopJitterDoesNotAddDistance() {
        var fixes = TS.walk(route: route, speed: 1, interval: 10, noise: 2, to: 1000)
        // 30分休憩（その場で ±5m ゆれる）
        let restStart = fixes.last!.timestamp
        var rng = TS.RNG(state: 7)
        let here = TS.proj.project(fixes.last!.coordinate)
        for k in 1...180 {
            let p = here + SIMD2(rng.gaussian() * 4, rng.gaussian() * 4)
            fixes.append(LocationFix(coordinate: TS.proj.unproject(p), horizontalAccuracy: 8, timestamp: restStart.addingTimeInterval(Double(k) * 10)))
        }
        let s = TrackSummary(fixes: fixes) { _ in nil }
        #expect(s.distance < 1150)
        #expect(s.stoppedSeconds > 1500)
        #expect(s.movingSeconds < 1200)
        #expect(s.elevationSource == .none)
    }

    @Test func dropsJumpsAndPoorFixes() {
        var fixes = TS.walk(route: route, speed: 1, interval: 10, noise: 2)
        // 途中に 2km 先への飛びと、精度の悪い測位
        fixes[50].coordinate = TS.c(500, 2000)
        fixes[80].horizontalAccuracy = 300
        fixes[80].coordinate = TS.c(800, -900)
        let s = TrackSummary(fixes: fixes) { _ in 500 }
        #expect(abs(s.distance - 2000) < 120)
    }

    @Test func gpsAltitudeFallback() {
        let fixes = TS.walk(route: route, speed: 1, interval: 10, noise: 2).map { f -> LocationFix in
            var g = f
            let x = TS.proj.project(f.coordinate).x
            g.altitude = x <= 1000 ? 500 + x * 0.2 : 700 - (x - 1000) * 0.1
            g.verticalAccuracy = 10
            return g
        }
        let s = TrackSummary(fixes: fixes) { _ in nil }
        #expect(s.elevationSource == .gps)
        #expect(abs(s.ascent - 200) < 25)
    }
}
