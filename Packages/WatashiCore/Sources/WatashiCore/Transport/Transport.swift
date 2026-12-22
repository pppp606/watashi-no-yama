import Foundation

/// 時刻表の運行区分
public enum ServiceDayType: String, Codable, Sendable, CaseIterable {
    case weekday   // 平日
    case saturday  // 土曜（祝日を除く）
    case holiday   // 日曜・祝日

    public var label: String {
        switch self {
        case .weekday: "平日"
        case .saturday: "土曜"
        case .holiday: "日祝"
        }
    }

    public static func of(_ date: Date, extraHolidayDates: Set<String> = []) -> ServiceDayType {
        let day = JapaneseHolidays.Day(date)
        if extraHolidayDates.contains(Self.key(day)) || JapaneseHolidays.name(of: day) != nil || day.weekday == 1 { return .holiday }
        return day.weekday == 7 ? .saturday : .weekday
    }

    public static func key(_ d: JapaneseHolidays.Day) -> String { String(format: "%04d-%02d-%02d", d.year, d.month, d.day) }
}

public struct MonthDay: Codable, Hashable, Sendable, Comparable {
    public var month: Int
    public var day: Int
    public init(month: Int, day: Int) { self.month = month; self.day = day }
    public static func < (a: Self, b: Self) -> Bool { (a.month, a.day) < (b.month, b.day) }
}

public struct TransportDeparture: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// 0時からの分（24時以降は1440以上）
    public var minuteOfDay: Int
    public var serviceDays: Set<ServiceDayType>
    /// 季節運行の期間（年をまたぐ指定も可）。nil なら通年
    public var seasonStart: MonthDay?
    public var seasonEnd: MonthDay?
    public var reservationRequired: Bool
    public var destination: String?
    public var note: String?

    public init(id: UUID = UUID(), minuteOfDay: Int, serviceDays: Set<ServiceDayType>, seasonStart: MonthDay? = nil, seasonEnd: MonthDay? = nil,
                reservationRequired: Bool = false, destination: String? = nil, note: String? = nil) {
        self.id = id
        self.minuteOfDay = minuteOfDay
        self.serviceDays = serviceDays
        self.seasonStart = seasonStart
        self.seasonEnd = seasonEnd
        self.reservationRequired = reservationRequired
        self.destination = destination
        self.note = note
    }

    public var timeLabel: String { String(format: "%d:%02d", minuteOfDay / 60, minuteOfDay % 60) }

    public func isInSeason(_ date: Date) -> Bool {
        guard let s = seasonStart, let e = seasonEnd else { return true }
        let d = JapaneseHolidays.Day(date)
        let md = MonthDay(month: d.month, day: d.day)
        return s <= e ? (s <= md && md <= e) : (md >= s || md <= e)
    }

    public func departureDate(on date: Date) -> Date {
        let start = JapaneseHolidays.calendar.startOfDay(for: date)
        return start.addingTimeInterval(TimeInterval(minuteOfDay * 60))
    }
}

/// 乗車地点（バス停・駅など）と時刻表
public struct TransportStop: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var operatorName: String?
    public var lineName: String?
    public var coordinate: Coordinate?
    /// ルート上の乗車地点までの距離（ルートの終点と異なる場合）
    public var routeDistance: Double?
    /// 下山口から乗車地点までの追加の歩行時間（分）
    public var extraWalkMinutes: Double
    /// 乗車準備時間（分）
    public var boardingBufferMinutes: Double
    public var departures: [TransportDeparture]
    /// 時刻表の有効期間（確認できる場合）
    public var validFrom: Date?
    public var validUntil: Date?
    /// 年末年始など、休日ダイヤで運行する追加の日付（yyyy-MM-dd）
    public var extraHolidayScheduleDates: Set<String>
    /// 運休日（yyyy-MM-dd）
    public var suspendedDates: Set<String>
    public var provenance: Provenance

    public init(id: UUID = UUID(), name: String, operatorName: String? = nil, lineName: String? = nil, coordinate: Coordinate? = nil,
                routeDistance: Double? = nil, extraWalkMinutes: Double = 0, boardingBufferMinutes: Double = 5,
                departures: [TransportDeparture] = [], validFrom: Date? = nil, validUntil: Date? = nil,
                extraHolidayScheduleDates: Set<String> = [], suspendedDates: Set<String> = [], provenance: Provenance) {
        self.id = id
        self.name = name
        self.operatorName = operatorName
        self.lineName = lineName
        self.coordinate = coordinate
        self.routeDistance = routeDistance
        self.extraWalkMinutes = extraWalkMinutes
        self.boardingBufferMinutes = boardingBufferMinutes
        self.departures = departures
        self.validFrom = validFrom
        self.validUntil = validUntil
        self.extraHolidayScheduleDates = extraHolidayScheduleDates
        self.suspendedDates = suspendedDates
        self.provenance = provenance
    }

    public enum ServiceConfirmation: Hashable, Sendable {
        case confirmed
        /// 運行を確認できない（理由付き）
        case unconfirmed(String)
        case suspended
    }

    public func serviceConfirmation(on date: Date) -> ServiceConfirmation {
        let key = ServiceDayType.key(JapaneseHolidays.Day(date))
        if suspendedDates.contains(key) { return .suspended }
        if provenance.verification == .demo { return .unconfirmed("デモの時刻表です") }
        if departures.isEmpty { return .unconfirmed("時刻表が登録されていません") }
        if let f = validFrom, date < JapaneseHolidays.calendar.startOfDay(for: f) { return .unconfirmed("時刻表の有効期間外です") }
        if let u = validUntil, date > JapaneseHolidays.calendar.startOfDay(for: u).addingTimeInterval(86_400) { return .unconfirmed("時刻表の有効期間外です") }
        if validUntil == nil {
            // 有効期限が不明な場合、確認から1年以上経っていれば未確認とする
            if let v = provenance.fetchedAt, date.timeIntervalSince(v) > 365 * 86_400 { return .unconfirmed("時刻表の確認から1年以上経っています") }
            if provenance.fetchedAt == nil { return .unconfirmed("時刻表の確認日が不明です") }
        }
        return .confirmed
    }

    /// 指定日に運行する便
    public func departures(on date: Date) -> [TransportDeparture] {
        let type = ServiceDayType.of(date, extraHolidayDates: extraHolidayScheduleDates)
        return departures.filter { $0.serviceDays.contains(type) && $0.isInSeason(date) }.sorted { $0.minuteOfDay < $1.minuteOfDay }
    }
}

