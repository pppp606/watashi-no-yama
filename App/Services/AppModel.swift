import Foundation
import SeriesShared
import Observation
import SwiftData
import UIKit
import WatashiCore
import WatashiServices

/// アプリ全体の状態。登山中の計算は端末内の HikeEngine で行い、通信を使わない
@MainActor
@Observable
final class AppModel {
    let context: ModelContext
    let location = LocationService()
    let notifications = NotificationService()
    /// API キーはシリーズ共有のキーチェーン（私のAPI が管理）から読む。前の版でこのアプリに保存したキーは共有の場所へ写す
    let secrets: SecretStore = SeriesSecretStore()
    let tiles = TileStore.appDefault()

    var settings = AppSettings.load() { didSet { settings.save() } }
    var llmSettings = LLMSettings.load() { didSet { llmSettings.save() } }

    private(set) var plan: HikePlanData?
    private(set) var planRecord: PlanRecord?
    private(set) var engine: HikeEngine?
    private(set) var session: SessionRecord?
    private(set) var snapshot: HikeSnapshot?
    private(set) var paceProfile: PaceProfile = .generic
    private(set) var lastAlert: HikeAlert?
    var isScreenActive = true

    private var fixLog: FixLog?
    private var timer: Timer?
    private static let activePlanKey = "activePlanID"

    init(context: ModelContext) {
        self.context = context
        // LLM を呼ぶたびに、シリーズ共有の利用の記録へ書く（私のAPI が使用額を集計する）
        LLMUsageSink.sink = { u in
            SeriesUsageLog.append(SeriesUsage(at: Date(), app: "私の山", model: u.model, input: u.input,
                                              cacheRead: u.cacheRead, cacheWrite: u.cacheWrite, output: u.output))
        }
        location.onFix = { [weak self] fix in self?.handle(fix) }
        rebuildPaceProfile()
        restore()
        // デモの計画は使わないので消す（画面確認用の起動引数 -loadDemo のときだけ読み込む）
        if ProcessInfo.processInfo.arguments.contains("-loadDemo") {
            if plan == nil { loadDemo() }
        } else {
            for r in plans where r.isDemo { delete(r) }
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-replayDemo") {
            debugReplayDemo()
            // -replayFinish：再生した記録を終了して、過去の登山に入れる
            // （地図・標高を保存してから終える）
            if ProcessInfo.processInfo.arguments.contains("-replayFinish") {
                Task {
                    if let r = planRecord, let p = plan {
                        await OfflinePack.prepare(record: r, plan: p, tiles: tiles, http: URLSessionHTTPClient()) { _ in }
                    }
                    finishHike()
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-routeTest") { Task { await debugRouteTest() } }
        #endif
        startTimer()
    }

    // MARK: 計画

    var plans: [PlanRecord] {
        (try? context.fetch(FetchDescriptor<PlanRecord>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]))) ?? []
    }

    var isHiking: Bool { session?.isActive == true }

    func save(plan: HikePlanData) throws -> PlanRecord {
        if let existing = plans.first(where: { $0.id == plan.id }) {
            try existing.update(plan)
            try context.save()
            SeriesLog.event("plan.saved", ["new": false, "distM": .num(plan.route.totalDistance)])
            if self.plan?.id == plan.id { activate(existing) }
            return existing
        }
        let r = try PlanRecord(plan: plan)
        context.insert(r)
        try context.save()
        SeriesLog.event("plan.saved", ["new": true, "distM": .num(plan.route.totalDistance)])
        return r
    }

    func activate(_ record: PlanRecord) {
        guard !isHiking || session?.planID == record.id, let p = record.plan else { return }
        plan = p
        planRecord = record
        engine = HikeEngine(plan: p, paceProfile: paceProfile)
        UserDefaults.standard.set(record.id.uuidString, forKey: Self.activePlanKey)
        refresh()
    }

    func delete(_ record: PlanRecord) {
        guard session?.planID != record.id || !isHiking else { return }
        if plan?.id == record.id {
            plan = nil; engine = nil; snapshot = nil; planRecord = nil
            UserDefaults.standard.removeObject(forKey: Self.activePlanKey)
        }
        context.delete(record)
        saveContext("plan.delete")
        SeriesLog.event("plan.deleted")
        pruneTiles()
    }

    /// 残っている計画で使わない地図・標高タイルを消す
    func pruneTiles() {
        let routes = plans.compactMap { $0.plan?.route }
        let store = tiles
        Task.detached(priority: .utility) {
            var keep = Set<String>()
            for r in routes { keep.formUnion(OfflinePlanFiles.tiles(for: r, store: store)) }
            store.removeAll(except: keep)
        }
    }

    func loadDemo() {
        var demo = DemoData.plan()
        #if DEBUG
        // 画面確認用（起動引数 -noTransport）：交通機関を登録していない山行
        if ProcessInfo.processInfo.arguments.contains("-noTransport") { demo.transportStops = [] }
        #endif
        if let old = plans.first(where: { $0.isDemo }) { context.delete(old) }
        if let r = try? save(plan: demo) { activate(r) }
    }

    // MARK: 登山の開始・終了

    func startHike(at start: Date = Date(), startLocation: Bool = true) {
        guard let plan, !isHiking else { return }
        let s = SessionRecord(planID: plan.id, planTitle: plan.title, startedAt: start)
        let e = HikeEngine(plan: plan, paceProfile: paceProfile, hikeID: s.id)
        e.start(at: s.startedAt)
        s.predictedFinishAtStart = e.predict(progress: 0, now: s.startedAt).finish?.center
        context.insert(s)
        saveContext("hike.start")
        SeriesLog.event("hike.start", ["plannedDistM": .num(plan.route.totalDistance), "transportStops": .int(plan.transportStops.count),
                                       "plannedRests": .int(plan.plannedRests.count), "junctions": .int(plan.junctions.count),
                                       "learnedHikes": .int(paceProfile.hikeCount)])
        session = s
        engine = e
        fixLog = FixLog(fileName: s.fixesFile)
        Task {
            if notifications.authorized != true { await notifications.requestPermission() }
        }
        if startLocation { location.start() }
        refresh()
    }

    #if DEBUG
    /// 動作確認用（起動引数 -routeTest）：端末内の BRouter で高尾山口→琵琶滝→高尾山を探索し、結果をログに出す
    func debugRouteTest() async {
        print("[routeTest] before rssMB=\(Self.residentMB())")
        let store = SegmentStore.makeDefault()
        let engine = OnDeviceBRouterEngine(segments: store) { print("[routeTest] \($0)") }
        let pts = [Coordinate(latitude: 35.6325, longitude: 139.2700), Coordinate(latitude: 35.6289, longitude: 139.2587),
                   Coordinate(latitude: 35.6251, longitude: 139.2436)]
        for i in 1...10 {
            let t0 = Date()
            do {
                let r = try await engine.route(through: pts)
                print("[routeTest] run \(i) OK length=\(r.trackLength ?? -1) points=\(r.route.points.count) network=\(r.network?.count ?? -1) ms=\(Int(-t0.timeIntervalSinceNow * 1000)) rssMB=\(Self.residentMB())")
            } catch {
                print("[routeTest] run \(i) ERROR \(error.localizedDescription)")
            }
        }
        print("[routeTest] segments=\(store.installed().map { "\($0.name) \($0.bytes / 1_048_576)MB" })")
    }

    static func residentMB() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Int(info.resident_size / 1_048_576) : -1
    }

