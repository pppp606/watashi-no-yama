import Foundation

/// GPS状態の表示用
public enum GPSStatus: Hashable, Sendable {
    case noFix
    case good(accuracy: Double, at: Date)
    case poor(accuracy: Double, at: Date)
    case stale(lastFix: Date, accuracy: Double?)

    public var label: String {
        switch self {
        case .noFix: "測位待ち"
        case .good: "測位良好"
        case .poor(let a, _): "測位精度低下（±\(Int(a))m）"
        case .stale(let t, _): "最終測位 \(HikeFormat.clock(t))"
        }
    }
    public var isReliable: Bool { if case .good = self { true } else { false } }
}

public enum HikeAlert: Hashable, Sendable {
    case offRoute(distance: Double)
    case backOnRoute
    case approachingJunction(name: String?, instruction: String, distance: Double)
    case lastServiceRisk(String)
    case daylightRisk(String)
    case signalLost(Date)

    public var title: String {
        switch self {
        case .offRoute: "予定ルートから離れています"
        case .backOnRoute: "予定ルートに戻りました"
        case .approachingJunction: "分岐が近づいています"
        case .lastServiceRisk: "帰りの交通機関"
        case .daylightRisk: "日没"
        case .signalLost: "測位できていません"
        }
    }

    public var body: String {
        switch self {
        case .offRoute(let d): "ルートから約\(Int(d))m。現在地と道標を確認してください。"
        case .backOnRoute: "予定ルート上に戻りました。"
        case .approachingJunction(let n, let i, let d): "\(Int(d))m先\(n.map { "（\($0)）" } ?? "")：\(i)"
        case .lastServiceRisk(let s), .daylightRisk(let s): s
        case .signalLost(let t): "最後の測位は\(HikeFormat.clock(t))です。現在地を確認できません。"
        }
    }
}

/// 登山中の画面に表示する状態一式
public struct HikeSnapshot: Sendable {
    public var now: Date
    public var progress: Double?
    public var remainingDistance: Double?
    public var prediction: ETAPrediction?
    public var remainingClimbs: RemainingClimbs?
    /// 次の登りのおおよその所要時間（秒）
    public var nextClimbSeconds: Double?
    public var nextJunction: UpcomingJunction?
    public var nextJunctionETA: ETAEstimate?
    public var restCandidates: [(candidate: RestCandidate, eta: ETAEstimate?)]
    public var transport: [TransportPlanEvaluation]
    /// 予想下山と日没（終点の位置で計算）
    public var daylight: DaylightStatus?
    public var deviation: DeviationState
    public var gps: GPSStatus
    public var lateralDistance: Double?
    public var isAmbiguousPosition: Bool
    /// 通過済みの実績（距離, 時刻）
    public var passedTimeline: [(distance: Double, time: Date)]
    public var elevationQuality: ElevationProfile.Quality
    public var paceConfidence: ModelConfidence
}

/// 登山中の計算をまとめる純粋なエンジン（UI・CoreLocation 非依存）。GPSログの再生テストに使う。
public final class HikeEngine: @unchecked Sendable {
    public let plan: HikePlanData
    public let analysis: PlanAnalysis
    public let paceProfile: PaceProfile
    public let hikeID: UUID
    private let matcher: RouteMatcher

    public private(set) var fixes: [LocationFix] = []
    public private(set) var lastMatch: RouteMatch?
    public private(set) var deviation = DeviationDetector()
    public private(set) var startedAt: Date?
    public private(set) var sessionPace: SessionPace = .none
    public private(set) var predictionLog: [(madeAt: Date, progress: Double, finish: Date)] = []
    private var notifiedJunctions = Set<UUID>()
    private var lastSessionUpdate: Date?
    private var lastTransportWarning: String?
    private var stationarySince: Date?
    private var lastTransportCheck: Date?
    /// 通過済みの実績（単調増加）。測位ごとに差分更新する
    public private(set) var progressTimeline: [(distance: Double, time: Date)] = []

    public var junctionNotifyDistance: Double = 120

    public init(plan: HikePlanData, paceProfile: PaceProfile, hikeID: UUID = UUID(), analysis: PlanAnalysis? = nil) {
        self.plan = plan
        self.analysis = analysis ?? PlanAnalysis(plan: plan)
        self.paceProfile = paceProfile
        self.hikeID = hikeID
        self.matcher = RouteMatcher(route: plan.route)
    }

    /// 記録を再開する（アプリ再起動時）
    public func restore(fixes saved: [LocationFix], startedAt: Date) {
        self.startedAt = startedAt
        for f in saved.sorted(by: { $0.timestamp < $1.timestamp }) { _ = ingest(f, notify: false) }
    }

    public func start(at date: Date) { startedAt = date }

