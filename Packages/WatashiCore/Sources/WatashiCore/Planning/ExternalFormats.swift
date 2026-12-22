import Foundation

/// BRouter の GeoJSON 出力の解析
public enum BRouterResponse {
    public struct Parsed: Sendable {
        public var route: Route
        public var wayInfo: [WayInfo]
        public var trackLength: Double?
        public var filteredAscent: Double?
        public var engineTotalTime: Double?
        /// 経路上の分岐から延びる道（端末内の BRouter のみ。分岐の検出に使う）
        public var network: [JunctionDetector.Way]? = nil
    }

    public enum ParseError: Error, LocalizedError, Equatable {
        case invalid(String)
        case serverMessage(String)
        public var errorDescription: String? {
            switch self {
            case .invalid(let m): "経路探索の結果を読み取れません: \(m)"
            case .serverMessage(let m): "経路探索サービスのエラー: \(m)"
            }
        }
    }

    public static func parse(data: Data, provenance: Provenance) throws -> Parsed {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let text = String(data: data.prefix(300), encoding: .utf8) ?? ""
            throw ParseError.serverMessage(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let features = obj["features"] as? [[String: Any]], let f = features.first,
              let geom = f["geometry"] as? [String: Any], let coords = geom["coordinates"] as? [[Any]] else {
            throw ParseError.invalid("features がありません")
        }
        var cs: [Coordinate] = [], es: [Double?] = []
        for c in coords {
            guard c.count >= 2, let lon = (c[0] as? NSNumber)?.doubleValue, let lat = (c[1] as? NSNumber)?.doubleValue else { continue }
            cs.append(Coordinate(latitude: lat, longitude: lon))
            es.append(c.count >= 3 ? (c[2] as? NSNumber)?.doubleValue : nil)
        }
        guard cs.count >= 2 else { throw ParseError.invalid("座標が2点未満です") }
        let route = Route(coordinates: cs, elevations: es, elevationSource: .routingEngine, provenance: provenance)
        let props = f["properties"] as? [String: Any] ?? [:]
        func num(_ k: String) -> Double? {
            if let n = props[k] as? NSNumber { return n.doubleValue }
            if let s = props[k] as? String { return Double(s) }
            return nil
        }
        var infos: [WayInfo] = []
        if let messages = props["messages"] as? [[Any]], let header = messages.first as? [String] {
            let iLon = header.firstIndex(of: "Longitude"), iLat = header.firstIndex(of: "Latitude"), iTags = header.firstIndex(of: "WayTags")
            if let iLon, let iLat, let iTags {
                // messages の各行は、その地点までの道のタグ。座標（マイクロ度）をルートへ投影して距離区間に変換
                var prevD = 0.0
                let matcher = RouteMatcher(route: route)
                var prevMatch: RouteMatch?
                for row in messages.dropFirst() {
                    guard row.count > max(iLon, iLat, iTags),
                          let lonS = row[iLon] as? String, let latS = row[iLat] as? String,
                          let lonI = Double(lonS), let latI = Double(latS) else { continue }
                    let c = Coordinate(latitude: latI / 1_000_000, longitude: lonI / 1_000_000)
                    let m = matcher.match(LocationFix(coordinate: c, horizontalAccuracy: 5, timestamp: Date(timeIntervalSince1970: Double(infos.count))), previous: prevMatch)
                    prevMatch = m
                    let tags = parseTags(row[iTags] as? String ?? "")
                    infos.append(WayInfo(fromDistance: prevD, toDistance: m.progress, tags: tags))
                    prevD = m.progress
                }
            }
        }
        return Parsed(route: route, wayInfo: infos, trackLength: num("track-length"), filteredAscent: num("filtered ascend"),
                      engineTotalTime: num("total-time"))
    }

    static func parseTags(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in s.split(separator: " ") {
            let kv = part.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { out[String(kv[0])] = String(kv[1]) }
        }
        return out
    }
}

/// Overpass API の JSON 出力の解析（POI・登山道ネットワーク）
public enum OverpassResponse {
    public struct Parsed: Sendable {
        public var pois: [PointOfInterest]
        public var ways: [JunctionDetector.Way]
        public var wayTags: [[String: String]]
    }

    public static let trailHighways: Set<String> = ["path", "footway", "track", "steps", "bridleway", "cycleway"]