    /// 画面確認用（起動引数 -replayDemo）：デモ計画で110分前に出発し、合成した位置を現在まで流す。実際の測位は使わない
    func debugReplayDemo() {
        guard plan?.isDemo == true else { return }
        // 前の記録が続いていれば終わらせてから再生する（前の記録に混ざらないように）
        if isHiking { finishHike() }
        guard let plan else { return }
        let now = Date()
        let start = now.addingTimeInterval(-110 * 60)
        startHike(at: start, startLocation: false)
        let speed = 3300.0 / (110 * 60)
        // -replayMid：ルートの途中（1.5km地点）から記録を始めた場合
        let offset = ProcessInfo.processInfo.arguments.contains("-replayMid") ? 1500.0 : 0
        var t = 0.0
        while t <= 110 * 60 {
            let d = offset + t * speed
            guard let c = plan.route.coordinate(at: d) else { break }
            handle(LocationFix(coordinate: c, horizontalAccuracy: 8, timestamp: start.addingTimeInterval(t)))
            t += 20
        }
        refresh()
    }
    #endif

    /// 終了：位置取得を止め、実績から個人モデルを更新する
    func finishHike() {
        guard let s = session, let e = engine else { return }
        location.stop()
        let end = Date()
        let (result, errors) = e.finish(at: end)
        s.endedAt = end
        s.isActive = false
        s.actualFinish = result.progressTimeline.last(where: { $0.distance >= e.plan.route.totalDistance - 100 })?.time
        s.distanceWalked = result.progressTimeline.last?.distance ?? 0
        s.learnedObservations = result.observations.count
        do {
            context.insert(try LearningRecord(hikeID: s.id, date: s.startedAt, observations: result.observations, rest: result.rest, errors: errors))
        } catch { SeriesLog.error("hike.learning", error) }
        saveContext("hike.finish")
        SeriesLog.event("hike.finish", ["sec": .num(end.timeIntervalSince(s.startedAt)), "distM": .num(s.distanceWalked),
                                        "plannedDistM": .num(e.plan.route.totalDistance), "reached": .bool(s.actualFinish != nil),
                                        "observations": .int(result.observations.count), "fixes": .int(e.fixes.count)])
        fixLog?.close()
        fixLog = nil
        session = nil
        rebuildPaceProfile()
        if let r = planRecord { activate(r) }
    }