    /// 測位を取り込み、通知すべきイベントを返す
    @discardableResult
    public func ingest(_ fix: LocationFix, notify: Bool = true) -> [HikeAlert] {
        guard fix.isUsable else { return [] }
        if startedAt == nil { startedAt = fix.timestamp }
        if let last = fixes.last, Geo.distance(last.coordinate, fix.coordinate) < 15 {
            if stationarySince == nil { stationarySince = last.timestamp }
        } else {
            stationarySince = nil
        }
        fixes.append(fix)
        var alerts: [HikeAlert] = []
        // 精度が非常に悪い測位は進行距離の更新に使わない
        if fix.horizontalAccuracy <= 100 {
            let m = matcher.match(fix, previous: lastMatch)
            if fix.horizontalAccuracy <= deviation.options.maxUsableAccuracy { lastMatch = m }
            if fix.horizontalAccuracy <= 30, m.lateralDistance <= 40, m.progress > (progressTimeline.last?.distance ?? -1) {
                progressTimeline.append((m.progress, fix.timestamp))
            }
            switch deviation.update(match: m, accuracy: fix.horizontalAccuracy) {
            case .leftRoute(let d): alerts.append(.offRoute(distance: d))
            case .returnedToRoute: alerts.append(.backOnRoute)
            default: break
            }
        } else {
            _ = deviation.update(match: RouteMatch(progress: lastMatch?.progress ?? 0, lateralDistance: 0, segmentIndex: 0,
                                                   projected: fix.coordinate, timestamp: fix.timestamp, isAmbiguous: true),
                                 accuracy: fix.horizontalAccuracy)
        }
        // 当日ペースの更新（5分ごと）
        if lastSessionUpdate.map({ fix.timestamp.timeIntervalSince($0) >= 300 }) ?? true {
            lastSessionUpdate = fix.timestamp
            let result = TrackAnalyzer.analyze(route: plan.route, segments: analysis.segments, fixes: fixes, hikeID: hikeID)
            sessionPace = SessionPace.compute(observations: result.observations, profile: paceProfile, now: fix.timestamp)
            if let p = lastMatch?.progress {
                let pred = predict(progress: p, now: fix.timestamp)
                if let f = pred.finish { predictionLog.append((fix.timestamp, p, f.center)) }
            }
        }
        guard notify else { return [] }
        // 分岐接近
        if let p = lastMatch?.progress, !deviation.state.isOffRoute,
           let next = UpcomingJunction.next(after: p, junctions: plan.junctions, route: plan.route),
           next.distanceAhead <= junctionNotifyDistance, !notifiedJunctions.contains(next.junction.id) {
            notifiedJunctions.insert(next.junction.id)
            alerts.append(.approachingJunction(name: next.junction.name, instruction: next.instruction.headline, distance: next.distanceAhead))
        }
        // 最終便・日没の警告（2分ごとに確認し、状態が悪くなったときだけ通知）
        guard lastTransportCheck.map({ fix.timestamp.timeIntervalSince($0) >= 120 }) ?? true else { return alerts }
        lastTransportCheck = fix.timestamp
        let snap = snapshot(now: fix.timestamp)
        let warning = snap.transport.compactMap(\.lastServiceWarning).first
        if warning != lastTransportWarning {
            lastTransportWarning = warning
            if let w = warning { alerts.append(.lastServiceRisk(w)) }
        }
        let level = snap.daylight?.level
        if let level, level != .ample, level != lastDaylightLevel, let w = snap.daylight?.warning,
           Self.severity(level) > Self.severity(lastDaylightLevel) {
            alerts.append(.daylightRisk(w))
        }
        lastDaylightLevel = level
        return alerts
    }

    /// 測位がない状態の確認（タイマー等から）
    private var lastDaylightLevel: DaylightStatus.Level?
    static func severity(_ l: DaylightStatus.Level?) -> Int {
        switch l { case .none, .ample?: 0; case .tight?: 1; case .afterSunset?: 2; case .afterDusk?: 3 }
    }

    public func tick(now: Date) -> [HikeAlert] {
        if case .signalLost(let t) = deviation.checkTimeout(now: now) { return [.signalLost(t)] }
        return []
    }

    public var stationarySeconds: TimeInterval {
        guard let s = stationarySince, let l = fixes.last else { return 0 }
        return l.timestamp.timeIntervalSince(s)
    }

    public func predict(progress: Double, now: Date) -> ETAPrediction {
        let elapsed = startedAt.map { now.timeIntervalSince($0) / 3600 } ?? 0
        let notStarted = fixes.isEmpty
        return ETAPredictor.predict(ETAPredictor.Input(
            segments: analysis.segments, profile: paceProfile, progress: progress, now: now, elapsedHours: max(0, elapsed),
            session: sessionPace, plannedRests: plan.plannedRests,
            plannedStart: notStarted ? plan.plannedStart : nil))
    }

