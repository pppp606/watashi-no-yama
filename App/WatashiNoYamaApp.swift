import SeriesShared
import SwiftData
import SwiftUI
import WatashiUI

@main
struct WatashiNoYamaApp: App {
    let container: ModelContainer
    @State private var model: AppModel

    init() {
        SeriesLog.start()
        do {
            // App Group（シリーズ共有）を付けると、既定では保存先が共有の場所に移る。記録はこのアプリの場所に置いたままにする
            container = try ModelContainer(for: PlanRecord.self, SessionRecord.self, LearningRecord.self,
                                           configurations: ModelConfiguration(groupContainer: .none))
        } catch {
            fatalError("保存領域を開けません: \(error)")
        }
        _model = State(initialValue: AppModel(context: container.mainContext))
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .preferredColorScheme(.light)
        }
        .modelContainer(container)
    }
}

enum Tab: Hashable {
    case hike, map, plan, settings
    /// 利用状況ログの画面名
    var logName: String {
        switch self { case .hike: "hike"; case .map: "map"; case .plan: "plan"; case .settings: "settings" }
    }
}

struct RootView: View {
    let model: AppModel
    @State private var tab: Tab = {
        // 画面確認用の起動引数（-tab plan|map|settings）
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-tab"), i + 1 < args.count else { return .hike }
        switch args[i + 1] { case "plan": return .plan; case "map": return .map; case "settings": return .settings; default: return .hike }
    }()
    @Environment(\.scenePhase) private var phase
    @State private var keyboard = KeyboardState()

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch tab {
                case .hike: HikeView(model: model, openPlan: { tab = .plan })
                case .plan: PlanView(model: model, onActivated: { tab = .hike })
                case .map: MapScreen(model: model)
                case .settings: SettingsView(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // キーボード表示中は下のメニューを隠し、入力欄の画面を広く使う。代わりに閉じるボタンを出す
            .keyboardDismissButton(keyboard)
            if !keyboard.isVisible {
            WTabBar(items: [
                .init(value: Tab.hike, title: "山行中", symbol: "mountain.2"),
                .init(value: Tab.map, title: "地図", symbol: "map"),
                .init(value: Tab.plan, title: "計画", symbol: "calendar"),
                .init(value: Tab.settings, title: "設定", symbol: "slider.horizontal.3"),
            ], selection: $tab, itemHeight: 48, padding: EdgeInsets(top: 6, leading: WSpace.s, bottom: 0, trailing: WSpace.s))
            }
        }
        .background(WColor.paper)
        .foregroundStyle(WColor.ink)
        .onChange(of: phase) { _, p in model.setScreenActive(p == .active) }
        .onChange(of: phase, initial: true) { _, p in
            if p == .active { SeriesLog.phase(active: true) } else if p == .background { SeriesLog.phase(active: false) }
        }
        .onChange(of: tab, initial: true) { _, t in SeriesLog.screen(t.logName) }
    }
}
