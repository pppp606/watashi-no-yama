import Foundation
import MapKit
import WatashiCore

/// Apple マップ（MapKit の MKLocalSearch）による地名検索。APIキー不要・無料（端末ごとの回数制限あり）。
/// 国土地理院に無いバス停・駅・駐車場・施設名の補完に使う。山名・登山口は収録が少ないことがある
public struct MapKitPlaceSearch: Sendable {
    public init() {}

    /// `area` の範囲に絞って探す（範囲外の同名は除く）
    public func search(_ query: String, in area: BoundingBox) async throws -> [ResolvedPlace] {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = query
        let c = area.center
        req.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude),
                                        span: MKCoordinateSpan(latitudeDelta: area.maxLatitude - area.minLatitude,
                                                               longitudeDelta: area.maxLongitude - area.minLongitude))
        req.regionPriority = .required
        req.resultTypes = [.pointOfInterest, .address, .physicalFeature]
        let resp: MKLocalSearch.Response
        do { resp = try await MKLocalSearch(request: req).start() } catch {
            let ns = error as NSError
            if ns.domain == MKErrorDomain, ns.code == Int(MKError.placemarkNotFound.rawValue) { return [] }
            if ns.domain == MKErrorDomain, ns.code == Int(MKError.loadingThrottled.rawValue) { throw ServiceError.rateLimited(retryAfter: nil) }
            throw ServiceError.from(error)
        }
        let now = Date()
        return resp.mapItems.compactMap { item in
            let loc = Self.coordinate(of: item)
            let coord = Coordinate(latitude: loc.latitude, longitude: loc.longitude)
            guard coord.isValid, area.contains(coord), let name = item.name else { return nil }
            return ResolvedPlace(id: "apple-\(name)-\(String(format: "%.5f,%.5f", loc.latitude, loc.longitude))", query: query, name: name,
                                 coordinate: coord, detail: Self.kindLabel(item.pointOfInterestCategory),
                                 provenance: Provenance(source: "Apple マップ", attribution: "Apple マップ", fetchedAt: now, verification: .unverified))
        }
    }

    static func coordinate(of item: MKMapItem) -> CLLocationCoordinate2D {
        if #available(iOS 26.0, macOS 26.0, *) { return item.location.coordinate }
        return item.placemark.coordinate
    }

    static func kindLabel(_ c: MKPointOfInterestCategory?) -> String? {
        switch c {
        case .publicTransport?: "バス停・駅"
        case .parking?: "駐車場"
        case .nationalPark?, .park?: "公園"
        case .campground?: "キャンプ場"
        case .restroom?: "トイレ"
        case .hotel?: "宿泊"
        case nil: nil
        default: nil
        }
    }
}