public enum ConnectionStatus: String, Sendable {
    /// 到着予測の遅い側でも余裕がある
    case comfortable
    /// 中心予測では間に合うが余裕が少ない
    case tight
    /// 中心予測では間に合わないが、早い側なら間に合う
    case atRisk
    /// 遅い側・早い側どちらでも間に合わない見込み
    case unlikely
    /// 既に発車
    case departed
    /// 運行・予測が確認できない
    case unknown

    public var label: String {
        switch self {
        case .comfortable: "余裕あり"
        case .tight: "余裕が少ない"
        case .atRisk: "遅れる可能性"
        case .unlikely: "間に合わない見込み"
        case .departed: "発車済み"
        case .unknown: "不明"
        }
    }
}

public struct ConnectionEvaluation: Hashable, Sendable {
    public var departure: TransportDeparture
    public var departureDate: Date
    /// 余裕時間（分）：発車 - 到着予測 - 乗車準備。遅い側の到着で計算した最小値と、早い側の最大値
    public var marginMinMinutes: Double?
    public var marginCenterMinutes: Double?
    public var marginMaxMinutes: Double?
    public var status: ConnectionStatus
}

public struct TransportPlanEvaluation: Hashable, Sendable {
    public var stop: TransportStop
    public var serviceDayType: ServiceDayType
    public var confirmation: TransportStop.ServiceConfirmation
    public var arrival: ETAEstimate?
    public var next: ConnectionEvaluation?
    public var last: ConnectionEvaluation?
    public var all: [ConnectionEvaluation]
    /// 最終便に間に合わない可能性を早めに知らせる
    public var lastServiceWarning: String?
}

public enum TransportEvaluator {
    public static let comfortableMarginMinutes = 10.0

    /// - Parameter arrivalAtRoutePoint: 乗車地点（または下山口）への到着予測
    public static func evaluate(stop: TransportStop, date: Date, now: Date, arrivalAtRoutePoint: ETAEstimate?) -> TransportPlanEvaluation {
        let type = ServiceDayType.of(date, extraHolidayDates: stop.extraHolidayScheduleDates)
        let confirmation = stop.serviceConfirmation(on: date)
        let extra = stop.extraWalkMinutes * 60
        let arrival = arrivalAtRoutePoint.map {
            ETAEstimate(center: $0.center.addingTimeInterval(extra), earliest: $0.earliest.addingTimeInterval(extra * 0.9),
                        latest: $0.latest.addingTimeInterval(extra * 1.3))
        }
        let deps = confirmation == .suspended ? [] : stop.departures(on: date)
        let buffer = stop.boardingBufferMinutes * 60
        let evals: [ConnectionEvaluation] = deps.map { d in
            let dd = d.departureDate(on: date)
            if dd < now { return ConnectionEvaluation(departure: d, departureDate: dd, marginMinMinutes: nil, marginCenterMinutes: nil, marginMaxMinutes: nil, status: .departed) }
            guard let a = arrival else {
                return ConnectionEvaluation(departure: d, departureDate: dd, marginMinMinutes: nil, marginCenterMinutes: nil, marginMaxMinutes: nil, status: .unknown)
            }
            let minM = (dd.timeIntervalSince(a.latest) - buffer) / 60
            let cM = (dd.timeIntervalSince(a.center) - buffer) / 60
            let maxM = (dd.timeIntervalSince(a.earliest) - buffer) / 60
            var status: ConnectionStatus
            if minM >= comfortableMarginMinutes { status = .comfortable }
            else if cM >= 0 { status = .tight }
            else if maxM >= 0 { status = .atRisk }
            else { status = .unlikely }
            if confirmation != .confirmed { status = .unknown }
            return ConnectionEvaluation(departure: d, departureDate: dd, marginMinMinutes: minM, marginCenterMinutes: cM, marginMaxMinutes: maxM, status: status)
        }
        let upcoming = evals.filter { $0.status != .departed }
        // 次の便：中心予測で間に合う最初の便。なければ最初の未発車便
        let next = upcoming.first { ($0.marginCenterMinutes ?? -1) >= 0 } ?? upcoming.first
        let last = evals.last
        var warning: String?
        if let l = last {
            switch l.status {
            case .unlikely: warning = "最終便に間に合わない見込みです。無理に急がず、下山後の移動手段・連絡先を確認してください。"
            case .atRisk: warning = "最終便に遅れる可能性があります。無理に急がず、引き返しや別の手段も検討してください。"
            case .tight: warning = "最終便まで余裕が少なくなっています。"
            case .departed: warning = "本日の最終便は発車済みです。"
            default: break
            }
        }
        return TransportPlanEvaluation(stop: stop, serviceDayType: type, confirmation: confirmation, arrival: arrival,
                                       next: next, last: last, all: evals, lastServiceWarning: warning)
    }
}
