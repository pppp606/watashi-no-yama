import Foundation
import Testing
@testable import WatashiCore

@Suite("ルート投影・逸脱")
struct MatchingTests {
    func fix(_ x: Double, _ y: Double, t: Double, acc: Double = 8, course: Double? = nil, speed: Double? = nil) -> LocationFix {
        LocationFix(coordinate: TS.c(x, y), horizontalAccuracy: acc, timestamp: TS.t0.addingTimeInterval(t), course: course, speed: speed)
    }

    @Test func projectsOntoStraightRoute() {
        let r = TS.route([(0, 0), (1000, 0)])
        let m = RouteMatcher(route: r).match(fix(400, 12, t: 0), previous: nil)
        #expect(abs(m.progress - 400) < 2)
        #expect(abs(m.lateralDistance - 12) < 1)
    }

    @Test func outAndBackDoesNotJumpToOtherLeg() {
        // 往路と復路が同じ道（往復）
        let r = TS.route([(0, 0), (0, 1000), (0, 0)])
        let matcher = RouteMatcher(route: r)
        var prev: RouteMatch?
        var t = 0.0
        for y in stride(from: 0.0, through: 1000, by: 50) {
            prev = matcher.match(fix(3, y, t: t, course: 0, speed: 1), previous: prev); t += 50
        }
        #expect(abs(prev!.progress - 1000) < 30)
        // 復路
        for y in stride(from: 950.0, through: 300, by: -50) {
            prev = matcher.match(fix(-3, y, t: t, course: 180, speed: 1), previous: prev); t += 50
        }
        #expect(abs(prev!.progress - 1700) < 30)
    }

    @Test func switchbacksStayOnCurrentLeg() {
        // 30m間隔のつづら折り
        let r = TS.route([(0, 0), (300, 0), (300, 30), (0, 30), (0, 60), (300, 60)])
        let matcher = RouteMatcher(route: r)
        var prev: RouteMatch?
        var t = 0.0
        // 1本目を進む。GPS誤差で上の段（y=30）に近い値が出ても飛ばない
        for x in stride(from: 0.0, through: 280, by: 20) {
            let y = x == 200 ? 18.0 : 3.0
            prev = matcher.match(fix(x, y, t: t, acc: 15), previous: prev); t += 20
        }
        #expect(prev!.progress < 300)
        // 上の段の出発点（x=300 付近→戻る方向）
        prev = matcher.match(fix(300, 15, t: t), previous: prev); t += 20
        for x in stride(from: 280.0, through: 100, by: -20) {
            prev = matcher.match(fix(x, 30, t: t), previous: prev); t += 20
        }
        #expect(abs(prev!.progress - (330 + 200)) < 30)
    }

    @Test func loopStartIsNotConfusedWithEnd() {
        let r = TS.route([(0, 0), (500, 0), (500, 500), (0, 500), (0, 5)])
        let matcher = RouteMatcher(route: r)
        let first = matcher.match(fix(5, 2, t: 0), previous: nil)
        #expect(first.progress < 20)
        // 最後の区間で始点付近に戻ってきた
        let late = RouteMatch(progress: 1950, lateralDistance: 0, segmentIndex: 0, projected: TS.c(0, 50), timestamp: TS.t0.addingTimeInterval(1800), isAmbiguous: false)
        let end = matcher.match(fix(0, 10, t: 1830), previous: late)
        #expect(end.progress > 1900)
    }

    @Test func singleOutlierDoesNotTriggerDeviation() {
        let r = TS.route([(0, 0), (2000, 0)])
        let matcher = RouteMatcher(route: r)
        var det = DeviationDetector()
        var prev: RouteMatch?
        var events: [DeviationEvent] = []
        for i in 0..<40 {
            let y = i == 10 ? 120.0 : 2.0 // 1回だけ大きく外れる
            let f = fix(Double(i) * 20, y, t: Double(i) * 15)
            let m = matcher.match(f, previous: prev); prev = m
            if let e = det.update(match: m, accuracy: f.horizontalAccuracy) { events.append(e) }
        }
        #expect(events.isEmpty)
        #expect(det.state == .onRoute)
    }

    @Test func sustainedDeviationTriggersAndHysteresisReturns() {
        let r = TS.route([(0, 0), (2000, 0)])
        let matcher = RouteMatcher(route: r)
        var det = DeviationDetector()
        var prev: RouteMatch?
        var events: [DeviationEvent] = []
        var t = 0.0
        func step(_ x: Double, _ y: Double, acc: Double = 8) {
            let f = fix(x, y, t: t, acc: acc); t += 15
            let m = matcher.match(f, previous: prev); prev = m
            if let e = det.update(match: m, accuracy: acc) { events.append(e) }
        }
        for i in 0..<10 { step(Double(i) * 20, 0) }
        for i in 0..<8 { step(200, 20 + Double(i) * 15) } // 支尾根に入り込む
        #expect(events.first.map { if case .leftRoute = $0 { true } else { false } } == true)
        #expect(det.state.isOffRoute)
        // 閾値付近（30m）ではまだ戻ったことにしない
        step(200, 30); step(200, 30)
        #expect(det.state.isOffRoute)
        step(200, 5); step(200, 3)
        #expect(events.last == .returnedToRoute)
    }

    @Test func poorAccuracyDoesNotDecide() {
        let r = TS.route([(0, 0), (2000, 0)])
        let matcher = RouteMatcher(route: r)
        var det = DeviationDetector()
        for i in 0..<20 {
            let f = fix(Double(i) * 20, 150, t: Double(i) * 15, acc: 120)
            let m = matcher.match(f, previous: nil)
            #expect(det.update(match: m, accuracy: 120) == nil)
        }
        #expect(det.state == .degraded(accuracy: 120))
        // 精度に応じて閾値が広がる
        #expect(det.threshold(forAccuracy: 40) > det.threshold(forAccuracy: 5))
    }

    @Test func signalLostAfterTimeout() {
        var det = DeviationDetector()
        let r = TS.route([(0, 0), (100, 0)])
        let m = RouteMatcher(route: r).match(fix(10, 0, t: 0), previous: nil)
        det.update(match: m, accuracy: 5)
        #expect(det.checkTimeout(now: TS.t0.addingTimeInterval(60)) == nil)
        #expect(det.checkTimeout(now: TS.t0.addingTimeInterval(400)) == .signalLost(lastFix: TS.t0))
        #expect(det.state == .lost(lastFix: TS.t0))
    }
}
