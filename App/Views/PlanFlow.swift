import SeriesShared
import Foundation
import Observation
import WatashiCore
import WatashiServices

/// 計画作成の流れ：入力 → LLMで構造化 → 地名解決（要確認）→ ルート探索・検証 → プレビュー → 保存・オフライン取得
@MainActor
@Observable
final class PlanFlow {
    enum Stage: Equatable { case input, interpreting, resolving, routing, preview, saving }

    var text = ""
    var stage: Stage = .input
    var error: String?
    /// 完了の知らせ（再取得の結果など）
    var info: String?
    var intent: PlanIntent?
    var resolutions: [PlaceResolution] = []
    var draft: PlanDraft?
    /// 保存前に利用者が確認した問題
    var acknowledged = false
    var plannedStart: Date = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: Date().addingTimeInterval(86_400)) ?? Date()
    var restMinutes: [UUID: Int] = [:]
    var transportStops: [TransportStop] = []
    var editingPlanID: UUID?
    var offlineProgress: String?
    /// 経路探索の状況（地図データの取得・探索中）
    var routingStatus: String?

    let http = URLSessionHTTPClient()
    private var builder: PlanBuilder?
    private var chooser: PlaceChooser?
    /// LLM が候補を選んでいる最中
    var choosing = false

    func makeBuilder(tiles: TileStore) -> PlanBuilder {
        if let b = builder { return b }
        // 経路探索は端末内の BRouter（地図データは必要な範囲だけ初回に取得）
        let engine = OnDeviceBRouterEngine(segments: SegmentStore.makeDefault()) { [weak self] msg in
            Task { @MainActor in self?.routingStatus = msg }
        }
        let b = PlanBuilder(engine: engine, places: GSIPlaceSearch(http: http),
                            overpass: OverpassService(http: http), dem: DEMElevationService(store: tiles, http: http))
        builder = b
        return b
    }

    func reset() {
        stage = .input; error = nil; intent = nil; resolutions = []; draft = nil; chooser = nil
        acknowledged = false; restMinutes = [:]; transportStops = []; editingPlanID = nil; offlineProgress = nil
    }

    // MARK: 自然言語

    func interpret(model: AppModel) async {
        error = nil
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        stage = .interpreting
        let started = Date()
        do {
            let client = try LLMFactory.client(for: model.llmSettings.provider, secrets: model.secrets)
            let i = try await PlanInterpreter(client: client, model: model.llmSettings.currentModel).interpret(trimmed)
            SeriesLog.event("plan.interpreted", ["places": .int(i.via.count + 2), "sec": .num(Date().timeIntervalSince(started))])
            chooser = PlaceChooser(client: client, model: model.llmSettings.currentModel)
            intent = i
            if let d = PlanIntentValidator.startDate(intent: i) { plannedStart = d }
            stage = .resolving
            resolutions = await makeBuilder(tiles: model.tiles).resolve(i)
            SeriesLog.event("plan.resolved", ["places": .int(resolutions.count), "unresolved": .int(resolutions.filter { $0.selected == nil }.count),
                                              "sec": .num(Date().timeIntervalSince(started))])
            await suggest()
        } catch {
            SeriesLog.error("plan.interpret", error)
            self.error = error.localizedDescription
            stage = intent == nil ? .input : .resolving
        }
    }

    /// 地名の再検索（表記を変えて）。国土地理院で見つからなければ周辺を OSM で探す
    func research(_ id: String, query: String) async {
        guard let i = resolutions.firstIndex(where: { $0.id == id }), let b = builder else { return }
        let others = resolutions.filter { $0.id != id }.compactMap(\.selected?.coordinate)
        let r = await b.search(query, near: others)
        resolutions[i].candidates = r.candidates
        let same = r.candidates.filter { PlanBuilder.sameName($0.name, query) }
        resolutions[i].selected = same.count == 1 ? same[0] : nil
        resolutions[i].suggested = false
        resolutions[i].note = r.note
        await suggest()
    }

    /// 決まらない地点は LLM に候補を選ばせる（「推定」として表示し、地図で確認する）。
    /// 合う候補がなければ LLM が示した名称で一度だけ探し直す。失敗しても利用者が選べばよいので、エラーは表示しない
    func suggest(retry: Bool = true) async {
        guard let chooser, let b = builder, !choosing else { return }
        choosing = true
        defer { choosing = false }
        let choices: [PlaceChooser.Choice]
        do { choices = try await chooser.choose(text: text, resolutions: resolutions) } catch { SeriesLog.error("plan.choose", error); return }
        SeriesLog.event("plan.chosen", ["choices": .int(choices.count), "picked": .int(choices.filter { $0.candidate != nil }.count), "retry": .bool(retry)])
        var requery: [(String, String)] = []
        for c in choices where resolutions.indices.contains(c.place) && resolutions[c.place].selected == nil {
            if let ci = c.candidate {
                resolutions[c.place].selected = resolutions[c.place].candidates[ci]
                resolutions[c.place].suggested = true
            } else if retry, let q = c.betterQuery {
                requery.append((resolutions[c.place].id, q))
            }
        }
        for (id, q) in requery {
            guard let i = resolutions.firstIndex(where: { $0.id == id }) else { continue }
            let others = resolutions.filter { $0.id != id }.compactMap(\.selected?.coordinate)
            let r = await b.search(q, near: others)
            guard !r.candidates.isEmpty else { continue }
            resolutions[i].candidates = r.candidates + resolutions[i].candidates.filter { c in !r.candidates.contains { $0.id == c.id } }
        }
        if !requery.isEmpty {
            choosing = false
            await suggest(retry: false)
        }
    }

    /// 地点を追加する。下山口として追加すると、今までの終点は経由地になり、往復ではなくなる
    func addPlace(_ name: String, asEnd: Bool) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let b = builder else { return }
        let tag = String(UUID().uuidString.prefix(6))
        let others = resolutions.compactMap(\.selected?.coordinate)
        let r = await b.search(name, near: others)
        var new = PlaceResolution(place: .init(name: name, kind: .other), role: asEnd ? "end" : "via-\(tag)",
                                  candidates: r.candidates, selected: nil)
        new.note = r.note
        if asEnd {
            if let i = resolutions.lastIndex(where: { $0.role == "end" }) { resolutions[i].role = "via-end-\(tag)" }
            intent?.isRoundTrip = false
            resolutions.append(new)
        } else {
            let i = resolutions.lastIndex(where: { $0.role == "end" }) ?? resolutions.endIndex
            resolutions.insert(new, at: i)
        }
        // 前後の地点から自動で選べるなら選ぶ（無理なら利用者が候補から選ぶ）
        resolutions = PlanBuilder.prune(PlanBuilder.autoSelect(resolutions))
        if let i = resolutions.firstIndex(where: { $0.id == new.id }), resolutions[i].selected == nil {
            let same = resolutions[i].candidates.filter { PlanBuilder.sameName($0.name, name) }
            if same.count == 1 { resolutions[i].selected = same[0] }
        }
        await suggest()
    }

    func removeVia(_ id: String) {
        resolutions.removeAll { $0.id == id && $0.role.hasPrefix("via") }
    }

    var canRoute: Bool { !resolutions.isEmpty && resolutions.allSatisfy { $0.selected != nil } && resolutions.count >= 2 }

    func route(model: AppModel) async {
        error = nil
        stage = .routing
        routingStatus = nil
        defer { routingStatus = nil }
        let started = Date()
        do {
            let title = intent?.title ?? "登山計画"
            let d = try await makeBuilder(tiles: model.tiles).build(title: title, intent: intent, resolutions: resolutions)
            draft = d
            SeriesLog.event("plan.routed", ["distM": .num(d.route.totalDistance), "places": .int(resolutions.count), "junctions": .int(d.junctions.count),
                                            "issues": .int(d.issues.count), "blocking": .int(d.issues.filter(\.isBlocking).count),
                                            "sec": .num(Date().timeIntervalSince(started))])
            acknowledged = false
            stage = .preview
        } catch {
            SeriesLog.error("plan.route", error)
            self.error = error.localizedDescription
            stage = .resolving
        }
    }

    func reverseDraft() {
        guard var d = draft else { return }
        let total = d.route.totalDistance
        d.route = d.route.reversed()
        d.waypoints = d.waypoints.map { var w = $0; w.routeDistance = w.routeDistance.map { total - $0 }; return w }.sorted { ($0.routeDistance ?? 0) < ($1.routeDistance ?? 0) }
        // 分岐の他の道の方位は絶対方位なので、そのまま使える（進む向きは反転後のルートから再計算される）
        d.junctions = d.junctions.map { var j = $0; j.routeDistance = total - j.routeDistance; return j }.sorted { $0.routeDistance < $1.routeDistance }
        d.notes.append("逆向き")
        draft = d
    }

    var needsAcknowledgement: Bool {
        (draft?.issues.contains(where: \.isBlocking) ?? false)
    }

    // MARK: 保存

    func makePlan() -> HikePlanData? {
        guard let d = draft else { return nil }
        let rests = d.waypoints.compactMap { w -> PlannedRest? in
            guard let m = restMinutes[w.id], m > 0, let rd = w.routeDistance else { return nil }
            return PlannedRest(routeDistance: rd, minutes: Double(m), name: w.name)
        }
        var stops = transportStops
        for i in stops.indices where stops[i].routeDistance == nil { stops[i].routeDistance = d.route.totalDistance }
        return HikePlanData(id: editingPlanID ?? UUID(), title: d.title, plannedStart: plannedStart, sourceText: text.isEmpty ? nil : text,
                            route: d.route, waypoints: d.waypoints, junctions: d.junctions, pois: d.pois, transportStops: stops,
                            plannedRests: rests, acknowledgedIssues: d.issues.map(\.message))
    }

    /// 保存し、地図・標高をオフライン用に取得する
    func save(model: AppModel) async -> PlanRecord? {
        guard let plan = makePlan() else { return nil }
        stage = .saving
        do {
            let record = try model.save(plan: plan)
            await OfflinePack.prepare(record: record, plan: plan, tiles: model.tiles, http: http) { [weak self] msg in
                Task { @MainActor in self?.offlineProgress = msg }
            }
            do { try model.context.save() } catch { SeriesLog.error("plan.offlineSave", error) }
            model.activate(record)
            reset()
            return record
        } catch {
            SeriesLog.error("plan.save", error)
            self.error = error.localizedDescription
            stage = .preview
            return nil
        }
    }
}

