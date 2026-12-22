import Foundation
import Testing
@testable import WatashiCore

@Suite("分岐案内")
struct JunctionTests {
    let osm = Provenance(source: "OSM", verification: .unverified)

    /// 北へ進み、500m地点で東（右）へ曲がる。分岐点から北へ直進する別の道がある
    func tRoute() -> Route { TS.route([(0, 0), (0, 500), (500, 500)]) }

    @Test func rightTurnWithStraightAlternative() {
        let r = tRoute()
        let j = Junction(routeDistance: 500, coordinate: TS.c(0, 500), otherBranches: [.init(bearing: 0, name: "山頂経由")], provenance: osm)
        let ins = JunctionGuidance.instruction(for: j, on: r)
        guard case .turn(let d, let others) = ins else { Issue.record("案内が出ない: \(ins)"); return }
        #expect(d == .right)
        #expect(others.first?.direction == .straight)
        #expect(others.first?.name == "山頂経由")
    }

    @Test func closeBranchesRequireSignpost() {
        let r = tRoute()
        let j = Junction(routeDistance: 500, coordinate: TS.c(0, 500), otherBranches: [.init(bearing: 70)], provenance: osm)
        #expect(JunctionGuidance.instruction(for: j, on: r).headline == "分岐・現地の道標を確認")
    }

    @Test func estimatedOrUnknownBranchesRequireSignpost() {
        let r = tRoute()
        let est = Junction(routeDistance: 500, coordinate: TS.c(0, 500), otherBranches: [.init(bearing: 0)],
                           provenance: Provenance(source: "推定", verification: .estimated))
        #expect(JunctionGuidance.instruction(for: est, on: r).headline == "分岐・現地の道標を確認")
        let none = Junction(routeDistance: 500, coordinate: TS.c(0, 500), otherBranches: [], provenance: osm)
        #expect(JunctionGuidance.instruction(for: none, on: r).headline == "分岐・現地の道標を確認")
    }

    @Test func detectsJunctionsFromNetwork() {
        let r = tRoute()
        let ways = [
            JunctionDetector.Way(coordinates: [TS.c(0, 500), TS.c(0, 800)], name: "山頂への道"),      // 北へ直進
            JunctionDetector.Way(coordinates: [TS.c(0, 250), TS.c(-200, 250)], name: "林道"),          // 250m地点で西へ
            JunctionDetector.Way(coordinates: [TS.c(0, 0), TS.c(0, 500), TS.c(500, 500)], name: "本道"), // ルートそのもの
        ]
        let js = JunctionDetector.detect(route: r, ways: ways, provenance: osm)
        #expect(js.count == 2)
        #expect(abs(js[0].routeDistance - 250) < 15)
        #expect(abs(js[1].routeDistance - 500) < 15)
        if case .turn(let d, _) = JunctionGuidance.instruction(for: js[0], on: r) { #expect(d == .straight) } else { Issue.record("直進の案内") }
        let next = UpcomingJunction.next(after: 300, junctions: js, route: r)
        #expect(abs(next!.distanceAhead - 200) < 15)
    }
}

@Suite("休憩候補")
struct RestTests {
    @Test func candidatesAlongRoute() {
        let r = TS.route([(0, 0), (3000, 0)])
        let p = Provenance(source: "OSM", verification: .unverified)
        let pois = [
            PointOfInterest(id: "a", name: "東屋", kind: .shelter, coordinate: TS.c(1000, 20), provenance: p),
            PointOfInterest(id: "b", name: nil, kind: .picnicTable, coordinate: TS.c(2000, 10), tags: ["fireplace": "yes"], provenance: p),
            PointOfInterest(id: "c", name: "遠い小屋", kind: .shelter, coordinate: TS.c(1500, 500), provenance: p),
            PointOfInterest(id: "d", name: "水場", kind: .drinkingWater, coordinate: TS.c(500, 0), provenance: p),
        ]
        let c = RestCandidateFinder.candidates(route: r, pois: pois)
        #expect(c.map(\.poi.id) == ["a", "b"])
    }

