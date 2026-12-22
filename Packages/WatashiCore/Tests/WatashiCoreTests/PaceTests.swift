import Foundation
import Testing
@testable import WatashiCore

@Suite("傾斜分類・時間積算・個人モデル")
struct PaceTests {
    @Test func gradeClassification() {
        #expect(GradeClass(grade: 0) == .flat)
        #expect(GradeClass(grade: 0.059) == .flat)
        #expect(GradeClass(grade: 0.06) == .up)
        #expect(GradeClass(grade: 0.19) == .up)
        #expect(GradeClass(grade: 0.2) == .steepUp)
        #expect(GradeClass(grade: -0.06) == .down)
        #expect(GradeClass(grade: -0.25) == .steepDown)
    }

    @Test func genericModelDIN() {
        // 平坦 4km = 1時間
        #expect(abs(GenericPaceModel.movingTime(RouteSegment(startDistance: 0, endDistance: 4000, ascent: 0, descent: 0)) - 3600) < 1)
        // 1km で 300m 登り：水平0.25h, 垂直1h → 1 + 0.125 = 1.125h
        #expect(abs(GenericPaceModel.movingTime(RouteSegment(startDistance: 0, endDistance: 1000, ascent: 300, descent: 0)) - 4050) < 1)
        // 1km で 500m 下り：水平0.25h, 垂直1h → 1.125h
        #expect(abs(GenericPaceModel.movingTime(RouteSegment(startDistance: 0, endDistance: 1000, ascent: 0, descent: 500)) - 4050) < 1)
    }

    @Test func segmentsCoverRouteAndSumAscent() {
        let r = TS.route([(0, 0), (2050, 0)]) { 400 + $0 * 0.1 }
        let p = ElevationProfile(route: r)
        let segs = RouteSegment.split(profile: p, length: 100)
        #expect(abs(segs.last!.endDistance - r.totalDistance) < 0.01)
        #expect(segs.allSatisfy { $0.length >= 30 })
        #expect(abs(segs.reduce(0) { $0 + $1.ascent } - 205) < 5)
        #expect(segs.allSatisfy { $0.gradeClass == .up })
    }

    @Test func etaIntegratesSegmentsAndRests() {
        let r = TS.route([(0, 0), (4000, 0)])
        let segs = RouteSegment.split(profile: ElevationProfile(route: r))
        var profile = PaceProfile.generic
        profile.restMinutesPerHour = 0
        let now = TS.t0
        let p = ETAPredictor.predict(.init(segments: segs, profile: profile, progress: 0, now: now))
        #expect(abs(p.remainingSeconds - 3600) < 5)
        // 半分進んだ地点から
        let half = ETAPredictor.predict(.init(segments: segs, profile: profile, progress: 2000, now: now))
        #expect(abs(half.remainingSeconds - 1800) < 5)
        // 予定休憩15分
        let rested = ETAPredictor.predict(.init(segments: segs, profile: profile, progress: 0, now: now,
                                                plannedRests: [PlannedRest(routeDistance: 1000, minutes: 15)]))
        #expect(abs(rested.remainingSeconds - 4500) < 5)
        #expect(abs(rested.estimate(atDistance: 500)!.center.timeIntervalSince(now) - 450) < 5)
        // 幅：早い < 中心 < 遅い
        let f = p.finish!
        #expect(f.earliest < f.center && f.center < f.latest)
        // 計画開始前は開始予定時刻から積算
        let planned = ETAPredictor.predict(.init(segments: segs, profile: profile, progress: 0, now: now, plannedStart: now.addingTimeInterval(3600)))
        #expect(abs(planned.finish!.center.timeIntervalSince(now) - 7200) < 5)
    }

    @Test func genericProfileWhenNoData() {
        let p = PaceProfile.build(observations: [])
        #expect(p.confidence == .generic)
        #expect(p.factor(for: .up) == 1)
    }

