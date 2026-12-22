import Foundation

/// 日本の国民の祝日（1980〜2099年の計算）。
/// 春分・秋分は国立天文台の暦要項で毎年2月に公表されるため、ここでは近似式による推定値。
/// 実際の時刻表の運行区分は事業者の発表を優先する。
public enum JapaneseHolidays {
    public static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return c
    }()

    public struct Day: Hashable, Sendable, Comparable {
        public var year: Int, month: Int, day: Int
        public init(year: Int, month: Int, day: Int) { self.year = year; self.month = month; self.day = day }
        public init(_ date: Date) {
            let c = JapaneseHolidays.calendar.dateComponents([.year, .month, .day], from: date)
            self.init(year: c.year!, month: c.month!, day: c.day!)
        }
        public var date: Date { JapaneseHolidays.calendar.date(from: DateComponents(year: year, month: month, day: day))! }
        /// 1=日曜 ... 7=土曜
        public var weekday: Int { JapaneseHolidays.calendar.component(.weekday, from: date) }
        public func adding(days n: Int) -> Day { Day(JapaneseHolidays.calendar.date(byAdding: .day, value: n, to: date)!) }
        public static func < (a: Day, b: Day) -> Bool { (a.year, a.month, a.day) < (b.year, b.month, b.day) }
    }

    public static func isHoliday(_ date: Date) -> Bool { name(of: Day(date)) != nil }

    public static func name(of d: Day) -> String? { holidays(year: d.year)[d] }

    private static func nthMonday(_ y: Int, _ m: Int, _ n: Int) -> Day {
        let first = Day(year: y, month: m, day: 1)
        let offset = (9 - first.weekday) % 7 // 1日から最初の月曜まで
        return Day(year: y, month: m, day: 1 + offset + (n - 1) * 7)
    }

    static func vernalEquinoxDay(_ y: Int) -> Int {
        Int(20.8431 + 0.242194 * Double(y - 1980) - Double((y - 1980) / 4))
    }

    static func autumnalEquinoxDay(_ y: Int) -> Int {
        Int(23.2488 + 0.242194 * Double(y - 1980) - Double((y - 1980) / 4))
    }

    public static func holidays(year y: Int) -> [Day: String] {
        var h: [Day: String] = [:]
        func add(_ m: Int, _ d: Int, _ n: String) { h[Day(year: y, month: m, day: d)] = n }
        add(1, 1, "元日")
        h[nthMonday(y, 1, 2)] = "成人の日"
        add(2, 11, "建国記念の日")
        if y >= 2020 { add(2, 23, "天皇誕生日") }
        add(3, vernalEquinoxDay(y), "春分の日")
        add(4, 29, "昭和の日")
        add(5, 3, "憲法記念日")
        add(5, 4, "みどりの日")
        add(5, 5, "こどもの日")
        switch y {
        case 2020: add(7, 23, "海の日"); add(7, 24, "スポーツの日"); add(8, 10, "山の日")
        case 2021: add(7, 22, "海の日"); add(7, 23, "スポーツの日"); add(8, 8, "山の日")
        default:
            h[nthMonday(y, 7, 3)] = "海の日"
            if y >= 2016 { add(8, 11, "山の日") }
            h[nthMonday(y, 10, 2)] = y >= 2020 ? "スポーツの日" : "体育の日"
        }
        h[nthMonday(y, 9, 3)] = "敬老の日"
        add(9, autumnalEquinoxDay(y), "秋分の日")
        add(11, 3, "文化の日")
        add(11, 23, "勤労感謝の日")

        // 振替休日：日曜の祝日の後の最初の平日（祝日でない日）
        for d in h.keys.sorted() where d.weekday == 1 {
            var n = d.adding(days: 1)
            while h[n] != nil { n = n.adding(days: 1) }
            h[n] = "振替休日"
        }
        // 国民の休日：祝日に挟まれた平日
        for d in h.keys.sorted() {
            let next = d.adding(days: 1), after = d.adding(days: 2)
            if h[next] == nil, h[after] != nil, next.weekday != 1, next.year == y {
                h[next] = "国民の休日"
            }
        }
        return h
    }
}
