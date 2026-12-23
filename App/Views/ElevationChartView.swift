import Charts
import SwiftUI
import WatashiCore
import WatashiUI

enum ProfileAxis: Hashable { case clock, duration, distance
    var next: ProfileAxis {
        switch self {
        case .clock: .duration
        case .duration: .distance
        case .distance: .clock
        }
    }
    var label: String {
        switch self {
        case .clock: "時刻"
        case .duration: "時間"
        case .distance: "距離"
        }
    }
}

/// 標高断面図。横軸は予測歩行時間（時刻・経過時間）または距離。
/// 通過済み＝灰（実績）、これから＝黒（予測）、現在地＝縦の破線
struct ElevationChartView: View {
    struct Point: Identifiable {
        let id: Int
        let x: Double
        let elevation: Double
        let passed: Bool
    }
    struct Marker: Identifiable {
        let id: String
        let x: Double
        let elevation: Double
        let label: String
    }

    let plan: HikePlanData
    let analysis: PlanAnalysis
    let snapshot: HikeSnapshot?
    let axis: ProfileAxis
    var height: CGFloat = 170
    /// 登山中のみ現在地を示す
    var showsCurrent: Bool = true
    /// 通過済みで記録の無い区間（記録開始前など）の時間幅を見積もる歩行モデル
    var paceProfile: PaceProfile = .generic

    /// ピンチで横方向に拡大（1＝全体）。scrollX は表示範囲の左端
    @State private var zoom: CGFloat = 1
    @State private var zoomBase: CGFloat = 1
    @State private var scrollX: Double = 0
    /// 図をタッチしたとき（横軸の切り替え）
    var onTap: (() -> Void)? = nil
    static let maxZoom: CGFloat = 8

    /// 横軸の値。clock・duration: 出発からの分（図の形は同じで目盛りだけ違う）、distance: km
    private func xValue(distance d: Double) -> Double? {
        switch axis {
        case .distance: return d / 1000
        case .clock, .duration:
            guard let t = time(at: d) else { return nil }
            return t.timeIntervalSince(origin) / 60
        }
    }

    private var progress: Double { snapshot?.progress ?? 0 }

    /// 基準時刻：出発（実績の最初、なければ予定開始）
    private var origin: Date {
        let start = snapshot?.passedTimeline.first?.time ?? snapshot?.prediction?.estimate(atDistance: 0)?.center ?? Date()
        return start
    }

    /// 通過済みは実績時刻、これからは予測時刻。
    /// 通過済みでも記録の無い区間（ルートの途中から記録を始めた・位置が飛んだ）は、歩行モデルの所要時間で記録の最初からさかのぼる。
    /// そうしないと記録の無い区間が同じ時刻に潰れ、図が縦に切り立って見える
    private func time(at d: Double) -> Date? {
        guard d <= progress else { return snapshot?.prediction?.estimate(atDistance: d)?.center }
        let tl = (snapshot?.passedTimeline ?? []).filter { $0.distance <= progress + 1 }
        if let first = tl.first, d >= first.distance {
            if let j = tl.firstIndex(where: { $0.distance >= d }) {
                if j == 0 { return tl[0].time }
                let (d0, t0) = tl[j - 1], (d1, t1) = tl[j]
                let r = d1 > d0 ? (d - d0) / (d1 - d0) : 0
                return t0.addingTimeInterval(t1.timeIntervalSince(t0) * r)
            }
            // 記録の最後から現在地まで
            guard let last = tl.last, let now = snapshot?.prediction?.estimate(atDistance: progress)?.center else { return tl.last?.time }
            let span = modelSeconds(last.distance, progress)
            let r = span > 0 ? modelSeconds(last.distance, d) / span : 1
            return last.time.addingTimeInterval(now.timeIntervalSince(last.time) * r)
        }
        guard let anchor = tl.first.map({ ($0.distance, $0.time) })
                ?? snapshot?.prediction?.estimate(atDistance: progress).map({ (progress, $0.center) }) else { return nil }
        return anchor.1.addingTimeInterval(-modelSeconds(d, anchor.0))
    }

