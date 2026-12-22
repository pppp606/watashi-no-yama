import BRouterKit
import Foundation
import Testing

@Suite("BRouterKit")
struct BRouterKitTests {
    @Test("地図データのファイル名")
    func segmentNames() {
        #expect(BRouterKit.segmentNames(longitudes: [139.2, 139.27], latitudes: [35.62, 35.65]) == ["E135_N35.rd5"])
        // 境界（北緯35度）をまたぐと二つ
        #expect(BRouterKit.segmentNames(longitudes: [139.16], latitudes: [34.98, 35.2]) == ["E135_N30.rd5", "E135_N35.rd5"])
        #expect(BRouterKit.segmentNames(longitudes: [-0.1], latitudes: [51.5], marginDegrees: 0) == ["W5_N50.rd5"])
    }

    @Test("評価ルールを同梱している")
    func profiles() {
        let dir = BRouterKit.profileDirectory
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("hiking-mountain.brf").path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("lookups.dat").path))
    }

    @Test("地点が足りなければエラー")
    func needsTwoPoints() {
        #expect(throws: BRouterKit.Failure.self) {
            try BRouterKit.route(segmentDirectory: URL(fileURLWithPath: "/nonexistent"), points: [(139.2, 35.6)])
        }
    }

    @Test("地図データがなければエラー（落ちない）")
    func missingSegments() {
        #expect(throws: BRouterKit.Failure.self) {
            try BRouterKit.route(segmentDirectory: URL(fileURLWithPath: NSTemporaryDirectory()), points: [(139.27, 35.6325), (139.2436, 35.6251)])
        }
    }

    /// Java 版の出力（scripts/verify-brouterkit.sh が作る）と完全一致することを確認する。
    /// WATASHI_BROUTER_SEGMENTS（*.rd5 のフォルダ）と WATASHI_BROUTER_GOLDEN（<名前>.lonlats / <名前>.json）が必要
    @Test("Java 版と同じ結果", .enabled(if: ProcessInfo.processInfo.environment["WATASHI_BROUTER_GOLDEN"] != nil))
    func matchesJava() throws {
        let env = ProcessInfo.processInfo.environment
        let segments = URL(fileURLWithPath: env["WATASHI_BROUTER_SEGMENTS"]!)
        let golden = URL(fileURLWithPath: env["WATASHI_BROUTER_GOLDEN"]!)
        let names = try FileManager.default.contentsOfDirectory(atPath: golden.path).filter { $0.hasSuffix(".lonlats") }
        #expect(!names.isEmpty)
        for name in names {
            let base = golden.appendingPathComponent(String(name.dropLast(8)))
            let ll = try String(contentsOf: base.appendingPathExtension("lonlats"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: "|").map { $0.split(separator: ",").map { Double($0)! } }
            let expected = try String(contentsOf: base.appendingPathExtension("json"), encoding: .utf8)
            let actual = try BRouterKit.routeWithNetwork(segmentDirectory: segments, points: ll.map { ($0[0], $0[1]) })
            #expect(actual.geojson == expected, "\(name) が Java 版と一致しない")
            // 分岐から延びる道（Java 版が出力した場合のみ）
            let netURL = base.appendingPathExtension("network")
            if let net = try? String(contentsOf: netURL, encoding: .utf8) {
                #expect(actual.network == net.trimmingCharacters(in: .whitespacesAndNewlines), "\(name) の分岐の道が Java 版と一致しない")
                #expect(actual.network.count > 100)
            }
        }
    }
}
