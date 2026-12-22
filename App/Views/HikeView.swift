import SwiftUI
import WatashiCore
import WatashiUI

/// 登山中の主要画面：開いた瞬間に「残り」「日没・帰りの便に間に合うか」「次の分岐」「休憩候補」が分かる
struct HikeView: View {
    let model: AppModel
    let openPlan: () -> Void
    @State private var axis: ProfileAxis = .clock
    @State private var confirmFinish = false
    // 折りたたみの状態（次に開いたときも同じ）
    @AppStorage("hike.open.transport") private var openTransport = false
    @AppStorage("hike.open.daylight") private var openDaylight = false
    @AppStorage("hike.open.rest") private var openRest = false

    var body: some View {
        if let plan = model.plan, let engine = model.engine {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    let snap = model.snapshot
                    // 最上部：次の分岐（登山中に一番見たいもの）→ 主要な残り → 折りたためる詳細
                    routeSection(plan: plan, snap: snap)
                    profileSection(plan: plan, analysis: engine.analysis, snap: snap)
                    // 交通機関は登録したときだけ表示する（車・徒歩で帰る山行も多いため）
                    ForEach(snap?.transport ?? [], id: \.stop.id) { t in transportSection(t) }
                    if let d = snap?.daylight { daylightSection(d).id("daylight") }
                    restSection(snap: snap)
                    recordingSection(plan: plan, snap: snap)
                    Spacer().frame(height: WSpace.m)
                }
                .wScreen()
            }
            .refreshable { model.refresh() }
            #if DEBUG
            // 画面確認用（起動引数 -scrollTo daylight）
            .task {
                let a = ProcessInfo.processInfo.arguments
                if let i = a.firstIndex(of: "-scrollTo"), i + 1 < a.count {
                    try? await Task.sleep(for: .milliseconds(500))
                    proxy.scrollTo(a[i + 1], anchor: .top)
                }
            }
            #endif
            }
        } else {
            emptyState
        }
    }

    // MARK: 最上部：コースと主要な残り

    @ViewBuilder
    private func routeSection(plan: HikePlanData, snap: HikeSnapshot?) -> some View {
        WSection {
            VStack(alignment: .leading, spacing: WSpace.m) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(plan.startName) → \(plan.endName)").font(WFont.label).foregroundStyle(WColor.secondary).lineLimit(2)
                    Spacer()
                    positionTag(snap)
                }
                junctionCard(snap: snap)
                if let lateral = snap?.lateralDistance, snap?.deviation.isOffRoute == true {
                    WNotice("ルートから約\(Int(lateral))m", symbol: "exclamationmark.triangle.fill")
                }
                if snap?.isAmbiguousPosition == true {
                    WNotice("往復区間：位置が曖昧", symbol: "arrow.triangle.swap")
                }
            }
        }
    }

    private func positionTag(_ snap: HikeSnapshot?) -> some View {
        guard model.isHiking, let snap else { return WStatusTag(model.isHiking ? "測位待ち" : "未開始", symbol: "pause.circle", emphasis: .muted) }
        switch snap.deviation {
        case .offRoute: return WStatusTag("ルート外", symbol: "exclamationmark.triangle.fill", emphasis: .strong)
        case .suspected: return WStatusTag("ルートから離れ気味", symbol: "exclamationmark.triangle")
        case .degraded(let a): return WStatusTag("測位精度低下 ±\(Int(a))m", symbol: "location.slash")
        case .lost(let t): return WStatusTag("最終測位 \(HikeFormat.clock(t))", symbol: "location.slash", emphasis: .strong)
        case .noFix: return WStatusTag("測位待ち", symbol: "location")
        case .onRoute: return WStatusTag("予定ルート上", symbol: "checkmark.circle")
        }
    }

    private func remainingTime(_ snap: HikeSnapshot?) -> String {
        guard let p = snap?.prediction, let f = p.finish else { return "不明" }
        // 未開始なら開始予定からの所要時間、登山中なら現在からの残り
        let from = model.isHiking ? Date() : (p.estimate(atDistance: p.progress)?.center ?? p.madeAt)
        return HikeFormat.duration(f.center.timeIntervalSince(from))
    }

    private func remainingRange(_ snap: HikeSnapshot?) -> String? {
        guard let f = snap?.prediction?.finish else { return nil }
        return "\(HikeFormat.clock(f.earliest))〜\(HikeFormat.clock(f.latest))"
    }

    // MARK: 標高断面図

    @ViewBuilder
    private func profileSection(plan: HikePlanData, analysis: PlanAnalysis, snap: HikeSnapshot?) -> some View {
        // 主要な残り（所要時間・登り返し・上昇）と標高図を一つのブロックにまとめる
        WSection {
            VStack(alignment: .leading, spacing: WSpace.m) {
                HStack(alignment: .top, spacing: 0) {
                    compactMetric(model.isHiking ? "下山まで" : "所要", remainingTime(snap), remainingRange(snap))
                    Rectangle().fill(WColor.rule).frame(width: 1).padding(.horizontal, WSpace.s)
                    compactMetric("残り上昇", snap?.remainingClimbs.map { "\(Int($0.remainingAscent))m" } ?? (snap?.elevationQuality == .unavailable ? "不明" : "—"),
                                  snap?.remainingDistance.map { "残り\(HikeFormat.distance($0))" })
                }
                .fixedSize(horizontal: false, vertical: true)
                if analysis.profile.quality == .unavailable {
                    WNotice("標高なし", symbol: "exclamationmark.triangle")
                } else {
                    // タッチするたびに横軸を 時刻 → 時間 → 距離 と切り替える
                    ElevationChartView(plan: plan, analysis: analysis, snapshot: snap, axis: axis, showsCurrent: model.isHiking, paceProfile: model.paceProfile,
                                       onTap: { axis = axis.next })
                        .padding(.horizontal, 6)
                        .wBleed()
                        .accessibilityHint("タッチで横軸を切り替え")
                }
            }
        }
    }

    private func compactMetric(_ label: String, _ value: String, _ note: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(WFont.caption).foregroundStyle(WColor.secondary)
            Text(value).font(WFont.item).lineLimit(1).minimumScaleFactor(0.6)
            if let note { Text(note).font(WFont.fine).foregroundStyle(WColor.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: 帰りの交通機関

    @ViewBuilder
    private func transportSection(_ t: TransportPlanEvaluation) -> some View {
        WDisclosure("帰りの便", summary: transportSummary(t), isExpanded: $openTransport, trailing: { connectionTag(t) }) {
            VStack(alignment: .leading, spacing: WSpace.s) {
                Text(t.stop.name + (t.stop.lineName.map { " ・ \($0)" } ?? "")).font(WFont.caption).foregroundStyle(WColor.secondary)
                if let n = t.next {
                    HStack(alignment: .lastTextBaseline) {
                        HStack(alignment: .lastTextBaseline, spacing: 3) {
                            Text(n.departure.timeLabel).font(WFont.hero)
                            Text("発").font(WFont.caption).foregroundStyle(WColor.secondary)
                            if n.departure.reservationRequired { WStatusTag("予約制", symbol: "phone") }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(marginText(n)).font(WFont.item)
                            Text("余裕").font(WFont.fine).foregroundStyle(WColor.secondary)
                        }
                    }
                } else {
                    Text(t.confirmation == .suspended ? "運休" : (t.all.isEmpty ? "本日の便なし" : "発車済み"))
                        .font(WFont.item)
                }
                if let w = t.lastServiceWarning { WNotice(w, symbol: "exclamationmark.triangle") }
                WRule()
                HStack {
                    Text(t.arrival.map { "到着 \(HikeFormat.clock($0.earliest))–\(HikeFormat.clock($0.latest))" } ?? "到着 不明")
                        .foregroundStyle(WColor.secondary)
                    Spacer()
                    if let l = t.last { Text("\(l.departure.timeLabel)").bold() + Text(" 最終") }
                }
                .font(WFont.caption)
            }
        }
    }

    private func transportSummary(_ t: TransportPlanEvaluation) -> String {
        guard let n = t.next else { return t.confirmation == .suspended ? "運休" : "便なし" }
        return "\(n.departure.timeLabel)発・\(marginText(n))"
    }

    private func marginText(_ c: ConnectionEvaluation) -> String {
        guard let lo = c.marginMinMinutes, let hi = c.marginMaxMinutes else { return "余裕 不明" }
        if hi < 0 { return "間に合わない" }
        return "約\(HikeFormat.minutes(max(lo, -99)))〜\(HikeFormat.minutes(hi))"
    }

    private func connectionTag(_ t: TransportPlanEvaluation) -> WStatusTag {
        guard let n = t.next else { return WStatusTag("便なし", symbol: "xmark.circle", emphasis: .muted) }
        switch n.status {
        case .comfortable: return WStatusTag("間に合う", symbol: "checkmark.circle")
        case .tight: return WStatusTag("ぎりぎり", symbol: "exclamationmark.circle")
        case .atRisk: return WStatusTag("遅れそう", symbol: "exclamationmark.triangle", emphasis: .strong)
        case .unlikely: return WStatusTag("間に合わない", symbol: "xmark.octagon", emphasis: .strong)
        case .departed: return WStatusTag("発車済み", symbol: "clock", emphasis: .muted)
        case .unknown: return WStatusTag("判定不可", symbol: "questionmark.circle", emphasis: .muted)
        }
    }


    // MARK: 日没（全ての山行の帰りの期限）

    private func daylightSection(_ d: DaylightStatus) -> some View {
        WDisclosure("日没", summary: "\(HikeFormat.clock(d.sunset))・\(daylightMargin(d))", isExpanded: $openDaylight, trailing: { daylightTag(d) }) {
            VStack(alignment: .leading, spacing: WSpace.s) {
                HStack(alignment: .lastTextBaseline) {
                    Text(daylightMargin(d)).font(WFont.item)
                    Spacer()
                    HStack(alignment: .lastTextBaseline, spacing: 3) {
                        Text(HikeFormat.clock(d.sunset)).font(WFont.item)
                        Text("日没").font(WFont.caption).foregroundStyle(WColor.secondary)
                    }
                }
                Text("下山 \(HikeFormat.clock(d.finish.earliest))–\(HikeFormat.clock(d.finish.latest))" + (d.civilDusk.map { "・暗くなる \(HikeFormat.clock($0))" } ?? ""))
                    .font(WFont.caption).foregroundStyle(WColor.secondary)
                if let w = d.warning { WNotice(w, symbol: "exclamationmark.triangle") }
            }
        }
    }

    private func daylightMargin(_ d: DaylightStatus) -> String {
        if d.margin < 0 { return "日没後" }
        let worst = d.worstMargin
        return worst < 0 ? "約\(HikeFormat.duration(d.margin))（遅いと日没後）" : "約\(HikeFormat.duration(worst))〜\(HikeFormat.duration(d.margin))"
    }

    private func daylightTag(_ d: DaylightStatus) -> WStatusTag {
        switch d.level {
        case .ample: WStatusTag("余裕あり", symbol: "sun.max")
        case .tight: WStatusTag("ぎりぎり", symbol: "exclamationmark.circle")
        case .afterSunset: WStatusTag("日没後", symbol: "sunset", emphasis: .strong)
        case .afterDusk: WStatusTag("暗くなってから", symbol: "moon", emphasis: .strong)
        }
    }

    // MARK: 分岐・休憩候補

    /// 次の分岐（最上部）
    @ViewBuilder
    private func junctionCard(snap: HikeSnapshot?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text("次の分岐" + (snap?.nextJunction?.junction.name.map { "・\($0)" } ?? "")).font(WFont.caption).foregroundStyle(WColor.secondary)
                Spacer()
                if let eta = snap?.nextJunctionETA, snap?.nextJunction != nil {
                    Text(aheadLabel(eta, snap: snap)).font(WFont.caption).foregroundStyle(WColor.secondary)
                }
            }
            if let j = snap?.nextJunction {
                Text(junctionTitle(j)).font(WFont.item).fixedSize(horizontal: false, vertical: true)
                let d = junctionDetail(j)
                if !d.isEmpty { Text(d).font(WFont.caption).foregroundStyle(WColor.secondary) }
            } else {
                Text((model.plan?.junctions.isEmpty ?? true) ? "データなし" : "なし").font(WFont.item)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// 休憩候補（折りたたみ）
    @ViewBuilder
    private func restSection(snap: HikeSnapshot?) -> some View {
        let rests = snap?.restCandidates ?? []
        WDisclosure("休憩", summary: rests.first.map { restTitle($0) } ?? "不明", isExpanded: $openRest) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rests, id: \.candidate.id) { r in
                    HStack {
                        Image(systemName: r.candidate.isConfirmed ? "cup.and.saucer" : "questionmark.square.dashed").imageScale(.small)
                        Text(r.candidate.title + (r.candidate.isConfirmed ? "" : "（未確認）")).font(WFont.body)
                        Spacer()
                        Text(r.eta.map { aheadLabel($0, snap: snap) } ?? HikeFormat.distance(r.candidate.routeDistance - (snap?.progress ?? 0)))
                            .font(WFont.caption).foregroundStyle(WColor.secondary)
                    }
                    .frame(minHeight: 32)
                }
                if rests.isEmpty { Text("不明").font(WFont.body) }
            }
        }
    }

    private func junctionTitle(_ j: UpcomingJunction) -> String {
        let d = HikeFormat.distance(j.distanceAhead)
        switch j.instruction {
        case .turn(let dir, _): return "\(d)先を\(dir.label)"
        case .checkSignpost: return "\(d)先 分岐・道標を確認"
        }
    }

    private func junctionDetail(_ j: UpcomingJunction) -> String {
        var parts: [String] = []
        switch j.instruction {
        case .turn(_, let others):
            for o in others { parts.append("\(o.direction.label.replacingOccurrences(of: "へ", with: ""))は\(o.name ?? "別の道")") }
        case .checkSignpost(let reason): parts.append(reason)
        }
        return parts.joined(separator: "・")
    }

    private func restTitle(_ r: (candidate: RestCandidate, eta: ETAEstimate?)) -> String {
        let time = r.eta.map { aheadLabel($0, snap: model.snapshot) + (model.isHiking ? "先" : "") } ?? "\(HikeFormat.distance(r.candidate.routeDistance - (model.snapshot?.progress ?? 0)))先"
        return "\(time) \(r.candidate.title)"
    }

    /// そこまでの時間。登山中は今から、開始前は出発（予定）からの時間
    private func aheadLabel(_ eta: ETAEstimate, snap: HikeSnapshot?) -> String {
        if model.isHiking { return "約\(HikeFormat.duration(eta.center.timeIntervalSinceNow))" }
        guard let p = snap?.prediction, let start = p.estimate(atDistance: p.progress)?.center else { return "約\(HikeFormat.duration(eta.center.timeIntervalSinceNow))" }
        return "出発+\(HikeFormat.duration(eta.center.timeIntervalSince(start)))"
    }


    // MARK: 記録

    @ViewBuilder
    private func recordingSection(plan: HikePlanData, snap: HikeSnapshot?) -> some View {
        WSection(showsRule: false) {
            VStack(alignment: .leading, spacing: WSpace.s) {
                if model.isHiking {
                    Button("終了") { confirmFinish = true }.buttonStyle(.wSecondary)
                        .confirmationDialog("登山を終了しますか？", isPresented: $confirmFinish, titleVisibility: .visible) {
                            Button("終了", role: .destructive) { model.finishHike() }
                        }
                } else {
                    Button("開始") { model.startHike() }.buttonStyle(.wPrimary)
                }
                // 位置情報が使えないなど、記録自体ができない状態だけ出す
                ForEach(model.location.limitations.filter { $0.hasPrefix("位置情報") && $0 != "位置情報 未設定" }, id: \.self) { WNotice($0, symbol: "exclamationmark.triangle") }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: WSpace.l) {
            Text("計画なし").font(WFont.item)
            Button("計画", action: openPlan).buttonStyle(.wPrimary)
            Spacer()
        }
        .padding(.top, WSpace.xl)
        .wScreen()
    }
}
