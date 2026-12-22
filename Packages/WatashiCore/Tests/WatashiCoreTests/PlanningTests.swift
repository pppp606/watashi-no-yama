import Foundation
import Testing
@testable import WatashiCore

@Suite("LLM出力検証")
struct LLMOutputTests {
    static let valid = """
    {"title":"陣馬山・高尾山縦走","start":{"name":"陣馬高原下","kind":"busStop"},
     "via":[{"name":"陣馬山","kind":"summit"},{"name":"景信山","kind":"summit"},{"name":"城山","kind":"summit"},{"name":"高尾山","kind":"summit"}],
     "end":{"name":"高尾山口","kind":"station"},"isRoundTrip":false,
     "trailPreferences":[{"name":"6号路","use":true},{"name":"一ノ尾根","use":false}],
     "date":null,"dateExpression":null,"startTime":"08:00",
     "returnTransport":null,"notes":[],"ambiguities":["城山が小仏城山か確認が必要"]}
    """

    @Test func decodesValidOutput() throws {
        let p = try PlanIntentValidator.decodeAndValidate(Self.valid)
        #expect(p.via.count == 4)
        #expect(p.trailPreferences.first { !$0.use }?.name == "一ノ尾根")
        #expect(p.startTime == "08:00")
        #expect(p.ambiguities.count == 1)
    }

    @Test func extractsFencedJSON() throws {
        let fenced = "```json\n" + Self.valid + "\n```"
        #expect(throws: Never.self) { try PlanIntentValidator.decodeAndValidate(fenced) }
        #expect(throws: Never.self) { try PlanIntentValidator.decodeAndValidate("以下です。\n" + Self.valid) }
    }

    @Test func rejectsInvalid() {
        #expect(throws: PlanIntentValidationError.self) { try PlanIntentValidator.decodeAndValidate("{\"title\":\"x\"}") }
        #expect(throws: PlanIntentValidationError.self) { try PlanIntentValidator.decodeAndValidate("not json") }
        let badTime = Self.valid.replacingOccurrences(of: "\"08:00\"", with: "\"8時\"")
        #expect(throws: PlanIntentValidationError.invalidTime("8時")) { try PlanIntentValidator.decodeAndValidate(badTime) }
        let badDate = Self.valid.replacingOccurrences(of: "\"date\":null", with: "\"date\":\"2026-02-30\"")
        #expect(throws: PlanIntentValidationError.invalidDate("2026-02-30")) { try PlanIntentValidator.decodeAndValidate(badDate) }
        let coords = Self.valid.replacingOccurrences(of: "\"陣馬山\"", with: "\"35.6519, 139.1665\"")
        #expect(throws: PlanIntentValidationError.containsCoordinates) { try PlanIntentValidator.decodeAndValidate(coords) }
        let empty = Self.valid.replacingOccurrences(of: "\"陣馬高原下\"", with: "\" \"")
        #expect(throws: PlanIntentValidationError.emptyName("start")) { try PlanIntentValidator.decodeAndValidate(empty) }
    }

    @Test func schemaIsStrictCompatible() throws {
        let s = PlanIntentSchema.jsonSchema
        let props = (s["properties"] as! [String: Any]).keys.sorted()
        let required = (s["required"] as! [String]).sorted()
        #expect(props == required) // strict mode: 全プロパティ必須
        #expect(s["additionalProperties"] as? Bool == false)
        // 座標のプロパティを持たない
        let json = String(data: try JSONSerialization.data(withJSONObject: s), encoding: .utf8)!
        #expect(!json.contains("latitude") && !json.contains("\"lat\""))
    }

    @Test func startDateCombination() throws {
        var p = try PlanIntentValidator.decodeAndValidate(Self.valid)
        p.date = "2026-05-16"
        let d = PlanIntentValidator.startDate(intent: p)!
        let c = JapaneseHolidays.calendar.dateComponents([.hour, .minute, .day], from: d)
        #expect(c.hour == 8 && c.minute == 0 && c.day == 16)
    }
}