    /// 歩行モデルによる a→b の所要秒（休憩を含まない）
    private func modelSeconds(_ a: Double, _ b: Double) -> Double {
        guard b > a else { return 0 }
        let epoch = Date(timeIntervalSince1970: 0)
        let p = ETAPredictor.predict(.init(segments: analysis.segments, profile: paceProfile, progress: a, now: epoch))
        return p.estimate(atDistance: b).map { $0.center.timeIntervalSince(epoch) } ?? 0
    }

    private var points: [Point] {
        let p = analysis.profile
        let step = max(1, p.count / 160)
        var out: [Point] = []
        var i = 0
        while i < p.count {
            let d = p.distances[i]
            if let x = xValue(distance: d) { out.append(Point(id: i, x: x, elevation: p.smoothed[i], passed: d <= progress)) }
            i += step
        }
        if let last = p.distances.last, let x = xValue(distance: last) {
            out.append(Point(id: p.count, x: x, elevation: p.smoothed.last ?? 0, passed: false))
        }
        // 現在地で線を分ける
        if progress > 0, let x = xValue(distance: progress) {
            let e = p.elevation(at: progress)
            out.append(Point(id: -1, x: x, elevation: e, passed: true))
            out.append(Point(id: -2, x: x, elevation: e, passed: false))
        }
        return out.sorted { $0.x < $1.x }
    }

    private var markers: [Marker] {
        let named = plan.waypoints.filter { [.summit, .pass, .trailhead, .busStop, .station, .hut].contains($0.kind) }
        return named.compactMap { w in
            guard let d = w.routeDistance, let x = xValue(distance: d) else { return nil }
            return Marker(id: w.id.uuidString, x: x, elevation: analysis.profile.elevation(at: d), label: w.name)
        }
    }

    /// 途中の目印：ルート沿いの名前のある山頂・峠・小屋・展望地（OSM）と、登山道どうしが分かれる分岐。
    /// 計画の地点と重なるもの（300m以内）は除き、図が混まないよう全長の1/10以上（最低400m）離れたものだけ残す
    private var milestones: [Marker] {
        let kinds: Set<PointOfInterest.Kind> = [.peak, .saddle, .hut, .shelter, .viewpoint]
        let fixed = plan.waypoints.compactMap(\.routeDistance)
        var items: [(d: Double, label: String, id: String)] = analysis.restCandidates.compactMap { c in
            guard kinds.contains(c.poi.kind), let n = c.poi.name, !n.isEmpty else { return nil }
            return (c.routeDistance, n, "poi-\(c.id)-\(Int(c.routeDistance))")
        }
        // 登山道どうしが分かれる分岐（他の道がすべて登山道。林道・車道・自転車道との交差は除く。階段は登山道とみなす）
        items += plan.junctions.compactMap { j in
            let trailOnly = !j.otherBranches.isEmpty && j.otherBranches.allSatisfy { $0.name == nil || $0.name == "階段" }
            return trailOnly ? (j.routeDistance, j.name ?? "分岐", "j-\(j.id)") : nil
        }
        let spacing = max(400, plan.route.totalDistance / 10)
        var kept: [(d: Double, label: String, id: String)] = []
        // 名前のある地点を先に置き、分岐は空いているところにだけ置く
        let ordered = items.filter { !$0.id.hasPrefix("j-") }.sorted { $0.d < $1.d } + items.filter { $0.id.hasPrefix("j-") }.sorted { $0.d < $1.d }
        for it in ordered where !fixed.contains(where: { abs($0 - it.d) < 300 }) {
            if kept.contains(where: { abs($0.d - it.d) < spacing }) { continue }
            if !it.id.hasPrefix("j-"), kept.contains(where: { $0.label == it.label }) || plan.waypoints.contains(where: { $0.name == it.label }) { continue }
            kept.append(it)
        }
        return kept.compactMap { it in
            xValue(distance: it.d).map { Marker(id: it.id, x: $0, elevation: analysis.profile.elevation(at: it.d), label: it.label) }
        }
    }

