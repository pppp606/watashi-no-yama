import SwiftUI
import WatashiCore
import WatashiServices
import WatashiUI

/// 設定：LLMのAPIとコース逸脱・分岐の通知のみ。経路探索・省電力・個人モデルの切り替えは置かない
struct SettingsView: View {
    let model: AppModel
    @State private var keyInput = ""
    @State private var showKey = false
    @State private var storedKeyExists = false
    @State private var message: String?
    @State private var testing = false
    @State private var models: [LLMModel] = []
    @State private var modelInput = ""

    @State private var path: [UUID] = []

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    llmSection
                    notificationSection
                    modelSection
                    historySection
                    sourcesSection
                }
                .wScreen()
            }
            .scrollDismissesKeyboard(.interactively)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: UUID.self) { id in
                if let s = model.sessions.first(where: { $0.id == id }) { HikeRecordView(model: model, session: s) }
            }
        }
        .tint(WColor.ink)
        .onAppear(perform: loadProvider)
        #if DEBUG
        // 画面確認用（起動引数 -openRecord）：最新の過去の登山を開く
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-openRecord") else { return }
            // 再生中（-replayFinish）なら終わるのを待つ
            for _ in 0..<240 where model.isHiking { try? await Task.sleep(for: .milliseconds(500)) }
            if let s = model.sessions.first(where: { !$0.isActive }) { path = [s.id] }
        }
        #endif
    }

    // MARK: LLM

    private var llmSection: some View {
        WSection {
            VStack(alignment: .leading, spacing: WSpace.m) {
                Text("設定").font(.system(.title2).weight(.bold))
                WEyebrow("LLM")
                WSegmented(LLMProvider.allCases.map { ($0, $0.label) }, selection: Binding(get: { model.llmSettings.provider }, set: {
                    model.llmSettings.provider = $0
                    loadProvider()
                }), accessibilityLabel: "プロバイダー")
                WField("APIキー") {
                    HStack {
                        Group {
                            if showKey { TextField(storedKeyExists ? "保存済み" : "", text: $keyInput) }
                            else { SecureField(storedKeyExists ? "保存済み" : "", text: $keyInput) }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.password)
                        Button { showKey.toggle() } label: { Image(systemName: showKey ? "eye.slash" : "eye") }
                            .accessibilityLabel(showKey ? "APIキーを隠す" : "APIキーを表示")
                            .frame(width: WSpace.tap, height: 30)
                    }
                }
                HStack(spacing: WSpace.s) {
                    Button("保存") { saveKey() }.buttonStyle(.wPrimary).disabled(keyInput.isEmpty)
                    Button("削除", role: .destructive) { deleteKey() }.buttonStyle(.wSecondary).disabled(!storedKeyExists)
                }
                WField("モデルID") {
                    TextField("", text: $modelInput)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit { model.llmSettings.modelIDs[model.llmSettings.provider] = modelInput }
                }
                if !models.isEmpty {
                    Picker("利用可能なモデル", selection: Binding(get: { modelInput }, set: { modelInput = $0; model.llmSettings.modelIDs[model.llmSettings.provider] = $0 })) {
                        if !models.contains(where: { $0.id == modelInput }) { Text(modelInput.isEmpty ? "未選択" : modelInput).tag(modelInput) }
                        ForEach(models) { Text($0.displayName.map { "\($0)" } ?? $0.id).tag($0.id) }
                    }
                    .tint(WColor.ink)
                }
                Button { Task { await test() } } label: {
                    HStack { if testing { ProgressView() }; Text("接続テスト") }
                }
                .buttonStyle(.wSecondary)
                .disabled(testing || !storedKeyExists)
                if let message { WNotice(message, symbol: "info.circle") }
            }
        }
    }

    private func loadProvider() {
        let p = model.llmSettings.provider
        storedKeyExists = ((try? model.secrets.read(p.keychainKey)) ?? nil)?.isEmpty == false
        keyInput = ""
        modelInput = model.llmSettings.modelIDs[p] ?? ""
        models = []
        message = nil
    }

    private func saveKey() {
        do {
            try model.secrets.write(model.llmSettings.provider.keychainKey, value: keyInput.trimmingCharacters(in: .whitespacesAndNewlines))
            keyInput = ""
            storedKeyExists = true
            message = "保存しました"
        } catch { message = error.localizedDescription }
    }

    private func deleteKey() {
        do {
            try model.secrets.delete(model.llmSettings.provider.keychainKey)
            storedKeyExists = false
            message = "削除しました"
        } catch { message = error.localizedDescription }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        model.llmSettings.modelIDs[model.llmSettings.provider] = modelInput
        do {
            let client = try LLMFactory.client(for: model.llmSettings.provider, secrets: model.secrets)
            models = try await client.listModels()
            let exists = models.contains { $0.id == modelInput }
            message = "OK（\(models.count)モデル）" + (modelInput.isEmpty || exists ? "" : "・\(modelInput) は一覧にない")
        } catch {
            message = error.localizedDescription
        }
    }

    // MARK: 通知

    private var notificationSection: some View {
        WSection {
            VStack(alignment: .leading, spacing: 0) {
                WEyebrow("通知").padding(.bottom, WSpace.s)
                toggleRow("コース逸脱", isOn: Binding(get: { model.settings.deviationNotifications }, set: { model.settings.deviationNotifications = $0 }))
                toggleRow("分岐（120m手前）", isOn: Binding(get: { model.settings.junctionNotifications }, set: { model.settings.junctionNotifications = $0 }))
            }
        }
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        VStack(spacing: 0) {
            WRule()
            Toggle(isOn: isOn) {
                Text(title).font(WFont.body.weight(.semibold))
            }
            .tint(WColor.active)
            .padding(.vertical, 11)
        }
    }

    // MARK: 個人モデル（表示のみ）

    private var modelSection: some View {
        let p = model.paceProfile
        return WSection {
            VStack(alignment: .leading, spacing: WSpace.s) {
                WEyebrow("歩行モデル")
                Text(p.confidence.label).font(WFont.item)
                Text("\(p.hikeCount)回・観測\(Int(p.totalObservedMinutes))分・休憩\(Int(p.restMinutesPerHour.rounded()))分/時").font(WFont.caption).foregroundStyle(WColor.secondary)
                ForEach(GradeClass.allCases, id: \.self) { c in
                    HStack {
                        Text(c.label).font(WFont.caption)
                        Spacer()
                        Text(String(format: "×%.2f", p.factor(for: c))).font(WFont.caption.monospacedDigit())
                        Text(p.classes[c].map { "\(Int($0.observedMinutes))分" } ?? "—").font(WFont.fine).foregroundStyle(WColor.secondary)
                    }
                }
            }
        }
    }

    // MARK: 履歴

    private var historySection: some View {
        WSection {
            VStack(alignment: .leading, spacing: WSpace.s) {
                WEyebrow("過去の登山")
                let sessions = model.sessions.filter { !$0.isActive }
                if sessions.isEmpty { Text("—").font(WFont.caption).foregroundStyle(WColor.secondary) }
                ForEach(sessions.prefix(20)) { s in
                    NavigationLink(value: s.id) {
                    HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.planTitle).font(WFont.body.weight(.semibold))
                        Text("\(s.startedAt.formatted(.dateTime.year().month().day()))・\(HikeFormat.distance(s.distanceWalked))").font(WFont.caption).foregroundStyle(WColor.secondary)
                        if let pred = s.predictedFinishAtStart {
                            let actual = s.actualFinish.map { "実績 \(HikeFormat.clock($0))（\(HikeFormat.minutes($0.timeIntervalSince(pred) / 60))）" } ?? "未到達"
                            Text("予測 \(HikeFormat.clock(pred))・\(actual)").font(WFont.caption).foregroundStyle(WColor.secondary)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(WColor.quiet)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    WRule()
                }
            }
        }
    }

    // MARK: 出典

    private var sourcesSection: some View {
        WSection(showsRule: false) {
            VStack(alignment: .leading, spacing: 4) {
                WEyebrow("保存データ")
                Group {
                    Text("経路探索 \(ByteCountFormatter.string(fromByteCount: SegmentStore.makeDefault().totalBytes(), countStyle: .file))")
                    Text("地図・標高 \(ByteCountFormatter.string(fromByteCount: Int64(model.tiles.totalBytes()), countStyle: .file))")
                }
                .font(WFont.fine).foregroundStyle(WColor.secondary)
                WEyebrow("出典").padding(.top, WSpace.m)
                ForEach(Self.sources, id: \.self) { WFineText($0) }
            }
        }
    }

    private static let sources = [
        "地図：地理院タイル（国土地理院）",
        "標高：\(GSIDEM.attribution)",
        "経路・休憩候補・分岐：© OpenStreetMap contributors（ODbL）",
        "経路探索：BRouter（MIT）",
        "地名検索：国土地理院、Apple マップ",
    ]
}
