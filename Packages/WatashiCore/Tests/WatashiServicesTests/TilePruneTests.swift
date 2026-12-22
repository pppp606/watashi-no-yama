import Foundation
import Testing
@testable import WatashiCore
@testable import WatashiServices

@Suite struct TilePruneTests {
    @Test func removesOnlyTilesNotKept() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tileprune-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TileStore(root: root)
        let a = TileID(z: 16, x: 1, y: 2), b = TileID(z: 16, x: 1, y: 3)
        try store.save(Data([1]), .gsiStd, a)
        try store.save(Data([1]), .gsiStd, b)
        try store.save(Data([1]), .dem10b, TileID(z: 14, x: 5, y: 6))
        let removed = store.removeAll(except: [TileStore.key(.gsiStd, a)])
        #expect(removed == 2)
        #expect(store.has(.gsiStd, a))
        #expect(!store.has(.gsiStd, b))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("dem_png").path))
    }

    @Test func planFilesIncludeZoom17AndDEM() {
        let route = Route(coordinates: [Coordinate(latitude: 35.64, longitude: 139.23), Coordinate(latitude: 35.63, longitude: 139.25)],
                          elevations: [nil, nil], provenance: Provenance(source: "test", verification: .unverified))
        let store = TileStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("tileprune-\(UUID().uuidString)"))
        let keys = OfflinePlanFiles.tiles(for: route, store: store)
        #expect(keys.contains { $0.hasPrefix("std/17/") })
        #expect(keys.contains { $0.hasPrefix("dem_png/") })
        // 標準地図が無い状態では淡色地図も残す
        #expect(keys.contains { $0.hasPrefix("pale/") })
    }
}
