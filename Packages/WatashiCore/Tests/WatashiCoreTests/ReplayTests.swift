import Foundation
import Testing
@testable import WatashiCore

/// GPSログの再生による回帰テスト（登山中のエンジン全体）
@Suite("GPSログ再生")
struct ReplayTests {
    static func plan() -> HikePlanData {
        // 3km 登り(+300m) → 3km 下り(-300m)。2km 地点に分岐
        let r = TS.route([(0, 0), (0, 3000), (3000, 3000)]) { d in d < 3000 ? 400 + d * 0.1 : 700 - (d - 3000) * 0.1 }
        let j = Junction(routeDistance: 2000, coordinate: r.coordinate(at: 2000)!, otherBranches: [.init(bearing: 90, name: "巻き道")],
                         provenance: Provenance(source: "OSM", verification: .unverified))
        let stop = TransportStop(name: "下山口バス停", departures: [
            TransportDeparture(minuteOfDay: 9 * 60, serviceDays: Set(ServiceDayType.allCases)),
            TransportDeparture(minuteOfDay: 16 * 60, serviceDays: Set(ServiceDayType.allCases)),
        ], provenance: Provenance(source: "手入力", fetchedAt: TS.t0, verification: .userProvided))
        return HikePlanData(title: "再生テスト", plannedStart: TS.t0, route: r, junctions: [j], transportStops: [stop])
    }

    @Test func fullReplayProducesStableStatus() {
        let plan = Self.plan()
        let engine = HikeEngine(plan: plan, paceProfile: .generic)
        // 汎用モデルより2割遅い一定ペースで歩く
        let up = TS.walk(route: plan.route, speed: 0.55, interval: 20, seed: 3, to: 3000)
        let down = TS.walk(route: plan.route, speed: 0.8, interval: 20, start: up.last!.timestamp.addingTimeInterval(20), seed: 4, from: 3000)
        var alerts: [HikeAlert] = []
        var climbCounts: [Int] = []
        for (i, f) in (up + down).enumerated() {
            alerts += engine.ingest(f)
            if i % 10 == 0 { climbCounts.append(engine.snapshot(now: f.timestamp).remainingClimbs?.count ?? -1) }
        }
        // 小さなノイズで登り返し数が増えない（単調減少）
        #expect(zip(climbCounts, climbCounts.dropFirst()).allSatisfy { $0 >= $1 })
        #expect(climbCounts.first == 1 && climbCounts.last == 0)
        // 逸脱の誤報なし、分岐接近は1回だけ
        #expect(!alerts.contains { if case .offRoute = $0 { true } else { false } })
        #expect(alerts.filter { if case .approachingJunction = $0 { true } else { false } }.count == 1)
        let last = engine.snapshot(now: down.last!.timestamp)
        #expect(last.remainingDistance! < 30)
        #expect(last.gps.isReliable)
        // 当日のペースが十分観測され、反映されている
        #expect(engine.sessionPace.weight > 0)
    }

    @Test func learnsFromCompletedHikeAndImprovesNextPrediction() {
        let plan = Self.plan()
        let hike1 = UUID()
        let engine = HikeEngine(plan: plan, paceProfile: .generic, hikeID: hike1)
        // 汎用モデルより遅いペース（登り 0.45m/s）
        let fixes = TS.walk(route: plan.route, speed: 0.45, interval: 15, seed: 9)
        for f in fixes { engine.ingest(f) }
        let (result, errors) = engine.finish(at: fixes.last!.timestamp)
        #expect(result.observations.count > 30)
        #expect(!errors.isEmpty)
        let actualDuration = fixes.last!.timestamp.timeIntervalSince(fixes.first!.timestamp)

        // 次回の登山前に学習（1回目より後の日付で構築）
        let nextDate = fixes.last!.timestamp.addingTimeInterval(86_400 * 7)
        let learned = PaceProfile.build(observations: result.observations, rests: result.rest.map { [$0] } ?? [], errors: errors, before: nextDate)
        #expect(learned.confidence > .generic)
        let segs = PlanAnalysis(plan: plan).segments
        let genericPred = ETAPredictor.predict(.init(segments: segs, profile: .generic, progress: 0, now: nextDate))
        let personalPred = ETAPredictor.predict(.init(segments: segs, profile: learned, progress: 0, now: nextDate))
        let genericErr = abs(genericPred.remainingSeconds - actualDuration)
        let personalErr = abs(personalPred.remainingSeconds - actualDuration)
        #expect(personalErr < genericErr)
        // 1回目以前の日付で構築すると、その実績は使われない
        let before = PaceProfile.build(observations: result.observations, before: fixes.first!.timestamp)
        #expect(before.confidence == .generic)
    }

