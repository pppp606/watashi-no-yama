import SeriesShared
import SwiftUI
import UniformTypeIdentifiers
import WatashiCore
import WatashiServices
import WatashiUI

struct PlanView: View {
    let model: AppModel
    let onActivated: () -> Void
    @State private var flow = PlanFlow()
    @State private var editingStop: TransportStop?
    @State private var editingExistingIndex: Int?

    private var hasKey: Bool {
        ((try? model.secrets.read(model.llmSettings.provider.keychainKey)) ?? nil)?.isEmpty == false
    }

    var body: some View {
        VStack(spacing: 0) {
        // 地名の確認画面では、地図をスクロールの外に置いて画面の上端に固定する
        if (flow.stage == .resolving || flow.stage == .routing), flow.resolutions.contains(where: { !$0.candidates.isEmpty }) {
            placeMap
        }
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: 0).id("top")
                switch flow.stage {
                case .input, .interpreting:
                    inputSection
                    savedPlansSection
                case .resolving, .routing:
                    resolutionSection
                case .preview, .saving:
                    if let d = flow.draft { PlanPreview(model: model, flow: flow, draft: d, editStop: { i in
                        editingExistingIndex = i
                        editingStop = i.map { flow.transportStops[$0] } ?? TransportStop(name: "", provenance: Provenance(source: "手入力", fetchedAt: Date(), verification: .userProvided))
                    }, onSaved: onActivated) }
                }
                if let e = flow.error { WNotice(e, symbol: "exclamationmark.triangle").padding(.vertical, WSpace.s) }
                if let i = flow.info { WNotice(i, symbol: "checkmark.circle").padding(.vertical, WSpace.s) }
            }
            .wScreen()
        }
        // 下へスクロールするとキーボードを閉じる
        .scrollDismissesKeyboard(.interactively)
        // 経路探索が終わって確認画面に切り替わったら先頭に戻す（確認画面の描画後に）
        .onChange(of: flow.stage) { _, new in
            guard new == .preview else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                proxy.scrollTo("top", anchor: .top)
            }
        }
        }
        }
        #if DEBUG
        // 画面確認用（起動引数 -routeDemo）：高尾山口駅→高尾山を探索して確認画面へ進む
        .task {
            let args = ProcessInfo.processInfo.arguments
            guard args.contains("-routeDemo") || args.contains("-resolveDemo"), flow.stage == .input else { return }
            let prov = Provenance(source: "debug", verification: .unverified)
            func place(_ n: String, _ lat: Double, _ lon: Double, _ k: PlanIntent.Place.Kind, _ role: String) -> PlaceResolution {
                let r = ResolvedPlace(id: n, query: n, name: n, coordinate: Coordinate(latitude: lat, longitude: lon), provenance: prov)
                return PlaceResolution(place: .init(name: n, kind: k), role: role, candidates: [r], selected: r)
            }
            if args.contains("-resolveDemo") {
                // 「高尾」が曖昧で、LLM が高尾山を推定した状態
                func c(_ id: String, _ n: String, _ lat: Double, _ lon: Double) -> ResolvedPlace {
                    ResolvedPlace(id: id, query: "高尾", name: n, coordinate: Coordinate(latitude: lat, longitude: lon), provenance: prov)
                }
                var end = PlaceResolution(place: .init(name: "高尾", kind: .other), role: "end",
                                          candidates: [c("a", "高尾山", 35.6252, 139.2436), c("b", "高尾町", 35.6353, 139.2703), c("c", "高尾", 35.7216, 139.2393), c("d", "高尾", 35.3474, 139.1856)], selected: nil)
                end.selected = end.candidates[0]
                end.suggested = true
                flow.resolutions = [place("小仏バス停", 35.6397, 139.2321, .busStop, "start"), place("小仏城山", 35.6298, 139.2211, .summit, "via0"), end]
                flow.stage = .resolving
                return
            }
            flow.resolutions = [place("高尾山口駅", 35.6325, 139.2700, .station, "start"), place("高尾山", 35.6251, 139.2436, .summit, "end")]
            flow.stage = .resolving
            await flow.route(model: model)
            print("[routeDemo] stage=\(flow.stage) error=\(flow.error ?? "-") junctions=\(flow.draft?.junctions.count ?? -1)")
        }
        #endif
        .sheet(item: $editingStop) { stop in
            TransportEditorView(stop: stop) { saved in
                SeriesLog.tap("transport.save", ["new": .bool(editingExistingIndex == nil), "departures": .int(saved.departures.count)])
                if let i = editingExistingIndex { flow.transportStops[i] = saved } else { flow.transportStops.append(saved) }
                editingStop = nil
            } onCancel: { SeriesLog.tap("transport.cancel"); editingStop = nil }
        }
        // 段階（入力・地名の確認・確認）と帰りの便のシートを画面として記録する
        .onChange(of: flow.stage, initial: true) { _, s in SeriesLog.screen(Self.logName(s)) }
        .onChange(of: editingStop == nil) { _, closed in SeriesLog.screen(closed ? Self.logName(flow.stage) : "transport") }
    }

    // MARK: 入力

    private var inputSection: some View {
        WSection {
            VStack(alignment: .leading, spacing: WSpace.m) {
                Text("登山計画").font(.system(.title2).weight(.bold))
                WField("") {
                    TextEditor(text: $flow.text)
                        .frame(minHeight: 110)
                        .scrollContentBackground(.hidden)
                        .accessibilityLabel("登山計画の文章")
                }
                if hasKey {
                    Button {
                        SeriesLog.tap("plan.interpret", ["chars": .int(flow.text.count)])
                        Task { await flow.interpret(model: model) }
                    } label: {
                        HStack { if flow.stage == .interpreting { ProgressView().tint(.white) }; Text(flow.stage == .interpreting ? "解釈中…" : "計画を生成") }
                    }
                    .buttonStyle(.wPrimary)
                    .disabled(flow.stage == .interpreting || flow.text.trimmingCharacters(in: .whitespaces).isEmpty)
                } else {
                    WNotice("APIキー未設定", symbol: "key")
                }
            }
        }
    }

    private var savedPlansSection: some View {
        WSection(showsRule: false) {
            VStack(alignment: .leading, spacing: WSpace.s) {
                WEyebrow("保存済みの計画")
                let plans = model.plans
                ForEach(plans) { r in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(r.title).font(WFont.body.weight(.semibold))
                                if model.plan?.id == r.id { WStatusTag("使用中", symbol: "checkmark") }
                            }
                            Text(offlineLabel(r)).font(WFont.fine).foregroundStyle(WColor.secondary)
                        }
                        Spacer()
                        Menu {
                            Button("この計画を使う") { SeriesLog.tap("plan.use"); model.activate(r); onActivated() }
                            Button("編集") { SeriesLog.tap("plan.edit"); edit(r) }
                            Button("地図・標高を再取得") { SeriesLog.tap("plan.refetch"); Task { if let p = r.plan { await OfflinePack.prepare(record: r, plan: p, tiles: model.tiles, http: flow.http) { _ in } } } }
                            if !model.isHiking || model.session?.planID != r.id { Button("削除", role: .destructive) { SeriesLog.tap("plan.delete"); model.delete(r) } }
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.system(size: 20)).frame(width: WSpace.tap, height: WSpace.tap)
                        }
                        .accessibilityLabel("\(r.title)の操作")
                    }
                    WRule()
                }
            }
        }
    }

    /// 利用状況ログの画面名
    static func logName(_ s: PlanFlow.Stage) -> String {
        switch s {
        case .input, .interpreting: "plan"
        case .resolving, .routing: "plan.resolve"
        case .preview, .saving: "plan.preview"
        }
    }

    private func offlineLabel(_ r: PlanRecord) -> String {
        guard let at = r.offlinePreparedAt else { return "未保存" }
        let map = r.offlineMapTilesTotal > 0 ? "地図 \(r.offlineMapTiles)/\(r.offlineMapTilesTotal)" : "地図なし"
        return "保存 \(at.formatted(.dateTime.month().day().hour().minute()))・\(map)・標高\(r.offlineDEMReady ? "あり" : "なし")"
    }

    private func edit(_ r: PlanRecord) {
        guard let p = r.plan else { return }
        flow.reset()
        flow.editingPlanID = p.id
        flow.plannedStart = p.plannedStart ?? flow.plannedStart
        flow.transportStops = p.transportStops
        flow.text = p.sourceText ?? ""
        for rest in p.plannedRests {
            if let w = p.waypoints.first(where: { abs(($0.routeDistance ?? -1e9) - rest.routeDistance) < 1 }) { flow.restMinutes[w.id] = Int(rest.minutes) }
        }
        flow.draft = PlanDraft(title: p.title, intent: nil, resolutions: [], route: p.route, wayInfo: [], waypoints: p.waypoints, junctions: p.junctions,
                               pois: p.pois, issues: [], notes: p.acknowledgedIssues.map { "確認済み：\($0)" }, sources: [p.route.provenance], plannedStart: p.plannedStart)
        flow.stage = .preview
    }

    // MARK: 地名の確認

    /// 地図のピン：選んだ地点と、決まっていない地点・推定の地点の候補
    private var placePins: [PlacePickMapView.Pin] {
        flow.resolutions.enumerated().flatMap { i, r -> [PlacePickMapView.Pin] in
            var pins: [PlacePickMapView.Pin] = r.selected.map { [.init(kind: .stop(i), coordinate: $0.coordinate, title: $0.name)] } ?? []
            if r.selected == nil || r.suggested {
                pins += r.candidates.enumerated().compactMap { ci, c in
                    c.id == r.selected?.id ? nil : .init(kind: .candidate(place: i, index: ci), coordinate: c.coordinate, title: c.name)
                }
            }
            return pins
        }
    }

    private var resolutionSection: some View {
        Group {
            WSection {
                VStack(alignment: .leading, spacing: WSpace.s) {
                    Text(flow.intent?.title ?? "計画").font(.system(.title2).weight(.bold))
                    if let i = flow.intent {
                        ForEach(i.trailPreferences, id: \.name) { t in
                            Text("\(t.use ? "通りたい" : "避けたい")：\(t.name)").font(WFont.caption)
                        }
                        if let s = i.startTime { Text("開始 \(s)\(i.dateExpression.map { "・\($0)" } ?? "")").font(WFont.caption) }
                    }
                }
            }
            resolutionBody
        }
    }

    private var placeMap: some View {
        PlacePickMapView(pins: placePins, onSelect: { place, index in
            guard flow.resolutions.indices.contains(place), flow.resolutions[place].candidates.indices.contains(index) else { return }
            flow.resolutions[place].selected = flow.resolutions[place].candidates[index]
            flow.resolutions[place].suggested = false
            SeriesLog.tap("place.pick", ["via": "map"])
        })
        .frame(height: 340)
        .ignoresSafeArea(edges: .top)
    }

    @ViewBuilder
    private var resolutionBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if flow.choosing {
                HStack(spacing: WSpace.s) { ProgressView(); Text("候補を選択中").font(WFont.caption).foregroundStyle(WColor.secondary) }
            }
            ForEach($flow.resolutions) { $r in
                PlaceResolutionRow(resolution: $r, number: (flow.resolutions.firstIndex { $0.id == r.id } ?? 0) + 1, onSearch: { q in SeriesLog.tap("place.search"); Task { await flow.research(r.id, query: q) } },
                                   onRemove: r.role.hasPrefix("via") ? { SeriesLog.tap("place.remove"); flow.removeVia(r.id) } : nil)
            }
            AddPlaceRow { name, asEnd in SeriesLog.tap("place.add", ["asEnd": .bool(asEnd)]); await flow.addPlace(name, asEnd: asEnd) }
            VStack(spacing: WSpace.s) {
                Button {
                    SeriesLog.tap("plan.route", ["places": .int(flow.resolutions.count)])
                    Task { await flow.route(model: model) }
                } label: {
                    HStack { if flow.stage == .routing { ProgressView().tint(.white) }; Text(flow.stage == .routing ? (flow.routingStatus ?? "探索中…") : "ルート探索") }
                }
                .buttonStyle(.wPrimary)
                .disabled(!flow.canRoute || flow.stage == .routing)
                Button("戻る") { SeriesLog.tap("plan.back"); flow.stage = .input }.buttonStyle(.wSecondary)
            }
            .padding(.vertical, WSpace.l)
        }
    }
}

