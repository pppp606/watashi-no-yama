import Foundation
import Testing
@testable import WatashiCore

@Suite("日の出・日の入り")
struct DaylightTests {
    let jst = TimeZone(identifier: "Asia/Tokyo")!
    func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0) -> Date {
        var c = Calendar(identifier: .gregorian); c.timeZone = jst
        return c.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }
    let tokyo = Coordinate(latitude: 35.6895, longitude: 139.6917)

    // 国立天文台の暦計算室（東京）：2024-12-21 日の出 6:47 日の入 16:32、2024-06-21 日の出 4:25 日の入 19:00
    @Test("東京の冬至・夏至（国立天文台の値と2分以内）")
    func tokyoSolstices() {
        let w = Daylight.times(on: date(2024, 12, 21), at: tokyo, timeZone: jst)
        #expect(abs(w.sunset!.timeIntervalSince(date(2024, 12, 21, 16, 32))) <= 120)
        #expect(abs(w.sunrise!.timeIntervalSince(date(2024, 12, 21, 6, 47))) <= 120)
        let s = Daylight.times(on: date(2024, 6, 21), at: tokyo, timeZone: jst)
        #expect(abs(s.sunset!.timeIntervalSince(date(2024, 6, 21, 19, 0))) <= 120)
        #expect(abs(s.sunrise!.timeIntervalSince(date(2024, 6, 21, 4, 25))) <= 120)
    }

    @Test("市民薄明の終わりは日の入りの20〜40分後、同じ暦日を返す")
    func dusk() {
        let t = Daylight.times(on: date(2024, 12, 21, 23, 50), at: tokyo, timeZone: jst)
        let gap = t.civilDusk!.timeIntervalSince(t.sunset!)
        #expect((20 * 60...40 * 60).contains(gap))
        var c = Calendar(identifier: .gregorian); c.timeZone = jst
        #expect(c.component(.day, from: t.sunset!) == 21)
        #expect(c.component(.day, from: Daylight.times(on: date(2024, 12, 21, 0, 5), at: tokyo, timeZone: jst).sunset!) == 21)
    }

    @Test("西の山（平標山）は東京より日の入りが遅い")
    func westIsLater() {
        let t = Daylight.times(on: date(2024, 12, 21), at: tokyo, timeZone: jst).sunset!
        let h = Daylight.times(on: date(2024, 12, 21), at: Coordinate(latitude: 36.818, longitude: 138.822), timeZone: jst).sunset!
        #expect(h > t)
    }

    @Test("下山予想と日没の比較：余裕・ぎりぎり・日没後・暗くなった後")
    func levels() {
        let sunset = Daylight.times(on: date(2024, 12, 21), at: tokyo, timeZone: jst).sunset!
        func status(_ minutesBefore: Double, spread: Double = 20) -> DaylightStatus {
            let c = sunset.addingTimeInterval(-minutesBefore * 60)
            return DaylightStatus.evaluate(finish: ETAEstimate(center: c, earliest: c.addingTimeInterval(-spread * 60), latest: c.addingTimeInterval(spread * 60)),
                                           end: tokyo, timeZone: jst)!
        }
        #expect(status(90).level == .ample)
        #expect(status(90).warning == nil)
        #expect(status(40).level == .tight)       // 遅めの見積もりで日没まで20分
        #expect(status(-10).level == .afterSunset)
        #expect(status(-60).level == .afterDusk)
        #expect(status(-60).warning?.contains("引き返し") == true)
        #expect(status(-10).warning?.contains("急") != true)   // ペースアップは勧めない
    }
}