@Suite("外部データ形式")
struct ExternalFormatTests {
    @Test func parsesBRouterGeoJSON() throws {
        let json = """
        {"type":"FeatureCollection","features":[{"type":"Feature","properties":{"creator":"BRouter-1.7","track-length":"230","filtered ascend":"20","total-time":"300",
          "messages":[["Longitude","Latitude","Elevation","Distance","CostPerKm","ElevCost","TurnCost","NodeCost","InitialCost","WayTags","NodeTags","Time","Energy"],
                      ["139241000","35621000","210","120","1000","0","0","0","0","highway=path name=6号路 surface=dirt","","100","0"],
                      ["139242000","35622000","230","110","1000","0","0","0","0","highway=steps","","200","0"]]},
          "geometry":{"type":"LineString","coordinates":[[139.240,35.620,200.0],[139.241,35.621,210.0],[139.242,35.622,230.0]]}}]}
        """
        let p = try BRouterResponse.parse(data: Data(json.utf8), provenance: .init(source: "BRouter", verification: .unverified))
        #expect(p.route.points.count == 3)
        #expect(p.route.points[2].elevation == 230)
        #expect(p.route.points[0].elevationSource == .routingEngine)
        #expect(p.wayInfo.count == 2)
        #expect(p.wayInfo[0].tags["name"] == "6号路")
        #expect(p.trackLength == 230)
        #expect(throws: BRouterResponse.ParseError.self) { try BRouterResponse.parse(data: Data("operation killed by thread-priority-watchdog".utf8), provenance: .demo) }
    }

    @Test func routeCheckerFindsIssues() {
        let r = TS.route([(0, 0), (2000, 0)])
        let info = [WayInfo(fromDistance: 0, toDistance: 1000, tags: ["highway": "path", "name": "6号路"]),
                    WayInfo(fromDistance: 1000, toDistance: 2000, tags: ["highway": "path", "name": "一ノ尾根", "access": "no"])]
        let issues = RouteChecker.check(route: r, via: [("A", TS.c(500, 10)), ("B", TS.c(1000, 400))], wayInfo: info,
                                        preferred: ["6号路", "稲荷山コース"], avoided: ["一ノ尾根"])
        #expect(issues.contains { if case .viaNotOnRoute(let n, _) = $0 { n == "B" } else { false } })
        #expect(!issues.contains { if case .viaNotOnRoute(let n, _) = $0 { n == "A" } else { false } })
        #expect(issues.contains(.preferredTrailNotFound("稲荷山コース")))
        #expect(!issues.contains(.preferredTrailNotFound("6号路")))
        #expect(issues.contains(.avoidedTrailUsed("一ノ尾根")))
        #expect(issues.contains { if case .accessRestricted = $0 { true } else { false } })
        // 経由順序の入れ替わり
        let order = RouteChecker.check(route: r, via: [("後", TS.c(1500, 0)), ("前", TS.c(300, 0))], wayInfo: [], preferred: [], avoided: [])
        #expect(order.contains(.viaOrderMismatch(name: "前")))
    }

    @Test func parsesOverpass() throws {
        let json = """
        {"elements":[
          {"type":"node","id":1,"lat":35.62,"lon":139.24,"tags":{"amenity":"shelter","name":"東屋"}},
          {"type":"node","id":2,"lat":35.63,"lon":139.25,"tags":{"natural":"peak","name":"高尾山","ele":"599"}},
          {"type":"node","id":3,"lat":35.63,"lon":139.25,"tags":{"highway":"crossing"}},
          {"type":"way","id":10,"tags":{"highway":"path","name":"稲荷山コース"},"geometry":[{"lat":35.62,"lon":139.24},{"lat":35.621,"lon":139.241}]}
        ]}
        """
        let p = try OverpassResponse.parse(data: Data(json.utf8), provenance: .init(source: "OSM", verification: .unverified))
        #expect(p.pois.count == 2)
        #expect(p.pois.contains { $0.kind == .peak && $0.name == "高尾山" })
        #expect(p.ways.count == 1 && p.ways[0].coordinates.count == 2)
        #expect(OverpassResponse.query(bbox: BoundingBox(minLatitude: 35.6, minLongitude: 139.2, maxLatitude: 35.7, maxLongitude: 139.3)).contains("35.60000,139.20000,35.70000,139.30000"))
    }