/// 登山前のオフライン用データ取得（地理院タイル・標高タイル）
enum OfflinePack {
    @MainActor
    static func prepare(record: PlanRecord, plan: HikePlanData, tiles: TileStore, http: HTTPClient, progress: @escaping @Sendable (String) -> Void) async {
        let started = Date()
        let downloader = TileDownloader(store: tiles, http: http)
        let demTiles = DEMElevationService.tiles(for: plan.route, layer: .dem10b)
        do { _ = try await downloader.download(.dem10b, tiles: demTiles); record.offlineDEMReady = true } catch { SeriesLog.error("offline.dem", error) }
        let mapTiles = OfflineMapPlan.tiles(for: plan.route)
        record.offlineMapTilesTotal = mapTiles.count
        var result: TileDownloader.Progress?
        do {
            result = try await downloader.download(.gsiStd, tiles: mapTiles) { p in
                progress("地図を保存中 \(p.done)/\(p.total)")
            }
        } catch { SeriesLog.error("offline.map", error) }
        SeriesLog.event("offline.prepared", ["mapTiles": .int(mapTiles.count), "mapDone": .int(result?.done ?? 0), "mapFailed": .int(result?.failed ?? 0),
                                             "dem": .bool(record.offlineDEMReady), "sec": .num(Date().timeIntervalSince(started))])
        record.offlineMapTiles = (result?.done ?? 0) - (result?.failed ?? 0)
        record.offlinePreparedAt = Date()
        progress("保存しました")
    }
}
