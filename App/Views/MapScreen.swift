import SeriesShared
import MapKit
import SwiftUI
import WatashiCore
import WatashiServices
import WatashiUI

/// 地図（補助画面）。地理院タイル（標準地図）を端末内の保存から表示する。
/// 現在地の追従は登山中だけ既定でオン（開始前はルート全体を表示する）
struct MapScreen: View {
    let model: AppModel
    @State private var follow = false

    var body: some View {
        if let plan = model.plan {
            ZStack(alignment: .topTrailing) {
                RouteMapView(plan: plan, progress: model.snapshot?.progress, tiles: model.tiles, follow: follow, showsHeading: true)
                    .ignoresSafeArea(edges: .top)
                VStack(alignment: .trailing, spacing: WSpace.s) {
                    Button { follow.toggle(); SeriesLog.tap("map.follow", ["on": .bool(follow)]) } label: {
                        Image(systemName: follow ? "location.fill" : "location")
                            .font(.system(size: 17))
                            .frame(width: WSpace.tap, height: WSpace.tap)
                            .background(WColor.paper, in: RoundedRectangle(cornerRadius: WRadius.control))
                            .overlay(RoundedRectangle(cornerRadius: WRadius.control).stroke(WColor.rule))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(follow ? "現在地の追従をやめる" : "現在地を追従")
                    if let tag = offlineTag { tag }
                }
                .padding(WSpace.m)
            }
            .onAppear { follow = model.isHiking }
            #if DEBUG
            // 地図の表示確認用（起動引数 -mapStress）：地図を保存してから、拡大・縮小・移動を繰り返す
            .task {
                guard ProcessInfo.processInfo.arguments.contains("-mapStress"), let r = model.planRecord else { return }
                if r.offlinePreparedAt == nil {
                    await OfflinePack.prepare(record: r, plan: plan, tiles: model.tiles, http: URLSessionHTTPClient()) { print("[mapStress] \($0)") }
                    print("[mapStress] prepared \(r.offlineMapTiles)/\(r.offlineMapTilesTotal)")
                }
                NotificationCenter.default.post(name: .debugMapStress, object: nil)
            }
            #endif
        } else {
            Text("計画なし").font(WFont.item).padding(WSpace.screen)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// 地図の保存が足りないときだけ出す
    private var offlineTag: WStatusTag? {
        guard let r = model.planRecord else { return nil }
        guard r.offlinePreparedAt != nil, r.offlineMapTilesTotal > 0 else { return WStatusTag("未保存", symbol: "icloud.slash", emphasis: .muted) }
        return r.offlineMapTiles >= r.offlineMapTilesTotal ? nil : WStatusTag("\(r.offlineMapTiles)/\(r.offlineMapTilesTotal)", symbol: "exclamationmark.circle")
    }
}

/// 保存済みタイルのみを使うオーバーレイ（通信しない）
/// 保存済みの地理院タイルを表示する。標準地図を使い、無ければ以前に保存した淡色地図を使う（色はそのまま）
final class OfflineTileOverlay: MKTileOverlay {
    let store: TileStore
    let layers: [TileStore.Layer]

    init(store: TileStore, layers: [TileStore.Layer] = [.gsiStd, .gsiPale]) {
        self.store = store
        self.layers = layers
        super.init(urlTemplate: nil)
        canReplaceMapContent = true
        minimumZ = 5
        // 保存は拡大率17まで。18〜20は17の地図を引き伸ばして表示する（maximumZを超えると方眼だけになる）
        maximumZ = 20
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        let t = TileID(z: path.z, x: path.x, y: path.y)
        for layer in layers {
            if let d = store.data(layer, t) { result(d, nil); return }
        }
        let key = "\(t.z)/\(t.x)/\(t.y)" as NSString
        if let d = Self.generated.object(forKey: key) { result(d as Data, nil); return }
        // 保存がなければ、上位の保存済みタイルを拡大して使う（作ったものは覚えておく）
        for layer in layers {
            for dz in 1...4 where path.z - dz >= 5 {
                let s = 1 << dz
                let parent = TileID(z: path.z - dz, x: path.x / s, y: path.y / s)
                if let d = store.data(layer, parent), let crop = Self.cropScale(d, dz: dz, x: path.x % s, y: path.y % s) {
                    Self.generated.setObject(crop as NSData, forKey: key, cost: crop.count)
                    result(crop, nil); return
                }
            }
        }
        result(Self.blank, nil)
    }

    /// 拡大して作ったタイル。通常 1枚 10〜30KB
    private static let generated: NSCache<NSString, NSData> = {
        let c = NSCache<NSString, NSData>()
        c.totalCostLimit = 24 << 20
        return c
    }()

    /// タイルは 256px（等倍）で作る。UIGraphicsImageRenderer の既定は画面の倍率（3倍＝768px）になり、
    /// 1枚あたりのメモリと作る時間が約9倍になって、地図が表示しきれず方眼だけになる原因になっていた
    private static let format: UIGraphicsImageRendererFormat = {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        return f
    }()

    private static let blank: Data = {
        let r = UIGraphicsImageRenderer(size: CGSize(width: 256, height: 256), format: format)
        return r.pngData { c in
            UIColor(white: 0.94, alpha: 1).setFill(); c.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            UIColor(white: 0.85, alpha: 1).setStroke(); c.stroke(CGRect(x: 0, y: 0, width: 256, height: 256))
        }
    }()

    private static func cropScale(_ d: Data, dz: Int, x: Int, y: Int) -> Data? {
        guard let img = UIImage(data: d)?.cgImage else { return nil }
        let s = 256 / (1 << dz)
        guard s >= 16, let c = img.cropping(to: CGRect(x: x * s, y: y * s, width: s, height: s)) else { return nil }
        let r = UIGraphicsImageRenderer(size: CGSize(width: 256, height: 256), format: format)
        return r.pngData { ctx in
            ctx.cgContext.interpolationQuality = .medium
            UIImage(cgImage: c).draw(in: CGRect(x: 0, y: 0, width: 256, height: 256))
        }
    }
}

/// 地理院タイル 標準地図を通信で表示する（山名・登山道・駅・等高線が載る。計画作成中の確認用）
final class OnlineGSIStdOverlay: MKTileOverlay {
    init() {
        super.init(urlTemplate: "https://cyberjapandata.gsi.go.jp/xyz/std/{z}/{x}/{y}.png")
        canReplaceMapContent = true
        minimumZ = 2
        maximumZ = 18
    }
}

struct RouteMapView: UIViewRepresentable {
    let plan: HikePlanData
    let progress: Double?
    let tiles: TileStore
    let follow: Bool
    /// false なら保存済みタイルでなく地理院の標準地図を通信で表示する（保存前の確認用）
    var offlineOnly = true
    /// 分岐を表示する（保存前の確認では経路と地点だけにする）
    var showsJunctions = true
    /// 現在地に端末の向き（扇形）を表示する。地図画面を表示している間だけ方位を取得する
    var showsHeading = false

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = true
        map.pointOfInterestFilter = .excludingAll
        map.showsCompass = true
        map.showsScale = true
        // 2本指で回転できる（右上の方位磁針をタップすると北が上に戻る）
        map.isRotateEnabled = true
        // 引き伸ばしても読める範囲（拡大率18程度）までに拡大を制限する
        map.cameraZoomRange = MKMapView.CameraZoomRange(minCenterCoordinateDistance: 350)
        map.addOverlay(offlineOnly ? OfflineTileOverlay(store: tiles) : OnlineGSIStdOverlay(), level: .aboveLabels)
        if let bb = plan.route.boundingBox?.expanded(byMeters: 200) {
            let region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: bb.center.latitude, longitude: bb.center.longitude),
                                            span: MKCoordinateSpan(latitudeDelta: bb.maxLatitude - bb.minLatitude, longitudeDelta: bb.maxLongitude - bb.minLongitude))
            map.setRegion(region, animated: false)
        }
        if showsHeading { context.coordinator.startHeading(map) }
        #if DEBUG
        context.coordinator.stressObserver = NotificationCenter.default.addObserver(forName: .debugMapStress, object: nil, queue: .main) { [weak map] _ in
            guard let map else { return }
            if ProcessInfo.processInfo.arguments.contains("-memWarn") {
                // 静止した地図でメモリ警告を繰り返し、タイルが戻るかを見る
                Timer.scheduledTimer(withTimeInterval: 6, repeats: true) { _ in
                    print("[mapStress] memory warning")
                    UIApplication.shared.perform(Selector(("_performMemoryWarning")))
                }
                return
            }
            let route = plan.route.points.map { CLLocationCoordinate2D(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) }
            var i = 0
            Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak map] t in
                guard let map, i < 40 else { t.invalidate(); print("[mapStress] done"); return }
                let c = route[(i * 37) % route.count]
                let dist: Double = [600, 3000, 12000, 1500, 800, 25000, 5000][i % 7]
                map.setCamera(MKMapCamera(lookingAtCenter: c, fromDistance: dist, pitch: 0, heading: 0), animated: i % 2 == 0)
                print("[mapStress] step \(i) dist \(Int(dist))")
                i += 1
            }
        }
        #endif
        return map
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        coordinator.stopHeading()
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let key = "\(plan.route.points.count)-\(Int(plan.route.totalDistance))-\(plan.route.points.first?.coordinate.latitude ?? 0)-\(plan.waypoints.count)-\(Int((progress ?? 0) / 20))"
        if context.coordinator.key != key {
            context.coordinator.key = key
            map.removeOverlays(map.overlays.filter { $0 is MKPolyline })
            map.removeAnnotations(map.annotations.filter { !($0 is MKUserLocation) })
            let p = progress ?? 0
            let passed = plan.route.points.filter { $0.distance <= p }.map { CLLocationCoordinate2D(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) }
            let ahead = plan.route.points.filter { $0.distance >= p }.map { CLLocationCoordinate2D(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) }
            let casing = MKPolyline(coordinates: plan.route.points.map { CLLocationCoordinate2D(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) }, count: plan.route.points.count)
            casing.title = "casing"
            map.addOverlay(casing, level: .aboveLabels)
            if passed.count >= 2 { let l = MKPolyline(coordinates: passed, count: passed.count); l.title = "passed"; map.addOverlay(l, level: .aboveLabels) }
            if ahead.count >= 2 { let l = MKPolyline(coordinates: ahead, count: ahead.count); l.title = "ahead"; map.addOverlay(l, level: .aboveLabels) }
            for w in plan.waypoints {
                let a = MKPointAnnotation()
                a.coordinate = CLLocationCoordinate2D(latitude: w.coordinate.latitude, longitude: w.coordinate.longitude)
                a.title = w.name
                map.addAnnotation(a)
            }
            for j in plan.junctions where showsJunctions {
                let a = MKPointAnnotation()
                a.coordinate = CLLocationCoordinate2D(latitude: j.coordinate.latitude, longitude: j.coordinate.longitude)
                a.title = j.name ?? "分岐"
                a.subtitle = "junction"
                map.addAnnotation(a)
            }
        }
        map.userTrackingMode = follow ? .follow : .none
        // 初回と経路が変わったときは、経路全体が収まるように合わせる
        if !follow, context.coordinator.fittedKey != key.split(separator: "-").dropLast().joined(separator: "-") {
            context.coordinator.fittedKey = key.split(separator: "-").dropLast().joined(separator: "-")
            let coords = plan.route.points.map { CLLocationCoordinate2D(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) }
            if coords.count >= 2 {
                let rect = MKPolyline(coordinates: coords, count: coords.count).boundingMapRect
                DispatchQueue.main.async {
                    map.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 30 + max(map.safeAreaInsets.top, map.window?.safeAreaInsets.top ?? 0), left: 24, bottom: 30, right: 24), animated: false)
                }
            }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate, CLLocationManagerDelegate {
        #if DEBUG
        var stressObserver: NSObjectProtocol?
        #endif
        var key = ""
        var fittedKey = ""
        private var headingManager: CLLocationManager?
        private weak var headingMap: MKMapView?
        private var heading: CLHeading?
        private let cone = HeadingConeView()

        func startHeading(_ map: MKMapView) {
            guard CLLocationManager.headingAvailable() else { return }
            let m = CLLocationManager()
            m.delegate = self
            m.headingFilter = 3
            m.startUpdatingHeading()
            headingManager = m
            headingMap = map
        }

        func stopHeading() {
            headingManager?.stopUpdatingHeading()
            headingManager = nil
            cone.removeFromSuperview()
        }

        func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
            heading = newHeading
            updateCone()
        }

        func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool { false }

        /// 扇形の向き = 端末の方位 − 地図の回転。精度が悪いほど扇を広げ、方位が取れないときは消す
        private func updateCone() {
            guard let map = headingMap, let h = heading, h.headingAccuracy >= 0,
                  let dot = map.view(for: map.userLocation) else { cone.removeFromSuperview(); return }
            if cone.superview !== dot {
                cone.removeFromSuperview()
                dot.insertSubview(cone, at: 0)
            }
            cone.center = CGPoint(x: dot.bounds.midX, y: dot.bounds.midY)
            cone.spread = min(max(h.headingAccuracy * 2, 30), 100)
            let deg = (h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading) - map.camera.heading
            cone.transform = CGAffineTransform(rotationAngle: deg * .pi / 180)
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) { if heading != nil { updateCone() } }
        func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) { if heading != nil { updateCone() } }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let t = overlay as? MKTileOverlay { return MKTileOverlayRenderer(tileOverlay: t) }
            if let l = overlay as? MKPolyline {
                let r = MKPolylineRenderer(polyline: l)
                switch l.title {
                case "casing": r.strokeColor = .white; r.lineWidth = 9
                case "passed": r.strokeColor = UIColor(white: 0.65, alpha: 1); r.lineWidth = 5
                default: r.strokeColor = UIColor(white: 0.09, alpha: 1); r.lineWidth = 5
                }
                r.lineJoin = .round
                r.lineCap = .round
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard !(annotation is MKUserLocation) else { return nil }
            if (annotation.subtitle ?? nil) == "junction" {
                // 分岐は小さな点（経路を隠さない）
                let v = MKAnnotationView(annotation: annotation, reuseIdentifier: "j")
                let size: CGFloat = 9
                v.image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { _ in
                    UIColor.white.setFill(); UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: size, height: size)).fill()
                    UIColor(white: 0.09, alpha: 1).setFill(); UIBezierPath(ovalIn: CGRect(x: 2, y: 2, width: size - 4, height: size - 4)).fill()
                }
                v.displayPriority = .defaultLow
                return v
            }
            let v = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "p")
            v.markerTintColor = UIColor(white: 0.09, alpha: 1)
            v.glyphImage = UIImage(systemName: "mappin")
            v.titleVisibility = .visible
            v.displayPriority = .required
            return v
        }
    }
}

