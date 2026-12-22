import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public struct GPXPoint: Hashable, Sendable {
    public var coordinate: Coordinate
    public var elevation: Double?
    public var time: Date?
    public var name: String?
    public init(coordinate: Coordinate, elevation: Double? = nil, time: Date? = nil, name: String? = nil) {
        self.coordinate = coordinate
        self.elevation = elevation
        self.time = time
        self.name = name
    }
}

public struct GPXDocument: Sendable {
    public struct Track: Sendable {
        public var name: String?
        /// trkseg ごと
        public var segments: [[GPXPoint]]
    }
    public var name: String?
    public var tracks: [Track] = []
    /// <rte> の点列
    public var routes: [[GPXPoint]] = []
    public var waypoints: [GPXPoint] = []
    public var creator: String?

    /// 全トラックセグメントと rte を、ファイル順に並べた点列のリスト
    public var allLines: [[GPXPoint]] {
        tracks.flatMap(\.segments) + routes
    }
}

public enum GPXError: Error, Equatable, LocalizedError {
    case invalidXML(String)
    case noPoints

    public var errorDescription: String? {
        switch self {
        case .invalidXML(let m): "GPXを読み取れません: \(m)"
        case .noPoints: "GPXに経路の点がありません"
        }
    }
}

public enum GPXParser {
    public static func parse(data: Data) throws -> GPXDocument {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        guard parser.parse() else {
            throw GPXError.invalidXML(parser.parserError?.localizedDescription ?? "不明なエラー")
        }
        var doc = delegate.doc
        doc.tracks = doc.tracks.map { t in var t = t; t.segments = t.segments.filter { !$0.isEmpty }; return t }
        doc.routes = doc.routes.filter { !$0.isEmpty }
        if doc.allLines.isEmpty && doc.waypoints.isEmpty { throw GPXError.noPoints }
        return doc
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var doc = GPXDocument()
        private var stack: [String] = []
        private var text = ""
        private var current: GPXPoint?
        private var currentSegment: [GPXPoint] = []
        private var currentRoute: [GPXPoint] = []
        private var currentTrack: GPXDocument.Track?
        private let iso = ISO8601DateFormatter()
        private let isoFrac: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f
        }()

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes: [String: String] = [:]) {
            let name = elementName.lowercased()
            stack.append(name)
            text = ""
            switch name {
            case "gpx": doc.creator = attributes["creator"]
            case "trk": currentTrack = GPXDocument.Track(name: nil, segments: [])
            case "trkseg": currentSegment = []
            case "rte": currentRoute = []
            case "trkpt", "rtept", "wpt":
                let lat = Double(attributes["lat"] ?? "") ?? .nan
                let lon = Double(attributes["lon"] ?? "") ?? .nan
                current = GPXPoint(coordinate: Coordinate(latitude: lat, longitude: lon))
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = elementName.lowercased()
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let parent = stack.count >= 2 ? stack[stack.count - 2] : ""
            switch name {
            case "ele": current?.elevation = Double(value)
            case "time":
                if current != nil { current?.time = isoFrac.date(from: value) ?? iso.date(from: value) }
            case "name":
                if current != nil && ["trkpt", "rtept", "wpt"].contains(parent) { current?.name = value }
                else if parent == "trk" { currentTrack?.name = value }
                else if parent == "metadata" || parent == "gpx" { doc.name = doc.name ?? value }
            case "trkpt": if let p = current { currentSegment.append(p) }; current = nil
            case "rtept": if let p = current { currentRoute.append(p) }; current = nil
            case "wpt": if let p = current { doc.waypoints.append(p) }; current = nil
            case "trkseg": currentTrack?.segments.append(currentSegment); currentSegment = []
            case "trk": if let t = currentTrack { doc.tracks.append(t) }; currentTrack = nil
            case "rte": doc.routes.append(currentRoute); currentRoute = []
            default: break
            }
            stack.removeLast()
            text = ""
        }
    }
}

public enum GPXWriter {
    public static func write(route: Route, name: String, waypoints: [Waypoint] = []) -> String {
        var s = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="watashi-no-yama" xmlns="http://www.topografix.com/GPX/1/1">
          <metadata><name>\(escape(name))</name></metadata>

        """
        for w in waypoints {
            s += "  <wpt lat=\"\(w.coordinate.latitude)\" lon=\"\(w.coordinate.longitude)\">"
            if let e = w.elevation { s += "<ele>\(String(format: "%.1f", e))</ele>" }
            s += "<name>\(escape(w.name))</name></wpt>\n"
        }
        s += "  <trk><name>\(escape(name))</name><trkseg>\n"
        for p in route.points {
            s += "    <trkpt lat=\"\(p.coordinate.latitude)\" lon=\"\(p.coordinate.longitude)\">"
            if let e = p.elevation { s += "<ele>\(String(format: "%.1f", e))</ele>" }
            s += "</trkpt>\n"
        }
        s += "  </trkseg></trk>\n</gpx>\n"
        return s
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
