import Foundation
import Testing
@testable import WatashiCore

@Suite("幾何計算")
struct GeoTests {
    @Test func distanceTokyoOsaka() {
        let tokyo = Coordinate(latitude: 35.6812, longitude: 139.7671)
        let osaka = Coordinate(latitude: 34.7025, longitude: 135.4959)
        #expect(abs(Geo.distance(tokyo, osaka) - 403_000) < 3_000)
    }

    @Test func bearingAndSignedAngle() {
        let a = TS.c(0, 0)
        #expect(abs(Geo.bearing(a, TS.c(0, 100)) - 0) < 0.5 || abs(Geo.bearing(a, TS.c(0, 100)) - 360) < 0.5)
        #expect(abs(Geo.bearing(a, TS.c(100, 0)) - 90) < 0.5)
        #expect(abs(Geo.signedAngle(from: 350, to: 10) - 20) < 1e-9)
        #expect(abs(Geo.signedAngle(from: 10, to: 350) + 20) < 1e-9)
    }

    @Test func invalidCoordinates() {
        #expect(!Coordinate(latitude: 0, longitude: 0).isValid)
        #expect(!Coordinate(latitude: 95, longitude: 10).isValid)
        #expect(!Coordinate(latitude: .nan, longitude: 10).isValid)
        #expect(Coordinate(latitude: 35.6, longitude: 139.2).isInJapanRegion)
    }

    @Test func routeInterpolation() {
        let r = TS.route([(0, 0), (1000, 0)], elevation: { 100 + $0 / 10 })
        #expect(abs(r.totalDistance - 1000) < 1)
        #expect(abs((r.elevation(at: 500) ?? 0) - 150) < 1)
        #expect(abs((r.bearing(at: 500) ?? 0) - 90) < 1)
    }
}

@Suite("GPX取り込み")
struct GPXTests {
    static let sample = """
    <?xml version="1.0" encoding="UTF-8"?>
    <gpx version="1.1" creator="test" xmlns="http://www.topografix.com/GPX/1/1">
      <metadata><name>テストコース</name></metadata>
      <wpt lat="35.6250" lon="139.2440"><ele>599</ele><name>山頂</name></wpt>
      <trk><name>trk</name><trkseg>
        <trkpt lat="35.6200" lon="139.2400"><ele>200</ele></trkpt>
        <trkpt lat="35.6200" lon="139.2400"><ele>200</ele></trkpt>
        <trkpt lat="35.6210" lon="139.2410"><ele>250</ele></trkpt>
        <trkpt lat="35.6300" lon="139.2500"><ele>260</ele></trkpt>
        <trkpt lat="35.6220" lon="139.2420"></trkpt>
        <trkpt lat="0" lon="0"><ele>1</ele></trkpt>
        <trkpt lat="35.6230" lon="139.2430"><ele>99999</ele></trkpt>
        <trkpt lat="35.6240" lon="139.2440"><ele>320</ele></trkpt>
      </trkseg></trk>
    </gpx>
    """

    @Test func parseAndClean() throws {
        let r = try GPXImporter.importGPX(data: Data(Self.sample.utf8), fileName: "t.gpx")
        #expect(r.name == "テストコース")
        #expect(r.waypoints.count == 1 && r.waypoints[0].name == "山頂")
        #expect(r.issues.contains(.invalidCoordinatesRemoved(count: 1)))
        #expect(r.issues.contains(.duplicatePointsRemoved(count: 1)))
        #expect(r.issues.contains(.spikesRemoved(count: 1)))
        #expect(r.issues.contains(.elevationOutliersRemoved(count: 1)))
        #expect(r.route.points.count == 5)
        #expect(r.route.points[2].elevation == nil) // 標高欠損
        #expect(r.issues.contains { if case .elevationMissing = $0 { true } else { false } })
        #expect(r.route.provenance.verification == .userProvided)
    }

    @Test func reversedTimestampsAreFlipped() throws {
        let gpx = """
        <gpx><trk><trkseg>
        <trkpt lat="35.63" lon="139.25"><time>2026-05-01T10:00:00Z</time></trkpt>
        <trkpt lat="35.62" lon="139.24"><time>2026-05-01T09:00:00Z</time></trkpt>
        </trkseg></trk></gpx>
        """
        let r = try GPXImporter.importGPX(data: Data(gpx.utf8))
        #expect(r.issues.contains(.reversedByTimestamps))
        #expect(r.route.points.first!.coordinate.latitude == 35.62)
    }

    @Test func segmentsJoinedWithReversal() throws {
        // 2つ目のセグメントが逆向きに保存されている
        let gpx = """
        <gpx><trk>
        <trkseg><trkpt lat="35.6200" lon="139.2400"/><trkpt lat="35.6210" lon="139.2400"/></trkseg>
        <trkseg><trkpt lat="35.6230" lon="139.2400"/><trkpt lat="35.6211" lon="139.2400"/></trkseg>
        </trk></gpx>
        """
        let r = try GPXImporter.importGPX(data: Data(gpx.utf8))
        #expect(r.issues.contains(.segmentReversed(index: 1)))
        #expect(abs(r.route.totalDistance - 333) < 10)
    }

    @Test func discontinuityDetected() throws {
        let gpx = """
        <gpx><rte><rtept lat="35.62" lon="139.24"/><rtept lat="35.625" lon="139.24"/></rte></gpx>
        """
        let r = try GPXImporter.importGPX(data: Data(gpx.utf8))
        #expect(r.issues.contains { if case .discontinuity = $0 { true } else { false } })
        #expect(r.issues.contains(.elevationMissing(fraction: 1)))
    }

    @Test func loopAndOverlap() throws {
        // 往復ルート
        let out = TS.route([(0, 0), (0, 2000)])
        var coords = out.coordinates
        coords += out.coordinates.reversed().dropFirst()
        let doc = GPXDocument(tracks: [.init(name: nil, segments: [coords.map { GPXPoint(coordinate: $0, elevation: 500) }])])
        let r = try GPXImporter.importDocument(doc)
        #expect(r.isLoop)
        #expect(r.overlapFraction > 0.8)
    }

    @Test func roundTripWriteParse() throws {
        let route = TS.route([(0, 0), (500, 500)], elevation: { 300 + $0 * 0.1 })
        let xml = GPXWriter.write(route: route, name: "A&B")
        let r = try GPXImporter.importGPX(data: Data(xml.utf8))
        #expect(r.route.points.count == route.points.count)
        #expect(r.name == "A&B")
    }

    @Test func invalidXML() {
        #expect(throws: GPXError.self) { try GPXParser.parse(data: Data("<gpx><trk>".utf8)) }
        #expect(throws: GPXError.self) { try GPXParser.parse(data: Data("<gpx></gpx>".utf8)) }
    }
}
