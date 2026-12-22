import Foundation
@testable import WatashiCore

enum TS {
    static let origin = Coordinate(latitude: 35.62, longitude: 139.24)
    static let proj = LocalProjection(origin: origin)
    static let t0 = Date(timeIntervalSince1970: 1_780_000_000) // 2026-05-28 頃

    static func c(_ x: Double, _ y: Double) -> Coordinate { proj.unproject(SIMD2(x, y)) }

    /// 平面上の折れ線（m）から、step 間隔に点を打ったルートを作る
    static func route(_ xy: [(Double, Double)], step: Double = 10, elevation: (Double) -> Double? = { _ in 500 }) -> Route {
        var coords: [Coordinate] = []
        for i in 0..<(xy.count - 1) {
            let a = SIMD2(xy[i].0, xy[i].1), b = SIMD2(xy[i + 1].0, xy[i + 1].1)
            let v = b - a
            let len = (v.x * v.x + v.y * v.y).squareRoot()
            let n = max(1, Int(len / step))
            for k in 0..<n { coords.append(proj.unproject(a + v * (Double(k) / Double(n)))) }
        }
        coords.append(c(xy.last!.0, xy.last!.1))
        var r = Route(coordinates: coords, elevations: coords.map { _ in nil }, provenance: .demo)
        for i in r.points.indices {
            r.points[i].elevation = elevation(r.points[i].distance)
            r.points[i].elevationSource = r.points[i].elevation == nil ? .missing : .gpx
        }
        return r
    }

    /// 決定的な疑似乱数
    struct RNG {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        mutating func gaussian() -> Double {
            let u1 = max(1e-12, next()), u2 = next()
            return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
        }
    }

    /// ルートに沿って一定速度で歩いたGPSログを作る
    static func walk(route: Route, speed: Double, interval: TimeInterval, start: Date = t0, noise: Double = 5, accuracy: Double = 8,
                     seed: UInt64 = 1, from: Double = 0, to: Double? = nil) -> [LocationFix] {
        var rng = RNG(state: seed)
        var out: [LocationFix] = []
        var d = from
        var t = start
        let end = to ?? route.totalDistance
        while d <= end {
            let c = route.coordinate(at: d)!
            let p = proj.project(c) + SIMD2(rng.gaussian() * noise, rng.gaussian() * noise)
            out.append(LocationFix(coordinate: proj.unproject(p), horizontalAccuracy: accuracy, timestamp: t,
                                   course: route.bearing(at: d), speed: speed))
            d += speed * interval
            t = t.addingTimeInterval(interval)
        }
        return out
    }
}