    @Test func flatAreasAreMarkedEstimated() {
        let r = TS.route([(0, 0), (3000, 0)]) { d in d < 1000 ? 400 + d * 0.2 : (d < 1400 ? 600 : 600 - (d - 1400) * 0.2) }
        let flats = RestCandidateFinder.estimatedFlatAreas(profile: ElevationProfile(route: r), route: r)
        #expect(!flats.isEmpty)
        #expect(flats.allSatisfy { $0.provenance.verification == .estimated && $0.kind == .flatArea })
        let c = RestCandidateFinder.candidates(route: r, pois: flats)
        #expect(c.allSatisfy { !$0.isConfirmed })
    }
}

@Suite("交通時刻")
struct TransportTests {
    static let jst = JapaneseHolidays.calendar
    static func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Date {
        jst.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: mi))!
    }

    @Test func holidays() {
        #expect(JapaneseHolidays.isHoliday(Self.date(2026, 1, 1)))
        #expect(JapaneseHolidays.isHoliday(Self.date(2026, 1, 12)))      // 成人の日
        #expect(JapaneseHolidays.isHoliday(Self.date(2025, 5, 6)))       // 振替休日
        #expect(JapaneseHolidays.isHoliday(Self.date(2026, 9, 22)))      // 国民の休日
        #expect(JapaneseHolidays.isHoliday(Self.date(2026, 3, 20)))      // 春分の日
        #expect(!JapaneseHolidays.isHoliday(Self.date(2026, 5, 7)))
        #expect(ServiceDayType.of(Self.date(2026, 5, 9)) == .saturday)
        #expect(ServiceDayType.of(Self.date(2026, 5, 10)) == .holiday)
        #expect(ServiceDayType.of(Self.date(2026, 5, 11)) == .weekday)
        #expect(ServiceDayType.of(Self.date(2026, 12, 30), extraHolidayDates: ["2026-12-30"]) == .holiday)
    }

    static func stop(verified: Bool = true) -> TransportStop {
        TransportStop(name: "下山口", boardingBufferMinutes: 5, departures: [
            TransportDeparture(minuteOfDay: 14 * 60 + 30, serviceDays: [.weekday, .saturday, .holiday]),
            TransportDeparture(minuteOfDay: 15 * 60 + 30, serviceDays: [.holiday]),
            TransportDeparture(minuteOfDay: 16 * 60 + 45, serviceDays: [.weekday, .saturday, .holiday]),
            TransportDeparture(minuteOfDay: 17 * 60 + 30, serviceDays: [.weekday], seasonStart: MonthDay(month: 4, day: 1), seasonEnd: MonthDay(month: 11, day: 30)),
        ], provenance: Provenance(source: "手入力", fetchedAt: date(2026, 4, 1), verification: verified ? .userProvided : .demo))
    }

    @Test func marginIsDepartureMinusArrivalMinusBuffer() {
        let day = Self.date(2026, 5, 10) // 日曜
        let arrival = ETAEstimate(center: Self.date(2026, 5, 10, 13, 54), earliest: Self.date(2026, 5, 10, 13, 44), latest: Self.date(2026, 5, 10, 14, 10))
        let e = TransportEvaluator.evaluate(stop: Self.stop(), date: day, now: Self.date(2026, 5, 10, 11, 30), arrivalAtRoutePoint: arrival)
        #expect(e.serviceDayType == .holiday)
        #expect(e.all.count == 3) // 平日のみの便は除外
        let first = e.next!
        #expect(first.departure.minuteOfDay == 14 * 60 + 30)
        #expect(abs(first.marginCenterMinutes! - 31) < 0.01) // 14:30 - 13:54 - 5
        #expect(abs(first.marginMinMinutes! - 15) < 0.01)
        #expect(abs(first.marginMaxMinutes! - 41) < 0.01)
        #expect(first.status == .comfortable)
        #expect(e.last!.departure.timeLabel == "16:45")
        #expect(e.lastServiceWarning == nil)
    }

    @Test func statusesAndLastServiceWarning() {
        let day = Self.date(2026, 5, 11) // 平日（季節便あり）
        let arrival = ETAEstimate(center: Self.date(2026, 5, 11, 17, 30), earliest: Self.date(2026, 5, 11, 17, 15), latest: Self.date(2026, 5, 11, 17, 50))
        let e = TransportEvaluator.evaluate(stop: Self.stop(), date: day, now: Self.date(2026, 5, 11, 12, 0), arrivalAtRoutePoint: arrival)
        #expect(e.last!.departure.timeLabel == "17:30")
        #expect(e.last!.status == .atRisk)
        #expect(e.lastServiceWarning!.contains("無理に急がず"))
        #expect(e.all.first!.status == .unlikely)
        // 季節外（12月）は季節便なし
        let dec = TransportEvaluator.evaluate(stop: Self.stop(), date: Self.date(2026, 12, 7), now: Self.date(2026, 12, 7, 8), arrivalAtRoutePoint: nil)
        #expect(dec.last!.departure.timeLabel == "16:45")
    }

    @Test func unknownWhenUnconfirmedOrNoPrediction() {
        let day = Self.date(2026, 5, 10)
        let arrival = ETAEstimate(center: Self.date(2026, 5, 10, 12), earliest: Self.date(2026, 5, 10, 12), latest: Self.date(2026, 5, 10, 12))
        let demo = TransportEvaluator.evaluate(stop: Self.stop(verified: false), date: day, now: Self.date(2026, 5, 10, 8), arrivalAtRoutePoint: arrival)
        #expect(demo.all.allSatisfy { $0.status == .unknown })
        let noETA = TransportEvaluator.evaluate(stop: Self.stop(), date: day, now: Self.date(2026, 5, 10, 8), arrivalAtRoutePoint: nil)
        #expect(noETA.all.allSatisfy { $0.status == .unknown })
        var suspended = Self.stop()
        suspended.suspendedDates = ["2026-05-10"]
        let s = TransportEvaluator.evaluate(stop: suspended, date: day, now: Self.date(2026, 5, 10, 8), arrivalAtRoutePoint: arrival)
        #expect(s.all.isEmpty && s.confirmation == .suspended)
        var expired = Self.stop()
        expired.validUntil = Self.date(2026, 3, 31)
        #expect(expired.serviceConfirmation(on: day) != .confirmed)
    }

    @Test func departedBusesAreSkipped() {
        let day = Self.date(2026, 5, 10)
        let arrival = ETAEstimate(center: Self.date(2026, 5, 10, 15), earliest: Self.date(2026, 5, 10, 14, 50), latest: Self.date(2026, 5, 10, 15, 10))
        let e = TransportEvaluator.evaluate(stop: Self.stop(), date: day, now: Self.date(2026, 5, 10, 14, 40), arrivalAtRoutePoint: arrival)
        #expect(e.all.first!.status == .departed)
        #expect(e.next!.departure.timeLabel == "15:30")
    }
}