/// 地名の確認用の地図（Apple マップ。計画作成中は通信できる前提）。
/// 選んだ地点を番号付きの黒いピンで順に点線で結び、決まっていない地点・推定の地点の候補を灰色のピンで表示する。
/// 灰色のピンを押すと、その地点の候補として選ぶ
struct PlacePickMapView: UIViewRepresentable {
    struct Pin: Hashable {
        /// place は地点の順番、index は候補の番号
        enum Kind: Hashable { case stop(Int), candidate(place: Int, index: Int) }
        var kind: Kind
        var coordinate: Coordinate
        var title: String
    }
    let pins: [Pin]
    var onSelect: ((Int, Int) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.pointOfInterestFilter = .excludingAll
        map.showsScale = true
        map.addOverlay(OnlineGSIStdOverlay(), level: .aboveLabels)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.onSelect = onSelect
        guard context.coordinator.pins != pins else { return }
        context.coordinator.pins = pins
        map.removeAnnotations(map.annotations)
        map.removeOverlays(map.overlays.filter { $0 is MKPolyline })
        map.addAnnotations(pins.map(PinAnnotation.init))
        let stops = pins.compactMap { p -> (Int, Coordinate)? in if case .stop(let i) = p.kind { (i, p.coordinate) } else { nil } }.sorted { $0.0 < $1.0 }
        if stops.count >= 2 {
            let cs = stops.map { CLLocationCoordinate2D(latitude: $0.1.latitude, longitude: $0.1.longitude) }
            map.addOverlay(MKPolyline(coordinates: cs, count: cs.count))
        }
        // 表示範囲：選んだ地点と、その周辺（20km以内）の候補。地点が無ければ全候補。候補が変わったときだけ合わせ直す
        let fitKey = pins.map { "\($0.kind)" }.sorted().joined()
        if context.coordinator.fitKey != fitKey {
            context.coordinator.fitKey = fitKey
            let anchors = stops.map(\.1)
            let fit = pins.filter { p in
                if case .stop = p.kind { return true }
                return anchors.isEmpty || anchors.contains { Geo.distance($0, p.coordinate) < 20_000 }
            }
            let rect = (fit.isEmpty ? pins : fit).reduce(MKMapRect.null) { r, p in
                let pt = MKMapPoint(CLLocationCoordinate2D(latitude: p.coordinate.latitude, longitude: p.coordinate.longitude))
                return r.union(MKMapRect(x: pt.x - 400, y: pt.y - 400, width: 800, height: 800))
            }
            if !rect.isNull {
                DispatchQueue.main.async {
                    // 上端はステータスバーの下に入るので、その分も空ける
                    map.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 44 + max(map.safeAreaInsets.top, map.window?.safeAreaInsets.top ?? 0), left: 30, bottom: 24, right: 30), animated: false)
                }
            }
        }
    }

    final class PinAnnotation: NSObject, MKAnnotation {
        let pin: Pin
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: pin.coordinate.latitude, longitude: pin.coordinate.longitude) }
        var title: String? { pin.title }
        init(_ pin: Pin) { self.pin = pin }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var pins: [Pin] = []
        var fitKey = ""
        var onSelect: ((Int, Int) -> Void)?

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let t = overlay as? MKTileOverlay { return MKTileOverlayRenderer(tileOverlay: t) }
            guard let l = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let r = MKPolylineRenderer(polyline: l)
            r.strokeColor = UIColor(white: 0.09, alpha: 1)
            r.lineWidth = 2
            r.lineDashPattern = [6, 5]
            return r
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let a = annotation as? PinAnnotation else { return nil }
            let v = MKMarkerAnnotationView(annotation: a, reuseIdentifier: "pin")
            v.titleVisibility = .visible
            switch a.pin.kind {
            case .stop(let i):
                v.glyphText = "\(i + 1)"
                v.markerTintColor = UIColor(white: 0.09, alpha: 1)
                v.displayPriority = .required
                v.zPriority = .max
            case .candidate(let place, _):
                v.glyphText = "\(place + 1)"
                v.markerTintColor = UIColor(white: 0.66, alpha: 1)
                v.displayPriority = .defaultHigh
            }
            return v
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            guard let a = view.annotation as? PinAnnotation else { return }
            mapView.deselectAnnotation(a, animated: false)
            if case .candidate(let place, let index) = a.pin.kind { onSelect?(place, index) }
        }
    }
}

#if DEBUG
extension Notification.Name { static let debugMapStress = Notification.Name("debugMapStress") }
#endif

/// 現在地の点から進行方向へ広がる扇形（Google マップ等と同様の向きの表示）
final class HeadingConeView: UIView {
    var spread: Double = 40 { didSet { if abs(oldValue - spread) > 1 { setNeedsDisplay() } } }
    private let radius: CGFloat = 44

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 88, height: 88))
        isOpaque = false
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let half = spread / 2 * .pi / 180
        // 上（北）を0度として扇を描く
        let path = UIBezierPath()
        path.move(to: c)
        path.addArc(withCenter: c, radius: radius, startAngle: -.pi / 2 - half, endAngle: -.pi / 2 + half, clockwise: true)
        path.close()
        ctx.saveGState()
        path.addClip()
        let tint = tintColor ?? .systemBlue
        let colors = [tint.withAlphaComponent(0.45).cgColor, tint.withAlphaComponent(0).cgColor] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: radius, options: [])
        }
        ctx.restoreGState()
    }
}
