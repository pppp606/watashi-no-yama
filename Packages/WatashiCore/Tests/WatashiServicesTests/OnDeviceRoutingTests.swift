import Foundation
import Testing
@testable import WatashiCore
@testable import WatashiServices

@Suite("端末内の経路探索")
struct OnDeviceRoutingTests {
    @Test("必要な地図データの判定")
    func required() {
        let takao = [Coordinate(latitude: 35.6325, longitude: 139.27), Coordinate(latitude: 35.6251, longitude: 139.2436)]
        #expect(OnDeviceBRouterEngine.requiredSegments(for: takao) == ["E135_N35.rd5"])
        // 丹沢の南端（北緯35度付近）は二つにまたがる
        let south = [Coordinate(latitude: 35.05, longitude: 139.1), Coordinate(latitude: 35.2, longitude: 139.1)]
        #expect(OnDeviceBRouterEngine.requiredSegments(for: south) == ["E135_N30.rd5", "E135_N35.rd5"])
    }

    @Test("保存済みで新しければ取得しない")
    func noDownloadWhenFresh() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = SegmentStore(directory: dir, baseURL: URL(string: "https://invalid.invalid/")!)
        try Data([1, 2, 3]).write(to: dir.appendingPathComponent("E135_N35.rd5"))
        try await store.ensure(["E135_N35.rd5"]) // 通信すれば失敗するはず
        #expect(store.info("E135_N35.rd5")?.bytes == 3)
        // 古くても、取り直せなければ保存済みを使う
        try await store.ensure(["E135_N35.rd5"], now: Date().addingTimeInterval(60 * 86_400))
        // 無くて取得もできなければエラー
        await #expect(throws: ServiceError.self) { try await store.ensure(["E140_N40.rd5"]) }
    }

    @Test("エラーの説明")
    func explain() {
        #expect(OnDeviceBRouterEngine.explain("from-position not mapped in existing datafile").contains("道が見つかりません"))
        #expect(OnDeviceBRouterEngine.explain("no track found at pass=0").contains("経路が見つかりません"))
    }

    /// 実際の地図データで探索する（WATASHI_BROUTER_SEGMENTS に E135_N35.rd5 があるとき）
    @Test("高尾山を端末内で探索", .enabled(if: ProcessInfo.processInfo.environment["WATASHI_BROUTER_SEGMENTS"] != nil))
    func takao() async throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["WATASHI_BROUTER_SEGMENTS"]!)
        let engine = OnDeviceBRouterEngine(segments: SegmentStore(directory: dir, baseURL: URL(string: "https://invalid.invalid/")!))
        let r = try await engine.route(through: [
            Coordinate(latitude: 35.6325, longitude: 139.2700),
            Coordinate(latitude: 35.6289, longitude: 139.2587),
            Coordinate(latitude: 35.6251, longitude: 139.2436),
        ])
        #expect(abs(r.route.totalDistance - 3858) < 30)
        #expect(r.route.points.count > 200)
        #expect(r.route.provenance.source.contains("端末内"))
        #expect(!r.wayInfo.isEmpty)
        #expect(r.trackLength == 3858)
        // 経路上の分岐から延びる道が得られ、分岐を検出できる（通信なし）
        let ways = try #require(r.network)
        #expect(ways.count > 20)
        let junctions = JunctionDetector.detect(route: r.route, ways: ways,
                                                provenance: Provenance(source: "OpenStreetMap（BRouter 地図データ・端末内）", verification: .unverified))
        for j in junctions {
            let ins = JunctionGuidance.instruction(for: j, on: r.route)
            print("[junction] \(Int(j.routeDistance))m \(ins.headline) others=\(j.otherBranches.map { "\(Int($0.bearing))°\($0.name ?? "道")" })")
        }
        #expect(junctions.count >= 5)
        // 分岐は経路の範囲内にあり、同じ地点に重複しない
        #expect(junctions.allSatisfy { (0...r.route.totalDistance).contains($0.routeDistance) })
        let ds = junctions.map(\.routeDistance).sorted()
        #expect(zip(ds, ds.dropFirst()).allSatisfy { $1 - $0 > 5 })
    }
}
