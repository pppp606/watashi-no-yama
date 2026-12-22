import BRouterKitC
import Foundation

/// 端末内で動く BRouter（https://github.com/abrensch/brouter, MIT）。
/// Java 版を J2ObjC で Objective-C に変換したもので、探索結果は Java 版・公開サーバーと同じ GeoJSON。
public enum BRouterKit {
    public struct Failure: Error, CustomStringConvertible, Sendable {
        public let message: String
        public var description: String { message }
    }

    /// 同梱の評価ルール（hiking-mountain.brf と lookups.dat）があるフォルダ
    public static var profileDirectory: URL {
        Bundle.module.url(forResource: "Profiles", withExtension: nil)!
    }

    public static let defaultProfile = "hiking-mountain"

    private static let lock = NSLock()

    /// 経路を探索して GeoJSON を返す。重い処理なので呼び出し側で別スレッドから呼ぶこと。
    /// 内部は同時に一つしか動かない（直列化している）。
    /// - Parameters:
    ///   - segmentDirectory: 地図データ（*.rd5）のフォルダ
    ///   - points: 経由地を含む (経度, 緯度) の列。2点以上
    ///   - timeout: 探索の打ち切り時間（0 は無制限）
    public static func route(segmentDirectory: URL, points: [(longitude: Double, latitude: Double)],
                             profile: String = defaultProfile, timeout: TimeInterval = 60) throws -> String {
        try routeWithNetwork(segmentDirectory: segmentDirectory, points: points, profile: profile, timeout: timeout).geojson
    }

    /// 経路（GeoJSON）と、経路上の分岐から延びる道（JSON 配列。分岐の検出に使う）
    public static func routeWithNetwork(segmentDirectory: URL, points: [(longitude: Double, latitude: Double)],
                                        profile: String = defaultProfile, timeout: TimeInterval = 60) throws -> (geojson: String, network: String) {
        guard points.count >= 2 else { throw Failure(message: "地点が2つ以上必要です") }
        let lonlats = points.map { String(format: "%.6f,%.6f", $0.longitude, $0.latitude) }.joined(separator: "|")
        lock.lock()
        defer { lock.unlock() }
        let result: (String, String) = autoreleasepool {
            let r = BRouterKitRoute(segmentDirectory.path, profileDirectory.path, profile, lonlats, Int64(timeout * 1000))
            return (r, BRouterKitLastNetwork())
        }
        if result.0.hasPrefix("ERROR ") { throw Failure(message: String(result.0.dropFirst(6))) }
        return result
    }

    /// 地点の範囲を含む地図データ（5°×5°）のファイル名。例: E135_N35.rd5
    public static func segmentNames(longitudes: [Double], latitudes: [Double], marginDegrees: Double = 0.1) -> [String] {
        guard let minLon = longitudes.min(), let maxLon = longitudes.max(),
              let minLat = latitudes.min(), let maxLat = latitudes.max() else { return [] }
        func base(_ v: Double, offset: Double) -> Int { Int(((v + offset) / 5).rounded(.down)) * 5 - Int(offset) }
        var names: [String] = []
        var lon = base(minLon - marginDegrees, offset: 180)
        while Double(lon) <= maxLon + marginDegrees {
            var lat = base(minLat - marginDegrees, offset: 90)
            while Double(lat) <= maxLat + marginDegrees {
                names.append(String(format: "%@%d_%@%d.rd5", lon < 0 ? "W" : "E", abs(lon), lat < 0 ? "S" : "N", abs(lat)))
                lat += 5
            }
            lon += 5
        }
        return names
    }
}
