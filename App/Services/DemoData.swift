import Foundation
import WatashiCore

/// 明示的なデモ計画。実在のコースではなく、計算式で作った架空の地形・時刻表
enum DemoData {
    static func plan(now: Date = Date()) -> HikePlanData {
        let origin = Coordinate(latitude: 35.64, longitude: 139.20)
        let proj = LocalProjection(origin: origin)
        // 約7kmの縦走：登り → 小ピーク2つ → 主峰 → 長い下り
        var coords: [Coordinate] = []
        var eles: [Double?] = []
        let total = 7000.0
        var d = 0.0
        while d <= total {
            let x = d * 0.8, y = 900 * sin(d / 2200)
            coords.append(proj.unproject(SIMD2(x, y)))
            let base: Double
            switch d {
            case ..<1800: base = 380 + d * 0.22
            case ..<2400: base = 776 - (d - 1800) * 0.12
            case ..<3200: base = 704 + (d - 2400) * 0.07
            case ..<3900: base = 760 - (d - 3200) * 0.09
            case ..<4700: base = 697 + (d - 3900) * 0.12
            default: base = 793 - (d - 4700) * 0.26
            }
            eles.append(base + 3 * sin(d / 37)) // 小さな凹凸（登り返しに数えない）
            d += 20
        }
        let demo = Provenance.demo
        var route = Route(coordinates: coords, elevations: eles, elevationSource: .gpx, provenance: demo)
        route.recomputeDistances()
        let len = route.totalDistance
        func at(_ r: Double) -> Coordinate { route.coordinate(at: len * r)! }
        let wps = [
            Waypoint(name: "デモ登山口", kind: .trailhead, coordinate: at(0), routeDistance: 0, provenance: demo),
            Waypoint(name: "デモ峠", kind: .pass, coordinate: at(0.26), routeDistance: len * 0.26, provenance: demo),
            Waypoint(name: "デモ主峰", kind: .summit, coordinate: at(0.67), routeDistance: len * 0.67, provenance: demo),
            Waypoint(name: "デモ下山口", kind: .busStop, coordinate: at(1), routeDistance: len, provenance: demo),
        ]
        func bearing(_ r: Double, _ offset: Double) -> Double { Geo.normalizeDegrees((route.bearing(at: len * r) ?? 0) + offset) }
        let junctions = [
            Junction(routeDistance: len * 0.34, coordinate: at(0.34), name: "デモ分岐A",
                     otherBranches: [.init(bearing: bearing(0.34, -80), name: "巻き道", destination: "巻き道")], provenance: demo),
            Junction(routeDistance: len * 0.6, coordinate: at(0.6), name: "デモ分岐B",
                     otherBranches: [.init(bearing: bearing(0.6, 15))], provenance: demo),
        ]
        let pois = [
            PointOfInterest(id: "demo-shelter", name: "デモ東屋", kind: .shelter, coordinate: at(0.45), provenance: demo),
            PointOfInterest(id: "demo-peak", name: "デモ主峰", kind: .peak, coordinate: at(0.67), provenance: demo),
            PointOfInterest(id: "demo-table", name: nil, kind: .picnicTable, coordinate: at(0.82), tags: ["fireplace": "yes"], provenance: demo),
        ]
        let cal = JapaneseHolidays.calendar
        // 開始予定は次の8:30（過ぎていれば翌日）
        var start = cal.date(bySettingHour: 8, minute: 30, second: 0, of: now) ?? now
        if start < now { start = cal.date(byAdding: .day, value: 1, to: start) ?? start }
        let stop = TransportStop(name: "デモ下山口バス停", operatorName: "デモ交通（架空）", boardingBufferMinutes: 5, departures: [
            TransportDeparture(minuteOfDay: 13 * 60 + 40, serviceDays: Set(ServiceDayType.allCases)),
            TransportDeparture(minuteOfDay: 14 * 60 + 30, serviceDays: Set(ServiceDayType.allCases)),
            TransportDeparture(minuteOfDay: 15 * 60 + 30, serviceDays: [.saturday, .holiday]),
            TransportDeparture(minuteOfDay: 16 * 60 + 45, serviceDays: Set(ServiceDayType.allCases)),
        ], provenance: demo)
        return HikePlanData(title: "デモコース（架空）", plannedStart: start, sourceText: nil, route: route, waypoints: wps,
                            junctions: junctions, pois: pois, transportStops: [stop],
                            plannedRests: [PlannedRest(routeDistance: len * 0.67, minutes: 20, name: "デモ主峰")], isDemo: true)
    }
}