    public func gpsStatus(now: Date) -> GPSStatus {
        guard let f = fixes.last else { return .noFix }
        if now.timeIntervalSince(f.timestamp) > deviation.options.lostAfter { return .stale(lastFix: f.timestamp, accuracy: f.horizontalAccuracy) }
        return f.horizontalAccuracy <= 30 ? .good(accuracy: f.horizontalAccuracy, at: f.timestamp) : .poor(accuracy: f.horizontalAccuracy, at: f.timestamp)
    }

    public func snapshot(now: Date) -> HikeSnapshot {
        let gps = gpsStatus(now: now)
        // 未出発（測位なし）は始点からの計画として表示
        let progress = lastMatch?.progress ?? (fixes.isEmpty ? 0 : nil)
        var pred: ETAPrediction?
        var climbs: RemainingClimbs?
        var nextJ: UpcomingJunction?
        var nextJETA: ETAEstimate?
        var rests: [(RestCandidate, ETAEstimate?)] = []
        var nextClimbSeconds: Double?
        if let p = progress {
            let pr = predict(progress: p, now: now)
            pred = pr
            if analysis.profile.quality != .unavailable {
                let rc = RemainingClimbs(climbs: analysis.climbs, profile: analysis.profile, at: p)
                climbs = rc
                if let n = rc.next {
                    let start = p + n.distanceToStart
                    if let a = pr.estimate(atDistance: start), let b = pr.estimate(atDistance: n.climb.endDistance) {
                        nextClimbSeconds = b.center.timeIntervalSince(a.center)
                    }
                }
            }
            nextJ = UpcomingJunction.next(after: p, junctions: plan.junctions, route: plan.route)
            nextJETA = nextJ.flatMap { pr.estimate(atDistance: $0.junction.routeDistance) }
            rests = analysis.restCandidates.filter { $0.routeDistance > p + 20 }.prefix(3).map { ($0, pr.estimate(atDistance: $0.routeDistance)) }
        }
        let date = plan.plannedStart ?? startedAt ?? now
        let transport = plan.transportStops.map { stop in
            let d = stop.routeDistance ?? plan.route.totalDistance
            // 測位不良や逸脱中でも予測は出すが、到着予測が得られなければ不明とする
            let arrival = pred?.estimate(atDistance: min(d, plan.route.totalDistance))
            return TransportEvaluator.evaluate(stop: stop, date: date, now: now, arrivalAtRoutePoint: arrival)
        }
        let timeline = progressTimeline
        let daylight = pred?.finish.flatMap { f in plan.route.points.last.flatMap { DaylightStatus.evaluate(finish: f, end: $0.coordinate) } }
        return HikeSnapshot(now: now, progress: progress, remainingDistance: progress.map { max(0, plan.route.totalDistance - $0) },
                            prediction: pred, remainingClimbs: climbs, nextClimbSeconds: nextClimbSeconds,
                            nextJunction: nextJ, nextJunctionETA: nextJETA, restCandidates: rests.map { ($0.0, $0.1) },
                            transport: transport, daylight: daylight, deviation: deviation.state, gps: gps,
                            lateralDistance: lastMatch?.lateralDistance, isAmbiguousPosition: lastMatch?.isAmbiguous ?? false,
                            passedTimeline: timeline, elevationQuality: analysis.profile.quality, paceConfidence: paceProfile.confidence)
    }

    /// 登山終了時：学習用の実績と予測誤差を返す
    public func finish(at end: Date) -> (result: TrackAnalyzer.Result, errors: [PredictionErrorRecord]) {
        let result = TrackAnalyzer.analyze(route: plan.route, segments: analysis.segments, fixes: fixes, hikeID: hikeID)
        var errors: [PredictionErrorRecord] = []
        // 終点に到達した時刻（ルート終端付近）
        if let arrival = result.progressTimeline.last(where: { $0.distance >= plan.route.totalDistance - 100 })?.time {
            for p in predictionLog where p.madeAt < arrival {
                errors.append(PredictionErrorRecord(hikeID: hikeID, madeAt: p.madeAt, progress: p.progress, predictedArrival: p.finish, actualArrival: arrival))
            }
        }
        return (result, errors)
    }
}

public enum HikeFormat {
    static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.timeZone = TimeZone(identifier: "Asia/Tokyo")
        f.dateFormat = "H:mm"
        return f
    }()

    public static func clock(_ d: Date) -> String { clockFormatter.string(from: d) }

    public static func duration(_ seconds: Double) -> String {
        let m = max(0, Int((seconds / 60).rounded()))
        if m < 60 { return "\(m)分" }
        return m % 60 == 0 ? "\(m / 60)時間" : "\(m / 60)時間\(m % 60)分"
    }

    public static func distance(_ meters: Double) -> String {
        meters < 1000 ? "\(Int((meters / 10).rounded()) * 10)m" : String(format: "%.1fkm", meters / 1000)
    }

    public static func minutes(_ m: Double) -> String {
        let v = Int(m.rounded())
        return v < 0 ? "−\(-v)分" : "\(v)分"
    }
}
