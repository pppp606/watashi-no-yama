import Foundation

/// 日の出・日の入り（NOAA の簡略式。誤差はおおむね1〜2分）。端末内で計算し、通信もデータも不要。
/// 平地（標高0m・地平線が開けている）を前提とした値で、谷や樹林・山の陰では早く暗くなる。
public enum Daylight {
    public struct Times: Sendable, Hashable {
        public var sunrise: Date?
        public var sunset: Date?
        /// 市民薄明の終わり（日の入り後、明かりなしで行動できる目安の限界）
        public var civilDusk: Date?
    }

    /// `day` を含む暦日（`timeZone` で数える）の日の出・日の入り
    public static func times(on day: Date, at c: Coordinate, timeZone: TimeZone = TimeZone(identifier: "Asia/Tokyo")!) -> Times {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let start = cal.startOfDay(for: day)
        return Times(sunrise: event(start: start, c: c, zenith: 90.833, rising: true),
                     sunset: event(start: start, c: c, zenith: 90.833, rising: false),
                     civilDusk: event(start: start, c: c, zenith: 96, rising: false))
    }

    /// 現地の正午付近のユリウス日を基準に、太陽の赤緯・均時差から時角を求める
    static func event(start: Date, c: Coordinate, zenith: Double, rising: Bool) -> Date? {
        // その日の UTC 0時からの計算（東経135度付近でも同じ暦日の事象を返すよう、現地正午を起点に反復する）
        var t = start.addingTimeInterval(12 * 3600)
        for _ in 0..<3 {
            let jd = t.timeIntervalSince1970 / 86400 + 2440587.5
            let n = (jd - 2451545.0) / 36525.0
            let l0 = (280.46646 + n * (36000.76983 + n * 0.0003032)).truncatingRemainder(dividingBy: 360)
            let m = 357.52911 + n * (35999.05029 - 0.0001537 * n)
            let e = 0.016708634 - n * (0.000042037 + 0.0000001267 * n)
            let mr = m * .pi / 180
            let center = sin(mr) * (1.914602 - n * (0.004817 + 0.000014 * n)) + sin(2 * mr) * (0.019993 - 0.000101 * n) + sin(3 * mr) * 0.000289
            let trueLong = l0 + center
            let omega = 125.04 - 1934.136 * n
            let lambda = trueLong - 0.00569 - 0.00478 * sin(omega * .pi / 180)
            let eps0 = 23 + (26 + (21.448 - n * (46.815 + n * (0.00059 - n * 0.001813))) / 60) / 60
            let eps = (eps0 + 0.00256 * cos(omega * .pi / 180)) * .pi / 180
            let decl = asin(sin(eps) * sin(lambda * .pi / 180))
            let y = pow(tan(eps / 2), 2)
            let l0r = l0 * .pi / 180
            let eqTime = 4 * (y * sin(2 * l0r) - 2 * e * sin(mr) + 4 * e * y * sin(mr) * cos(2 * l0r)
                              - 0.5 * y * y * sin(4 * l0r) - 1.25 * e * e * sin(2 * mr)) * 180 / .pi  // 分
            let lat = c.latitude * .pi / 180
            let cosH = (cos(zenith * .pi / 180) - sin(lat) * sin(decl)) / (cos(lat) * cos(decl))
            guard (-1...1).contains(cosH) else { return nil }  // 白夜・極夜
            let h = acos(cosH) * 180 / .pi
            // UTC の 0時からの分
            let solarNoon = 720 - 4 * c.longitude - eqTime
            let minutes = solarNoon + (rising ? -4 * h : 4 * h)
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(identifier: "UTC")!
            let utcDay = utc.startOfDay(for: t)
            var r = utcDay.addingTimeInterval(minutes * 60)
            // 現地の暦日に収める
            if r < start { r += 86400 } else if r >= start.addingTimeInterval(86400) { r -= 86400 }
            if abs(r.timeIntervalSince(t)) < 60 { return r }
            t = r
        }
        return t
    }
}

/// 予想下山時刻と日没の比較。バスの有無に関係なく、全ての山行の「帰りの期限」として使う
public struct DaylightStatus: Sendable, Hashable {
    public enum Level: Sendable, Hashable {
        /// 遅めに見積もっても日没の30分以上前に下山
        case ample
        /// 遅めの見積もりでは日没まで30分未満、または日没を過ぎる
        case tight
        /// 予想（中央）が日没後
        case afterSunset
        /// 予想（中央）が市民薄明の終わり（暗くなる目安）より後
        case afterDusk
    }
    public var sunset: Date
    public var civilDusk: Date?
    public var finish: ETAEstimate
    /// 日没 − 予想下山（中央）。負なら日没後
    public var margin: TimeInterval { sunset.timeIntervalSince(finish.center) }
    /// 日没 − 遅めの予想下山
    public var worstMargin: TimeInterval { sunset.timeIntervalSince(finish.latest) }
    public var level: Level {
        if let d = civilDusk, finish.center > d { return .afterDusk }
        if margin < 0 { return .afterSunset }
        if worstMargin < 30 * 60 { return .tight }
        return .ample
    }

    /// 終点の位置・予想下山日で日没を求める（極地などで日没が無い場合は nil）
    public static func evaluate(finish: ETAEstimate, end: Coordinate, timeZone: TimeZone = TimeZone(identifier: "Asia/Tokyo")!) -> DaylightStatus? {
        let t = Daylight.times(on: finish.center, at: end, timeZone: timeZone)
        guard let sunset = t.sunset else { return nil }
        return DaylightStatus(sunset: sunset, civilDusk: t.civilDusk, finish: finish)
    }

    /// 通知・強調表示する文言（余裕があれば nil）。無理なペースアップは勧めない
    public var warning: String? {
        let s = HikeFormat.clock(sunset)
        switch level {
        case .ample: return nil
        case .tight: return "下山が日没（\(s)）に近づく可能性があります。ヘッドランプを手元に用意してください"
        case .afterSunset: return "予想下山が日没（\(s)）より後です。ヘッドランプの準備と、引き返し・エスケープルートの検討をしてください"
        case .afterDusk: return "予想下山が暗くなる時刻（\(HikeFormat.clock(civilDusk ?? sunset))）より後です。引き返し・エスケープルートを検討してください"
        }
    }
}