    @Test func gsiPlaceSearch() {
        let json = #"[{"geometry":{"coordinates":[139.1665,35.6521],"type":"Point"},"type":"Feature","properties":{"addressCode":"14151","title":"陣馬山","dataSource":"4"}}]"#
        let r = GSIPlaceSearchResponse.parse(data: Data(json.utf8), query: "陣馬山", fetchedAt: TS.t0)
        #expect(r.count == 1)
        #expect(abs(r[0].coordinate.latitude - 35.6521) < 1e-9)
        #expect(r[0].provenance.verification == .unverified)
    }

    @Test func gsiDEMDecoding() {
        #expect(GSIDEM.elevation(r: 128, g: 0, b: 0) == nil)
        #expect(abs(GSIDEM.elevation(r: 0, g: 0x01, b: 0x00)! - 2.56) < 1e-9)
        // 負値：x = 2^24 - 100 → -1.00m
        #expect(abs(GSIDEM.elevation(r: 0xFF, g: 0xFF, b: 0x9C)! - (-1.0)) < 1e-9)
        // 富士山頂付近 3776m = 377600
        let x = 377600
        #expect(abs(GSIDEM.elevation(r: UInt8(x >> 16), g: UInt8((x >> 8) & 0xFF), b: UInt8(x & 0xFF))! - 3776) < 1e-9)
    }

    @Test func tileMath() {
        // 東京駅 z14 のタイル（地理院地図で確認できる値）
        let (t, px, py) = TileID.locate(Coordinate(latitude: 35.681236, longitude: 139.767125), zoom: 14)
        #expect(t == TileID(z: 14, x: 14552, y: 6451))
        #expect((0..<256).contains(px) && (0..<256).contains(py))
        let r = TS.route([(0, 0), (3000, 0)])
        let tiles = TileID.corridor(r.coordinates, bufferMeters: 100, zoom: 14)
        #expect(tiles.count >= 2 && tiles.count <= 6)
    }

    @Test func demSamplingAndApply() {
        let r = TS.route([(0, 0), (100, 0)]) { _ in nil }
        let tiles = Set(r.coordinates.map { TileID.locate($0, zoom: 14).0 })
        let grids = Dictionary(uniqueKeysWithValues: tiles.map { ($0, GSIDEM.Grid(tile: $0, values: [Float](repeating: 321, count: 65536))) })
        let (filled, n, failed) = GSIDEM.apply(to: r, policy: .fillMissing) { GSIDEM.sample($0, layer: .dem10b) { grids[$0] } }
        #expect(n == r.points.count && failed == 0)
        #expect(filled.points.allSatisfy { $0.elevation == 321 && $0.elevationSource == .gsiDEM })
        let g = GSIDEM.Grid(tile: TileID(z: 1, x: 0, y: 0), values: [Float](repeating: 5, count: 65536))
        #expect(GSIDEM.Grid(tile: g.tile, data: g.data)!.values == g.values)
    }
}

@Suite("測位頻度の自動調整")
struct LocationPolicyTests {
    func ctx(screen: Bool = false, stationary: Double = 0, junction: Double? = nil, dev: DeviationState = .onRoute, low: Bool = false) -> LocationPolicy.Context {
        .init(isScreenActive: screen, recentSpeed: 1, stationarySeconds: stationary, distanceToNextJunction: junction, deviation: dev, isLowPowerMode: low, lastAccuracy: 8)
    }