    private var transportRule: (x: Double, label: String)? {
        guard axis != .distance, let t = snapshot?.transport.first, let dep = (t.next ?? t.last)?.departureDate else { return nil }
        return (dep.timeIntervalSince(origin) / 60, "バス発車")
    }

    /// 日没の線。行程の範囲内にあるときだけ描く（日没まで横軸を広げない）
    private func sunsetRule(within hi: Double) -> Double? {
        guard axis != .distance, let d = snapshot?.daylight else { return nil }
        let x = d.sunset.timeIntervalSince(origin) / 60
        return x <= hi ? x : nil
    }

    var body: some View {
        let pts = points
        let minE = (pts.map(\.elevation).min() ?? 0)
        let maxE = (pts.map(\.elevation).max() ?? 100)
        let pad = max(30, (maxE - minE) * 0.15)
        let domain = xDomain(pts)
        let visible = (domain.upperBound - domain.lowerBound) / Double(zoom)
        let sunset = sunsetRule(within: domain.upperBound)
        Chart {
            ForEach(pts.filter { !$0.passed }) { p in
                AreaMark(x: .value("x", p.x), yStart: .value("下限", minE - pad), yEnd: .value("標高", p.elevation))
                    .foregroundStyle(Color(white: 0.925))
                    .interpolationMethod(.linear)
            }
            ForEach(pts) { p in
                LineMark(x: .value("x", p.x), y: .value("標高", p.elevation), series: .value("区間", p.passed ? "通過済み" : "これから"))
                    .foregroundStyle(p.passed ? WColor.quiet : WColor.ink)
                    .lineStyle(StrokeStyle(lineWidth: p.passed ? 2 : 2.6, lineCap: .round, lineJoin: .round))
            }
            if showsCurrent, snapshot != nil, let x = xValue(distance: progress) {
                RuleMark(x: .value("現在地", x))
                    .foregroundStyle(WColor.ink)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .annotation(position: .top, alignment: .leading) { Text("現在地").font(.system(size: 9)) }
                // 現在地の標高：横の点線（値は左の目盛りに太字で出す）
                RuleMark(y: .value("現在地の標高", analysis.profile.elevation(at: progress)))
                    .foregroundStyle(WColor.ink)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                PointMark(x: .value("現在地", x), y: .value("標高", analysis.profile.elevation(at: progress)))
                    .foregroundStyle(WColor.ink)
                    .symbolSize(40)
            }
            ForEach(markers) { m in
                PointMark(x: .value("x", m.x), y: .value("標高", m.elevation))
                    .symbol(.circle)
                    .symbolSize(18)
                    .foregroundStyle(WColor.ink)
                    .annotation(position: .top, spacing: 2) {
                        Text(m.label).font(.system(size: 9)).foregroundStyle(WColor.ink).lineLimit(1)
                    }
            }
            ForEach(milestones) { m in
                PointMark(x: .value("x", m.x), y: .value("標高", m.elevation))
                    .symbol(.circle)
                    .symbolSize(12)
                    .foregroundStyle(WColor.secondary)
                    .annotation(position: .top, spacing: 2) {
                        Text(m.label).font(.system(size: 8)).foregroundStyle(WColor.secondary).lineLimit(1)
                    }
            }
            ForEach(plan.junctions) { j in
                if let x = xValue(distance: j.routeDistance) {
                    RuleMark(x: .value("分岐", x), yStart: .value("", minE - pad), yEnd: .value("", minE - pad + (maxE - minE + pad) * 0.08))
                        .foregroundStyle(WColor.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            if let x = sunset {
                RuleMark(x: .value("日没", x))
                    .foregroundStyle(WColor.ink)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, alignment: .trailing) { Text("日没").font(.system(size: 9)) }
            }
            if let b = transportRule {
                RuleMark(x: .value("バス", b.x))
                    .foregroundStyle(Color(white: 0.33))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .annotation(position: .top, alignment: .trailing) { Text(b.label).font(.system(size: 9)) }
            }
        }
        .chartYScale(domain: (minE - pad)...(maxE + pad))
        .chartXScale(domain: domain)
        // 拡大していないときは表示範囲・スクロール位置を指定しない（横軸を切り替えたときに前の軸の位置が残り、右に余白ができていた）
        .modifier(ZoomScroll(enabled: zoom > 1.01, visible: visible, scrollX: $scrollX))
        .gesture(MagnifyGesture()
            .onChanged { v in setZoom(zoomBase * v.magnification, domain: domain) }
            .onEnded { _ in zoomBase = zoom })
        .onTapGesture { onTap?() }
        .onChange(of: axis) { zoom = 1; zoomBase = 1; scrollX = domain.lowerBound }
        .onAppear { scrollX = domain.lowerBound }
        .chartXAxis {
            if axis == .clock {
                // 時刻表示のときは、ちょうどの時刻（毎時・30分）に目盛りを置く
                AxisMarks(values: clockTicks(lo: scrollX, hi: scrollX + visible)) { v in
                    AxisGridLine().foregroundStyle(WColor.rule)
                    AxisValueLabel {
                        if let x = v.as(Double.self) { Text(axisLabel(x)).font(.system(size: 10).weight(.semibold)).foregroundStyle(WColor.ink) }
                    }
                }
            } else {
                AxisMarks(values: .automatic(desiredCount: 4)) { v in
                    AxisGridLine().foregroundStyle(WColor.rule)
                    AxisValueLabel {
                        if let x = v.as(Double.self) { Text(axisLabel(x)).font(.system(size: 10)).foregroundStyle(WColor.secondary) }
                    }
                }
            }
        }
        .chartYAxis {
            let current = currentElevation
            // 通常の目盛り（現在地の標高に近いものは重なるので出さない）
            AxisMarks(position: .leading, values: Self.yTicks(lo: minE - pad, hi: maxE + pad).filter { t in
                current.map { abs($0 - t) > (maxE - minE + 2 * pad) * 0.12 } ?? true
            }) { v in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3])).foregroundStyle(WColor.rule)
                AxisValueLabel { if let e = v.as(Double.self) { Text("\(Int(e))m").font(.system(size: 9)).foregroundStyle(WColor.secondary) } }
            }
            if let current {
                AxisMarks(position: .leading, values: [current]) { v in
                    AxisValueLabel {
                        if let e = v.as(Double.self) { Text("\(Int(e.rounded()))m").font(.system(size: 10).weight(.bold)).foregroundStyle(WColor.ink) }
                    }
                }
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("標高断面図")
        .accessibilityValue(accessibilitySummary)
    }

    /// 現在地の標高（登山中で現在地があるときだけ）
    private var currentElevation: Double? {
        guard showsCurrent, snapshot != nil, xValue(distance: progress) != nil else { return nil }
        return analysis.profile.elevation(at: progress)
    }

    /// 標高の目盛り：きりのよい値で3本前後
    static func yTicks(lo: Double, hi: Double) -> [Double] {
        let span = max(1, hi - lo)
        let step = [10.0, 20, 50, 100, 200, 250, 500, 1000].first { span / $0 <= 4 } ?? 2000
        var t = (lo / step).rounded(.up) * step
        var out: [Double] = []
        while t <= hi { out.append(t); t += step }
        return out
    }

    /// 時刻表示の基準：現在地を現在時刻とする（開始前は「今ここから歩き出したら」の時刻。予定の開始時刻は使わない）
    private var clockAnchor: (x: Double, date: Date)? {
        guard let x = xValue(distance: progress) else { return nil }
        return (x, snapshot?.now ?? Date())
    }

    /// 表示範囲（分）の中で、ちょうどの時刻に当たる横軸の値。目盛りが6本以下になる間隔を選ぶ
    private func clockTicks(lo: Double, hi: Double) -> [Double] {
        guard let a = clockAnchor else { return [] }
        // 横軸の値 x の時刻は a.date + (x - a.x) 分。その日の0時からの分に直して、ちょうどの時刻を探す
        let base = a.date.timeIntervalSince(JapaneseHolidays.calendar.startOfDay(for: a.date)) / 60 - a.x
        let span = hi - lo
        let step = [15.0, 30, 60, 120, 180].first { span / $0 <= 6 } ?? 240
        var t = ((base + lo) / step).rounded(.up) * step - base
        var out: [Double] = []
        while t <= hi { out.append(t); t += step }
        return out
    }

    /// 拡大率を変える。表示範囲の中心を保つ
    private func setZoom(_ z: CGFloat, domain: ClosedRange<Double>) {
        let full = domain.upperBound - domain.lowerBound
        let newZoom = min(Self.maxZoom, max(1, z))
        let center = scrollX + full / Double(zoom) / 2
        let length = full / Double(newZoom)
        zoom = newZoom
        scrollX = min(max(domain.lowerBound, center - length / 2), domain.upperBound - length)
    }

    /// 横軸は行程の範囲（＋バス発車）に限定する。下山予測の幅は図に描かない（数値で表示しているため・右に余白ができるため）（0時起点にしない・日没までは広げない）
    private func xDomain(_ pts: [Point]) -> ClosedRange<Double> {
        var lo = pts.first?.x ?? 0, hi = pts.last?.x ?? 1
        if let b = transportRule, b.x > lo, b.x < hi + 120 { hi = max(hi, b.x) }
        if hi <= lo { hi = lo + 1 }
        let pad = (hi - lo) * 0.03
        return (lo - pad)...(hi + pad)
    }

    private func axisLabel(_ x: Double) -> String {
        switch axis {
        case .distance: return String(format: x < 10 ? "%.1fkm" : "%.0fkm", x)
        case .duration: return x <= 0 ? "0分" : HikeFormat.duration(x * 60)
        case .clock: return clockAnchor.map { HikeFormat.clock($0.date.addingTimeInterval((x - $0.x) * 60)) } ?? ""
        }
    }

    private var accessibilitySummary: String {
        let p = analysis.profile
        let rest = p.ascentDescent(from: progress)
        return "現在地の標高 約\(Int(p.elevation(at: progress)))メートル。残りの上り \(Int(rest.ascent))メートル、下り \(Int(rest.descent))メートル"
    }
}

/// 凡例
struct ElevationLegend: View {
    let axis: ProfileAxis
    var body: some View {
        HStack(spacing: WSpace.m) {
            legend(color: WColor.quiet, dashed: false, "通過済み（実績）")
            legend(color: WColor.ink, dashed: false, axis == .distance ? "これから" : "これから（予測）")
            if axis != .distance { legend(color: Color(white: 0.33), dashed: true, "下山予測の幅") }
        }
        .font(.system(size: 10))
        .foregroundStyle(WColor.secondary)
    }

    private func legend(color: Color, dashed: Bool, _ text: String) -> some View {
        HStack(spacing: 4) {
            Path { p in p.move(to: CGPoint(x: 0, y: 3)); p.addLine(to: CGPoint(x: 16, y: 3)) }
                .stroke(color, style: StrokeStyle(lineWidth: 2, dash: dashed ? [4, 3] : []))
                .frame(width: 16, height: 6)
            Text(text)
        }
    }
}

/// 拡大しているときだけ横スクロールと表示範囲を指定する
private struct ZoomScroll: ViewModifier {
    let enabled: Bool
    let visible: Double
    @Binding var scrollX: Double
    func body(content: Content) -> some View {
        if enabled {
            content
                .chartScrollableAxes(.horizontal)
                .chartXVisibleDomain(length: visible)
                .chartScrollPosition(x: $scrollX)
        } else {
            content
        }
    }
}