    public static func parse(data: Data, provenance: Provenance) throws -> Parsed {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let elements = obj["elements"] as? [[String: Any]] else {
            throw BRouterResponse.ParseError.invalid("Overpass の応答に elements がありません")
        }
        var nodes: [Int: Coordinate] = [:]
        for e in elements where (e["type"] as? String) == "node" {
            if let id = (e["id"] as? NSNumber)?.intValue, let lat = (e["lat"] as? NSNumber)?.doubleValue, let lon = (e["lon"] as? NSNumber)?.doubleValue {
                nodes[id] = Coordinate(latitude: lat, longitude: lon)
            }
        }
        var pois: [PointOfInterest] = []
        var ways: [JunctionDetector.Way] = []
        var wayTags: [[String: String]] = []
        for e in elements {
            let type = e["type"] as? String
            let tags = (e["tags"] as? [String: String]) ?? [:]
            let id = (e["id"] as? NSNumber)?.intValue ?? 0
            if type == "node", let c = nodes[id], let kind = poiKind(tags) {
                pois.append(PointOfInterest(id: "osm-node-\(id)", name: tags["name"], kind: kind, coordinate: c, tags: tags, provenance: provenance))
            } else if type == "way" {
                let coords: [Coordinate]
                if let g = e["geometry"] as? [[String: Any]] {
                    coords = g.compactMap { p in
                        guard let lat = (p["lat"] as? NSNumber)?.doubleValue, let lon = (p["lon"] as? NSNumber)?.doubleValue else { return nil }
                        return Coordinate(latitude: lat, longitude: lon)
                    }
                } else {
                    coords = ((e["nodes"] as? [NSNumber]) ?? []).compactMap { nodes[$0.intValue] }
                }
                if let hw = tags["highway"], trailHighways.contains(hw) || hw == "unclassified" || hw == "service" {
                    ways.append(JunctionDetector.Way(coordinates: coords, name: tags["name"]))
                    wayTags.append(tags)
                } else if let kind = poiKind(tags), let center = BoundingBox(coords)?.center {
                    pois.append(PointOfInterest(id: "osm-way-\(id)", name: tags["name"], kind: kind, coordinate: center, tags: tags, provenance: provenance))
                }
            }
        }
        return Parsed(pois: pois, ways: ways, wayTags: wayTags)
    }

    public static func poiKind(_ t: [String: String]) -> PointOfInterest.Kind? {
        if t["tourism"] == "alpine_hut" || t["tourism"] == "wilderness_hut" { return .hut }
        if t["amenity"] == "shelter" { return .shelter }
        if t["natural"] == "peak" { return .peak }
        if t["natural"] == "saddle" || t["mountain_pass"] == "yes" { return .saddle }
        if t["tourism"] == "viewpoint" { return .viewpoint }
        if t["leisure"] == "picnic_table" || t["tourism"] == "picnic_site" { return .picnicTable }
        if t["amenity"] == "bench" { return .bench }
        if t["tourism"] == "camp_site" { return .campSite }
        if t["amenity"] == "toilets" { return .toilet }
        if t["amenity"] == "drinking_water" || t["natural"] == "spring" { return .drinkingWater }
        return nil
    }

    /// ルート周辺の POI と登山道を取得する Overpass QL
    public static func query(bbox b: BoundingBox) -> String {
        let bb = String(format: "%.5f,%.5f,%.5f,%.5f", b.minLatitude, b.minLongitude, b.maxLatitude, b.maxLongitude)
        return """
        [out:json][timeout:60];
        (
          node["tourism"~"^(alpine_hut|wilderness_hut|viewpoint|picnic_site|camp_site)$"](\(bb));
          way["tourism"~"^(alpine_hut|wilderness_hut|camp_site)$"](\(bb));
          node["amenity"~"^(shelter|bench|toilets|drinking_water)$"](\(bb));
          way["amenity"="shelter"](\(bb));
          node["natural"~"^(peak|saddle|spring)$"](\(bb));
          node["leisure"="picnic_table"](\(bb));
          way["highway"~"^(path|footway|track|steps|bridleway)$"](\(bb));
        );
        out geom;
        """
    }
}

/// 国土地理院の地名検索の応答（非公開仕様のため、出典・検証状態を unverified とする）
public enum GSIPlaceSearchResponse {
    public static func parse(data: Data, query: String, fetchedAt: Date) -> [ResolvedPlace] {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr.compactMap { e in
            guard let g = e["geometry"] as? [String: Any], let c = g["coordinates"] as? [NSNumber], c.count >= 2,
                  let p = e["properties"] as? [String: Any], let title = p["title"] as? String else { return nil }
            let coord = Coordinate(latitude: c[1].doubleValue, longitude: c[0].doubleValue)
            guard coord.isValid else { return nil }
            return ResolvedPlace(id: "gsi-\(title)-\(c[0])-\(c[1])", query: query, name: title, coordinate: coord,
                                 detail: p["addressCode"] as? String,
                                 provenance: Provenance(source: "国土地理院 地名検索", url: "https://maps.gsi.go.jp/",
                                                        attribution: "国土地理院", fetchedAt: fetchedAt, verification: .unverified))
        }
    }
}

/// OSM の名前検索（Overpass）。国土地理院の地名検索に無い地点（バス停・登山口・小屋など）を、
/// 既に特定できた地点の周辺に限って探す
public enum OSMNameSearch {
    /// 正規表現の特殊文字を除いた名前（Overpass の正規表現に埋め込むため）
    static func escape(_ s: String) -> String {
        let special = Set("\\^$.|?*+()[]{}\"")
        return String(s.filter { !special.contains($0) })
    }