    static func obs(_ c: GradeClass, factor: Double, minutes: Double, date: Date, hike: UUID = UUID(), elapsed: Double = 1) -> [PaceObservation] {
        // 1観測=5分
        (0..<Int(minutes / 5)).map { _ in PaceObservation(hikeID: hike, date: date, gradeClass: c, factor: factor, genericSeconds: 300, elapsedHours: elapsed) }
    }

    @Test func personalModelGraduallyApproachesObserved() {
        let few = PaceProfile.build(observations: Self.obs(.up, factor: 1.4, minutes: 20, date: TS.t0))
        let many = PaceProfile.build(observations: Self.obs(.up, factor: 1.4, minutes: 900, date: TS.t0))
        #expect(few.factor(for: .up) > 1 && few.factor(for: .up) < 1.15)
        #expect(many.factor(for: .up) > 1.3 && many.factor(for: .up) <= 1.4)
        #expect(few.confidence == .generic || few.confidence == .low)
        #expect(many.confidence == .high)
        // 観測のない区分は全体係数に寄る
        #expect(many.factor(for: .down) > 1.2)
    }

    @Test func medianResistsOutliers() {
        var o = Self.obs(.flat, factor: 1.1, minutes: 300, date: TS.t0)
        o += Self.obs(.flat, factor: 3.9, minutes: 40, date: TS.t0) // 道迷い等の外れ値
        let p = PaceProfile.build(observations: o)
        #expect(abs(p.classes[.flat]!.median - 1.1) < 1e-9)
    }

    @Test func futureObservationsAreNotUsed() {
        let past = Self.obs(.up, factor: 1.0, minutes: 300, date: TS.t0)
        let future = Self.obs(.up, factor: 2.0, minutes: 3000, date: TS.t0.addingTimeInterval(86_400 * 10))
        let p = PaceProfile.build(observations: past + future, before: TS.t0.addingTimeInterval(86_400))
        #expect(abs(p.factor(for: .up) - 1.0) < 1e-6)
        #expect(p.builtFrom != nil)
    }

    @Test func fatigueOnlyWithEnoughEvidence() {
        let h1 = UUID(), h2 = UUID()
        var o: [PaceObservation] = []
        for h in [h1, h2] {
            o += Self.obs(.up, factor: 1.0, minutes: 200, date: TS.t0, hike: h, elapsed: 1)
            o += Self.obs(.up, factor: 1.3, minutes: 150, date: TS.t0, hike: h, elapsed: 5)
        }
        let p = PaceProfile.build(observations: o)
        #expect((p.fatigueMultiplier(elapsedHours: 5)) > 1.05)
        let single = PaceProfile.build(observations: Array(o.prefix(70)))
        #expect(single.fatigueMultipliers.isEmpty)
    }

    @Test func sessionPaceNeedsEnoughObservation() {
        let p = PaceProfile.generic
        let short = SessionPace.compute(observations: Self.obs(.up, factor: 1.5, minutes: 10, date: TS.t0), profile: p, now: TS.t0)
        #expect(short.weight == 0)
        let long = SessionPace.compute(observations: Self.obs(.up, factor: 1.5, minutes: 90, date: TS.t0), profile: p, now: TS.t0)
        #expect(long.weight > 0.3 && long.weight <= 0.7)
        #expect(long.multiplier > 1.1 && long.multiplier < 1.5)
    }

    @Test func errorHistoryWidensBand() {
        let hike = UUID()
        let errs = (0..<6).map { i in
            PredictionErrorRecord(hikeID: hike, madeAt: TS.t0, progress: 0, predictedArrival: TS.t0.addingTimeInterval(3600),
                                  actualArrival: TS.t0.addingTimeInterval(3600 + Double(i) * 600))
        }
        let p = PaceProfile.build(observations: [], errors: errs)
        #expect(p.errorSpreadP80! > 0.5)
    }
}