    var sessions: [SessionRecord] {
        (try? context.fetch(FetchDescriptor<SessionRecord>(sortBy: [SortDescriptor(\.startedAt, order: .reverse)]))) ?? []
    }

    /// 終了した登山の記録（測位ログと、その時の計画）。計画が削除されていれば plan は nil
    func recordData(for s: SessionRecord) -> (fixes: [LocationFix], plan: HikePlanData?) {
        let fixes = FixLog(fileName: s.fixesFile).readAll()
        let planID = s.planID
        let rec = try? context.fetch(FetchDescriptor<PlanRecord>(predicate: #Predicate { $0.id == planID })).first
        return (fixes, rec?.plan)
    }

    /// 端末内に保存したDEMから標高を求める（通信しない）
    nonisolated static func demElevation(_ tiles: TileStore) -> @Sendable (Coordinate) -> Double? {
        { c in
            GSIDEM.sample(c, layer: .dem5a) { tiles.demGrid(.dem5a, $0) } ?? GSIDEM.sample(c, layer: .dem10b) { tiles.demGrid(.dem10b, $0) }
        }
    }

    /// 過去の実績から個人モデルを作る。未来の実績は使わない（現在時刻より前の記録のみ）
    func rebuildPaceProfile() {
        let records = (try? context.fetch(FetchDescriptor<LearningRecord>())) ?? []
        paceProfile = PaceProfile.build(observations: records.flatMap(\.decodedObservations),
                                        rests: records.compactMap(\.decodedRest),
                                        errors: records.flatMap(\.decodedErrors), before: Date())
    }

    // MARK: 測位

    private func handle(_ fix: LocationFix) {
        guard isHiking, let e = engine else { return }
        fixLog?.append(fix)
        let alerts = e.ingest(fix)
        for a in alerts {
            SeriesLog.event("alert", ["kind": .tag(a.logKind)])
            lastAlert = a
            notifications.post(a, settings: settings)
        }
        applyPolicy()
        if isScreenActive { refresh() }
    }

    private func applyPolicy() {
        guard let e = engine else { return }
        let snap = snapshot
        let recent = e.fixes.suffix(5)
        var speed: Double?
        if let a = recent.first, let b = recent.last, b.timestamp > a.timestamp {
            speed = Geo.distance(a.coordinate, b.coordinate) / b.timestamp.timeIntervalSince(a.timestamp)
        }
        let ctx = LocationPolicy.Context(isScreenActive: isScreenActive, recentSpeed: speed, stationarySeconds: e.stationarySeconds,
                                         distanceToNextJunction: snap?.nextJunction?.distanceAhead, deviation: e.deviation.state,
                                         isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled, lastAccuracy: e.fixes.last?.horizontalAccuracy)
        location.apply(LocationPolicy.decide(ctx))
    }

    func refresh() {
        guard let e = engine else { snapshot = nil; return }
        snapshot = e.snapshot(now: Date())
    }

    private func startTimer() {
        // 画面表示中のみ30秒ごとに表示を更新（測位がなくても時刻・測位途絶を反映）
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isHiking, let e = self.engine {
                    for a in e.tick(now: Date()) {
                        SeriesLog.event("alert", ["kind": .tag(a.logKind)])
                        self.lastAlert = a; self.notifications.post(a, settings: self.settings)
                    }
                }
                if self.isScreenActive { self.refresh() }
            }
        }
    }

    func setScreenActive(_ active: Bool) {
        isScreenActive = active
        if active { refresh() }
        if isHiking { applyPolicy() }
    }

    /// 保存。失敗しても動きは変えず、ログに残す
    private func saveContext(_ place: String) {
        do { try context.save() } catch { SeriesLog.error(place, error) }
    }

    // MARK: 再起動時の復元

    private func restore() {
        if let active = sessions.first(where: \.isActive), let record = plans.first(where: { $0.id == active.planID }), let p = record.plan {
            plan = p
            planRecord = record
            let e = HikeEngine(plan: p, paceProfile: paceProfile, hikeID: active.id)
            let log = FixLog(fileName: active.fixesFile)
            let fixes = log.readAll()
            e.restore(fixes: fixes, startedAt: active.startedAt)
            SeriesLog.event("hike.restore", ["fixes": .int(fixes.count), "sec": .num(Date().timeIntervalSince(active.startedAt))])
            engine = e
            session = active
            fixLog = log
            location.start()
            refresh()
            return
        }
        if let id = UserDefaults.standard.string(forKey: Self.activePlanKey).flatMap(UUID.init),
           let record = plans.first(where: { $0.id == id }) {
            activate(record)
        }
    }
}

extension HikeAlert {
    /// 利用状況ログの種類（地名・文言は入れない）
    var logKind: String {
        switch self {
        case .offRoute: "offRoute"
        case .backOnRoute: "backOnRoute"
        case .approachingJunction: "junction"
        case .lastServiceRisk: "lastService"
        case .daylightRisk: "daylight"
        case .signalLost: "signalLost"
        }
    }
}