    /// 名前の完全一致（正規表現より公開サーバーの負荷が小さい）
    public static func query(name: String, bbox b: BoundingBox, limit: Int = 30) -> String {
        let bb = String(format: "%.5f,%.5f,%.5f,%.5f", b.minLatitude, b.minLongitude, b.maxLatitude, b.maxLongitude)
        let n = escape(name)
        return """
        [out:json][timeout:25];
        (
          nwr["name"="\(n)"](\(bb));
          nwr["name:ja"="\(n)"](\(bb));
        );
        out center \(limit);
        """
    }

    /// 種類の説明（候補の判別用）
    static func kindLabel(_ tags: [String: String]) -> String? {
        if tags["highway"] == "bus_stop" || tags["public_transport"] == "platform" { return "バス停" }
        if tags["railway"] == "station" || tags["public_transport"] == "station" { return "駅" }
        if tags["natural"] == "peak" { return "山頂" }
        if tags["natural"] == "saddle" { return "鞍部・峠" }
        if let t = tags["tourism"], t == "alpine_hut" || t == "wilderness_hut" { return "山小屋" }
        if tags["amenity"] == "parking" { return "駐車場" }
        if tags["highway"] == "trailhead" { return "登山口" }
        if tags["information"] == "guidepost" { return "道標" }
        return nil
    }

    public static func parse(data: Data, query: String, fetchedAt: Date) -> [ResolvedPlace] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let els = obj["elements"] as? [[String: Any]] else { return [] }
        var out: [ResolvedPlace] = []
        for e in els {
            let tags = e["tags"] as? [String: String] ?? [:]
            guard let name = tags["name:ja"] ?? tags["name"] else { continue }
            let lat = (e["lat"] as? NSNumber ?? (e["center"] as? [String: Any])?["lat"] as? NSNumber)?.doubleValue
            let lon = (e["lon"] as? NSNumber ?? (e["center"] as? [String: Any])?["lon"] as? NSNumber)?.doubleValue
            guard let lat, let lon else { continue }
            let c = Coordinate(latitude: lat, longitude: lon)
            guard c.isValid else { continue }
            // 同じ名前で100m以内（バス停の上り・下りなど）は一つにまとめる
            if out.contains(where: { $0.name == name && Geo.distance($0.coordinate, c) < 100 }) { continue }
            let type = e["type"] as? String ?? "node"
            let id = (e["id"] as? NSNumber)?.int64Value ?? 0
            out.append(ResolvedPlace(id: "osm-\(type)-\(id)", query: query, name: name, coordinate: c,
                                     detail: kindLabel(tags),
                                     provenance: Provenance(source: "OpenStreetMap（Overpass API）", url: "https://www.openstreetmap.org/\(type)/\(id)",
                                                            attribution: "© OpenStreetMap contributors (ODbL)", fetchedAt: fetchedAt,
                                                            verification: .unverified)))
        }
        return out
    }
}


/// 端末内 BRouter が返す「経路上の分岐から延びる道」。形式：[{"tags":"highway=path ...","c":[[lon,lat],...]}, ...]
public enum BRouterNetwork {
    public static func parse(_ json: String) -> [JunctionDetector.Way] {
        guard let arr = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else { return [] }
        return arr.compactMap { e in
            guard let c = e["c"] as? [[NSNumber]] else { return nil }
            let coords = c.compactMap { p -> Coordinate? in
                guard p.count >= 2 else { return nil }
                let v = Coordinate(latitude: p[1].doubleValue, longitude: p[0].doubleValue)
                return v.isValid ? v : nil
            }
            guard coords.count >= 2 else { return nil }
            return JunctionDetector.Way(coordinates: coords, name: label(tags: e["tags"] as? String ?? ""))
        }
    }

    /// 道の種類の呼び方（道の名前は地図データに無いため、種類で区別する）。登山道は nil
    static func label(tags: String) -> String? {
        var kv: [String: String] = [:]
        for part in tags.split(separator: " ") {
            let p = part.split(separator: "=", maxSplits: 1)
            if p.count == 2 { kv[String(p[0])] = String(p[1]) }
        }
        switch kv["highway"] {
        case "path", "footway", "bridleway", "pedestrian", nil: return nil
        case "steps": return "階段"
        case "track": return "林道"
        case "cycleway": return "自転車道"
        default: return "車道"
        }
    }
}