    @Test func policies() {
        #expect(LocationPolicy.decide(ctx(junction: 100)).accuracy == .best)
        #expect(LocationPolicy.decide(ctx(dev: .suspected(since: TS.t0))).accuracy == .best)
        #expect(LocationPolicy.decide(ctx(stationary: 600)).accuracy == .hundredMeters)
        #expect(LocationPolicy.decide(ctx()).accuracy == .tenMeters)
        #expect(LocationPolicy.decide(ctx(low: true)).distanceFilter > LocationPolicy.decide(ctx()).distanceFilter)
        // 低電力モードでも、逸脱判定の閾値(35m)より細かい間隔を保つ
        #expect(LocationPolicy.decide(ctx(low: true)).distanceFilter < 35)
        // 停止中でも分岐接近・逸脱の確認を優先
        #expect(LocationPolicy.decide(ctx(stationary: 600, junction: 50)).accuracy == .best)
    }
}

@Suite("OSMの名前検索")
struct OSMNameSearchTests {
    @Test("クエリは正規表現の特殊文字を除き、範囲を限定する")
    func query() {
        let q = OSMNameSearch.query(name: "平標(登山口)\"", bbox: BoundingBox(minLatitude: 36.7, minLongitude: 138.7, maxLatitude: 36.9, maxLongitude: 138.9))
        #expect(q.contains("[\"name\"=\"平標登山口\"]"))
        #expect(!q.contains("(登山口)"))
        #expect(q.contains("36.70000,138.70000,36.90000,138.90000"))
    }

    @Test("結果の解析：種類の説明・近接する同名をまとめる")
    func parse() throws {
        let json = """
        {"elements":[
          {"type":"node","id":1,"lat":36.8263,"lon":138.8519,"tags":{"name":"平標登山口","highway":"bus_stop"}},
          {"type":"node","id":2,"lat":36.8264,"lon":138.8520,"tags":{"name":"平標登山口","highway":"bus_stop"}},
          {"type":"way","id":3,"center":{"lat":36.8250,"lon":138.8500},"tags":{"name":"平標登山口駐車場","amenity":"parking"}},
          {"type":"node","id":4,"lat":36.8178,"lon":138.8218,"tags":{"name":"平標山","natural":"peak"}},
          {"type":"node","id":5,"tags":{"name":"座標なし"}}
        ]}
        """
        let r = OSMNameSearch.parse(data: Data(json.utf8), query: "平標", fetchedAt: Date())
        #expect(r.count == 3)
        #expect(r[0].detail == "バス停")
        #expect(r[1].detail == "駐車場")
        #expect(r[2].detail == "山頂")
        #expect(r[0].provenance.verification == .unverified)
        #expect(r[0].provenance.url?.contains("openstreetmap.org/node/1") == true)
    }
}

@Suite("端末内の道のネットワーク")
struct BRouterNetworkTests {
    @Test("解析と道の種類の呼び方")
    func parse() {
        let json = #"[{"tags":"reversedirection=yes highway=track surface=gravel","c":[[139.25,35.63],[139.2505,35.6302]]},{"tags":"highway=path sac_scale=hiking","c":[[139.25,35.63],[139.2495,35.6301]]},{"tags":"highway=unclassified","c":[[139.25,35.63]]},{"tags":"highway=residential","c":[[139.25,35.63],[999,35]]}]"#
        let ways = BRouterNetwork.parse(json)
        #expect(ways.count == 2)   // 1点だけ・座標が不正なものは除く
        #expect(ways[0].name == "林道")
        #expect(ways[1].name == nil)
        #expect(BRouterNetwork.label(tags: "highway=steps") == "階段")
        #expect(BRouterNetwork.label(tags: "highway=tertiary") == "車道")
        #expect(BRouterNetwork.parse("not json").isEmpty)
    }
}