struct PlaceResolutionRow: View {
    @Binding var resolution: PlaceResolution
    /// 地図のピンの番号
    var number = 1
    let onSearch: (String) -> Void
    let onRemove: (() -> Void)?
    @State private var query = ""

    var body: some View {
        WSection {
            VStack(alignment: .leading, spacing: WSpace.s) {
                HStack {
                    WEyebrow("\(number) \(roleLabel)")
                    Spacer()
                    switch resolution.status {
                    case .resolved where resolution.suggested: WStatusTag("推定", symbol: "sparkles", emphasis: .strong)
                    case .resolved: WStatusTag("確定", symbol: "checkmark.circle")
                    case .ambiguous: WStatusTag("未選択", symbol: "questionmark.circle", emphasis: .strong)
                    case .notFound: WStatusTag("見つかりません", symbol: "xmark.circle", emphasis: .strong)
                    }
                }
                Text(resolution.place.name).font(WFont.item)
                if !resolution.candidates.isEmpty {
                    ForEach(resolution.candidates) { c in
                        Button {
                            resolution.selected = c
                            resolution.suggested = false
                            SeriesLog.tap("place.pick", ["via": "list"])
                        } label: {
                            HStack {
                                Image(systemName: resolution.selected?.id == c.id ? "largecircle.fill.circle" : "circle")
                                VStack(alignment: .leading) {
                                    Text(c.name).font(WFont.body)
                                    Text(String(format: "%.4f, %.4f", c.coordinate.latitude, c.coordinate.longitude) + (c.detail.flatMap { Int($0) == nil ? "・\($0)" : nil } ?? ""))
                                        .font(WFont.fine).foregroundStyle(WColor.secondary)
                                }
                                Spacer()
                            }
                            .frame(minHeight: WSpace.tap)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                if let note = resolution.note { WNotice(note, symbol: "exclamationmark.circle") }
                if resolution.status != .resolved {
                    HStack {
                        TextField("", text: $query).textFieldStyle(.roundedBorder)
                        Button("検索") { onSearch(query) }.buttonStyle(.wSecondary).frame(width: 80).disabled(query.isEmpty)
                    }
                }
                if let onRemove { Button("除外", role: .destructive, action: onRemove).font(WFont.caption).frame(minHeight: WSpace.tap) }
            }
        }
        .onAppear { query = resolution.place.name }
    }

    private var roleLabel: String {
        switch resolution.role {
        case "start": "出発地"
        case "end": "下山口・目的地"
        default: "経由地"
        }
    }
}

/// ルート候補の確認と保存
struct PlanPreview: View {
    let model: AppModel
    @Bindable var flow: PlanFlow
    let draft: PlanDraft
    let editStop: (Int?) -> Void
    let onSaved: () -> Void

    var body: some View {
        let plan = flow.makePlan() ?? HikePlanData(title: draft.title, route: draft.route)
        let analysis = PlanAnalysis(plan: plan)
        let engine = HikeEngine(plan: plan, paceProfile: model.paceProfile, analysis: analysis)
        let snap = engine.snapshot(now: Date())
        VStack(alignment: .leading, spacing: 0) {
            WSection {
                VStack(alignment: .leading, spacing: WSpace.m) {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(draft.title).font(.system(.title2).weight(.bold))
                        }
                        Spacer()
                        WStatusTag(flow.editingPlanID == nil ? "未保存" : "編集中")
                    }
                    HStack(spacing: WSpace.m) {
                        WMetric("距離", value: HikeFormat.distance(draft.route.totalDistance), leadingBar: true).frame(maxWidth: .infinity, alignment: .leading)
                        WMetric("累積上昇", value: analysis.profile.quality == .unavailable ? "不明" : "\(Int(analysis.totalAscent)) m", leadingBar: true).frame(maxWidth: .infinity, alignment: .leading)
                        WMetric("所要（休憩込）", value: snap.prediction.map { HikeFormat.duration($0.remainingSeconds - max(0, plan.plannedStart.map { $0.timeIntervalSinceNow } ?? 0)) } ?? "不明", leadingBar: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    RouteMapView(plan: plan, progress: nil, tiles: model.tiles, follow: false, offlineOnly: false, showsJunctions: false)
                        .frame(height: 340)
                        .wBleed()
                    if analysis.profile.quality != .unavailable {
                        ElevationChartView(plan: plan, analysis: analysis, snapshot: nil, axis: .distance, height: 160, showsCurrent: false, paceProfile: model.paceProfile)
                            .padding(.horizontal, 6)
                            .wBleed()
                        Text("分岐 \(draft.junctions.count)・休憩候補 \(analysis.restCandidates.count)").font(WFont.caption).foregroundStyle(WColor.secondary)
                    }
                    if let d = snap.daylight {
                        Text("下山予測 \(HikeFormat.clock(d.finish.earliest))–\(HikeFormat.clock(d.finish.latest))・日没 \(HikeFormat.clock(d.sunset))")
                            .font(WFont.caption).foregroundStyle(WColor.secondary)
                        if let w = d.warning { WNotice(w, symbol: "sunset") }
                    }
                }
            }
            WSection {
                VStack(alignment: .leading, spacing: WSpace.s) {
                    WEyebrow("地点")
                    ForEach(draft.waypoints) { w in
                        HStack {
                            Image(systemName: w.kind == .summit ? "mountain.2" : "circle").imageScale(.small)
                            VStack(alignment: .leading) {
                                Text(w.name).font(WFont.body)
                                Text(w.routeDistance.map(HikeFormat.distance) ?? "ルート外").font(WFont.fine).foregroundStyle(WColor.secondary)
                            }
                            Spacer()
                            WStepper("休憩 \(flow.restMinutes[w.id] ?? 0)分", value: Binding(get: { flow.restMinutes[w.id] ?? 0 }, set: { flow.restMinutes[w.id] = $0 }), in: 0...120, step: 5)
                        }
                    }
                }
            }
            WSection {
                VStack(alignment: .leading, spacing: WSpace.s) {
                    WEyebrow("開始予定")
                    DatePicker("開始予定", selection: $flow.plannedStart).labelsHidden()
                    WEyebrow("帰りの便").padding(.top, WSpace.s)
                    ForEach(Array(flow.transportStops.enumerated()), id: \.element.id) { i, s in
                        Button { editStop(i) } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(s.name).font(WFont.body)
                                    Text("\(s.departures.count)便").font(WFont.fine).foregroundStyle(WColor.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                            }.frame(minHeight: WSpace.tap)
                        }.buttonStyle(.plain)
                    }
                    Button { editStop(nil) } label: {
                        Label("追加", systemImage: "plus").font(WFont.caption).frame(minHeight: WSpace.tap)
                    }
                    .buttonStyle(.plain)
                }
            }
            if !draft.issues.isEmpty || flow.needsAcknowledgement {
                WSection {
                    VStack(alignment: .leading, spacing: WSpace.s) {
                        WEyebrow("確認")
                        ForEach(draft.issues, id: \.message) { WNotice($0.message, symbol: $0.isBlocking ? "exclamationmark.triangle.fill" : "info.circle") }
                        if flow.needsAcknowledgement {
                            Toggle(isOn: $flow.acknowledged) { Text("確認済み").font(WFont.body) }
                                .tint(WColor.active)
                        }
                    }
                }
            }
            VStack(spacing: WSpace.s) {
                Button {
                    SeriesLog.tap("plan.save", ["new": .bool(flow.editingPlanID == nil), "transportStops": .int(flow.transportStops.count)])
                    Task { if await flow.save(model: model) != nil { onSaved() } }
                } label: {
                    HStack { if flow.stage == .saving { ProgressView().tint(.white) }; Text(flow.stage == .saving ? (flow.offlineProgress ?? "保存中…") : "保存") }
                }
                .buttonStyle(.wPrimary)
                .disabled(flow.stage == .saving || (flow.needsAcknowledgement && !flow.acknowledged))
                HStack {
                    Button { SeriesLog.tap("plan.reverse"); flow.reverseDraft() } label: {
                        Label("逆向き", systemImage: "arrow.left.arrow.right").frame(minHeight: WSpace.tap)
                    }
                    Spacer()
                    Button { SeriesLog.tap("plan.reset"); flow.reset() } label: {
                        Label("やり直す", systemImage: "arrow.uturn.backward").frame(minHeight: WSpace.tap)
                    }
                }
                .font(WFont.caption)
                .buttonStyle(.plain)
                .foregroundStyle(WColor.secondary)
            }
            .padding(.vertical, WSpace.l)
        }
    }
}


/// 計画の確認中に地点（経由地・下山口）を追加する
struct AddPlaceRow: View {
    let onAdd: (String, Bool) async -> Void
    @State private var name = ""
    @State private var asEnd = false
    @State private var busy = false

    var body: some View {
        WSection {
            VStack(alignment: .leading, spacing: WSpace.s) {
                WEyebrow("地点を追加")
                TextField("地名", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.search)
                Picker("追加する位置", selection: $asEnd) {
                    Text("経由地").tag(false)
                    Text("終点").tag(true)
                }
                .pickerStyle(.segmented)
                Button(busy ? "検索中…" : "追加") {
                    busy = true
                    Task {
                        await onAdd(name, asEnd)
                        name = ""
                        busy = false
                    }
                }
                .buttonStyle(.wSecondary)
                .disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}