    @Test func detourAndStopAreExcludedFromLearning() {
        let plan = Self.plan()
        let engine = HikeEngine(plan: plan, paceProfile: .generic)
        var fixes = TS.walk(route: plan.route, speed: 0.6, interval: 15, seed: 5, to: 1000)
        var t = fixes.last!.timestamp
        // 20分休憩（同じ場所）
        for _ in 0..<80 { t += 15; fixes.append(LocationFix(coordinate: plan.route.coordinate(at: 1000)!, horizontalAccuracy: 6, timestamp: t)) }
        // 道迷い：ルートから東へ200m外れて戻る
        let base = TS.proj.project(plan.route.coordinate(at: 1000)!)
        for k in 1...20 { t += 15; fixes.append(LocationFix(coordinate: TS.proj.unproject(base + SIMD2(Double(k) * 10, 0)), horizontalAccuracy: 6, timestamp: t)) }
        for k in (0...19).reversed() { t += 15; fixes.append(LocationFix(coordinate: TS.proj.unproject(base + SIMD2(Double(k) * 10, 0)), horizontalAccuracy: 6, timestamp: t)) }
        var alerts: [HikeAlert] = []
        for f in fixes { alerts += engine.ingest(f) }
        #expect(alerts.contains { if case .offRoute = $0 { true } else { false } })
        #expect(alerts.contains(.backOnRoute))
        fixes += TS.walk(route: plan.route, speed: 0.6, interval: 15, start: t + 15, seed: 6, from: 1000, to: 2500)
        let result = TrackAnalyzer.analyze(route: plan.route, segments: PlanAnalysis(plan: plan).segments, fixes: fixes, hikeID: UUID())
        #expect(result.stops.contains { $0.duration >= 1100 })
        #expect(result.excludedOffRouteSeconds > 200)
        // 休憩と道迷いを含む区間は異常な係数にならない
        let factors = result.observations.map(\.factor)
        #expect(factors.max()! < 2.0)
    }

    @Test func gpsLossIsReportedNotHidden() {
        let plan = Self.plan()
        let engine = HikeEngine(plan: plan, paceProfile: .generic)
        let fixes = TS.walk(route: plan.route, speed: 0.6, interval: 15, seed: 2, to: 500)
        for f in fixes { engine.ingest(f) }
        let later = fixes.last!.timestamp.addingTimeInterval(600)
        #expect(engine.tick(now: later) == [.signalLost(fixes.last!.timestamp)])
        let snap = engine.snapshot(now: later)
        if case .stale = snap.gps {} else { Issue.record("最終測位の表示が必要") }
        #expect(!snap.gps.isReliable)
    }

    @Test func restoreAfterRelaunchContinues() {
        let plan = Self.plan()
        let fixes = TS.walk(route: plan.route, speed: 0.6, interval: 15, seed: 8, to: 1500)
        let a = HikeEngine(plan: plan, paceProfile: .generic)
        for f in fixes { a.ingest(f) }
        let b = HikeEngine(plan: plan, paceProfile: .generic)
        b.restore(fixes: fixes, startedAt: fixes[0].timestamp)
        #expect(abs(a.snapshot(now: fixes.last!.timestamp).progress! - b.snapshot(now: fixes.last!.timestamp).progress!) < 1)
    }

    @Test func notStartedPlanUsesPlannedStart() {
        let plan = Self.plan()
        let engine = HikeEngine(plan: plan, paceProfile: .generic)
        let snap = engine.snapshot(now: TS.t0.addingTimeInterval(-3600))
        #expect(snap.progress == 0)
        #expect(snap.prediction!.finish!.center > TS.t0)
        #expect(snap.gps == .noFix)
    }
}
