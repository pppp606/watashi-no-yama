import Foundation
import SwiftData
import WatashiCore

/// 保存済みの登山計画（本体は HikePlanData の JSON）
@Model
final class PlanRecord {
    @Attribute(.unique) var id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var plannedStart: Date?
    var isDemo: Bool
    var payload: Data
    /// オフライン用データの取得状況
    var offlineMapTiles: Int
    var offlineMapTilesTotal: Int
    var offlineDEMReady: Bool
    var offlinePreparedAt: Date?

    init(plan: HikePlanData) throws {
        id = plan.id
        title = plan.title
        createdAt = plan.createdAt
        updatedAt = Date()
        plannedStart = plan.plannedStart
        isDemo = plan.isDemo
        payload = try JSONEncoder.app.encode(plan)
        offlineMapTiles = 0
        offlineMapTilesTotal = 0
        offlineDEMReady = false
    }

    var plan: HikePlanData? { try? JSONDecoder.app.decode(HikePlanData.self, from: payload) }

    func update(_ plan: HikePlanData) throws {
        payload = try JSONEncoder.app.encode(plan)
        title = plan.title
        plannedStart = plan.plannedStart
        updatedAt = Date()
    }
}

/// 登山の記録（測位は JSON Lines ファイルに追記し、ここでは要約を持つ）
@Model
final class SessionRecord {
    @Attribute(.unique) var id: UUID
    var planID: UUID
    var planTitle: String
    var startedAt: Date
    var endedAt: Date?
    var fixesFile: String
    var distanceWalked: Double
    /// 開始時の下山予測（中心）
    var predictedFinishAtStart: Date?
    var actualFinish: Date?
    var learnedObservations: Int
    var isActive: Bool

    init(id: UUID = UUID(), planID: UUID, planTitle: String, startedAt: Date) {
        self.id = id
        self.planID = planID
        self.planTitle = planTitle
        self.startedAt = startedAt
        fixesFile = "session-\(id.uuidString).jsonl"
        distanceWalked = 0
        learnedObservations = 0
        isActive = true
    }
}

/// 個人歩行モデルの学習データ（1回の登山ごと）
@Model
final class LearningRecord {
    @Attribute(.unique) var hikeID: UUID
    var date: Date
    var observations: Data
    var rest: Data?
    var errors: Data

    init(hikeID: UUID, date: Date, observations: [PaceObservation], rest: RestObservation?, errors: [PredictionErrorRecord]) throws {
        self.hikeID = hikeID
        self.date = date
        self.observations = try JSONEncoder.app.encode(observations)
        self.rest = try rest.map { try JSONEncoder.app.encode($0) }
        self.errors = try JSONEncoder.app.encode(errors)
    }

    var decodedObservations: [PaceObservation] { (try? JSONDecoder.app.decode([PaceObservation].self, from: observations)) ?? [] }
    var decodedRest: RestObservation? { rest.flatMap { try? JSONDecoder.app.decode(RestObservation.self, from: $0) } }
    var decodedErrors: [PredictionErrorRecord] { (try? JSONDecoder.app.decode([PredictionErrorRecord].self, from: errors)) ?? [] }
}

extension JSONEncoder {
    static let app: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
}

extension JSONDecoder {
    static let app: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

/// 測位ログ（追記型ファイル）。アプリが終了しても記録が残り、再起動時に再開できる
final class FixLog {
    let url: URL
    private var handle: FileHandle?

    static var directory: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    init(fileName: String) {
        url = Self.directory.appendingPathComponent(fileName)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        }
    }

    func append(_ fix: LocationFix) {
        guard var line = try? JSONEncoder.app.encode(fix) else { return }
        line.append(0x0A)
        if handle == nil { handle = try? FileHandle(forWritingTo: url) }
        guard let h = handle else { return }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: line)
    }

    func readAll() -> [LocationFix] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return data.split(separator: 0x0A).compactMap { try? JSONDecoder.app.decode(LocationFix.self, from: Data($0)) }
    }

    func close() {
        try? handle?.close()
        handle = nil
    }
}
