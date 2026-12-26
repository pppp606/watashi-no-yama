import SeriesShared
import Charts
import MapKit
import SwiftUI
import WatashiCore
import WatashiServices
import WatashiUI

/// 終了した登山の詳細：実際のGPS軌跡にもとづく地図・標高図・時間・上り下り・距離
struct HikeRecordView: View {
    let model: AppModel
    let session: SessionRecord
    @State private var summary: TrackSummary?
    @State private var plan: HikePlanData?
    @State private var loaded = false
    @State private var axis: ProfileAxis = .clock

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                WSection {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.planTitle).font(.system(.title2).weight(.bold)).fixedSize(horizontal: false, vertical: true)
                        Text(dateLine).font(WFont.caption).foregroundStyle(WColor.secondary)
                    }
                }
                if let s = summary, s.points.count >= 2 {
                    content(s)
                } else if loaded {
                    WSection(showsRule: false) { Text("記録なし").font(WFont.item) }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, WSpace.xl)
                }
            }
            .wScreen()
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .onAppear { SeriesLog.screen("record") }
    }

    @ViewBuilder
    private func content(_ s: TrackSummary) -> some View {
        WSection {
            VStack(alignment: .leading, spacing: WSpace.m) {
                MetricsBlock(time: HikeFormat.duration(s.elapsedSeconds),
                             side: .init(label: "歩行 / 停止", value: "\(HikeFormat.duration(s.movingSeconds)) / \(HikeFormat.duration(s.stoppedSeconds))"),
                             elevation: s.elevationSource == .none || s.profile.quality == .unavailable ? "不明" : "\(Int(s.ascent))m / \(Int(s.descent))m",
                             elevationNote: elevationNote(s),
                             distance: HikeFormat.distance(s.distance))
                if s.elevationSource == .none || s.profile.quality == .unavailable {
                    WNotice("標高なし", symbol: "exclamationmark.triangle")
                } else {
                    TrackChartView(summary: s, axis: axis)
                        .contentShape(Rectangle())
                        .onTapGesture { axis = axis.next }
                        .padding(.horizontal, 6)
                        .wBleed()
                        .accessibilityHint("タッチで横軸を切り替え")
                }
            }
        }
        VStack(alignment: .leading, spacing: WSpace.s) {
            RecordMapView(track: s.coordinates, plannedRoute: plan?.route.coordinates ?? [], tiles: model.tiles)
                .frame(height: 420)
                .wBleed()
            HStack(spacing: WSpace.m) {
                legend(WColor.ink, "実際")
                if plan != nil { legend(WColor.quiet, "予定") }
            }
            .font(WFont.fine)
            .foregroundStyle(WColor.secondary)
        }
        .padding(.vertical, WSpace.m)
    }

    private var dateLine: String {
        let day = session.startedAt.formatted(.dateTime.year().month().day().weekday(.abbreviated))
        let end = summary?.end ?? session.endedAt
        return "\(day)　\(HikeFormat.clock(summary?.start ?? session.startedAt))–\(end.map { HikeFormat.clock($0) } ?? "")"
    }

    private func elevationNote(_ s: TrackSummary) -> String? {
        switch s.elevationSource {
        case .gps: "GPSの高度"
        case .mixed: "一部GPSの高度"
        case .dem, .none: nil
        }
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(color).frame(width: 16, height: 4)
            Text(text)
        }
    }

    private func load() async {
        guard !loaded else { return }
        let (fixes, p) = model.recordData(for: session)
        let sampler = AppModel.demElevation(model.tiles)
        let s = await Task.detached(priority: .userInitiated) { TrackSummary(fixes: fixes, elevation: sampler) }.value
        summary = s
        plan = p
        loaded = true
        SeriesLog.event("record.loaded", ["fixes": .int(fixes.count), "points": .int(s.points.count), "hasPlan": .bool(p != nil)])
    }
}

/// 実際の軌跡の標高図。横軸は時刻・経過時間・距離（タッチで切り替え）
struct TrackChartView: View {
    struct Point: Identifiable {
        let id: Int
        let x: Double
        let elevation: Double
    }
    let summary: TrackSummary
    let axis: ProfileAxis
    var height: CGFloat = 170

    private var start: Date { summary.start ?? Date() }

    private var points: [Point] {
        let p = summary.profile
        let step = max(1, p.count / 200)
        return stride(from: 0, to: p.count, by: step).compactMap { i in
            x(distance: p.distances[i]).map { Point(id: i, x: $0, elevation: p.smoothed[i]) }
        } + (p.distances.last.flatMap { d in x(distance: d).map { [Point(id: p.count, x: $0, elevation: p.smoothed.last ?? 0)] } } ?? [])
    }

    private func x(distance d: Double) -> Double? {
        switch axis {
        case .distance: d / 1000
        case .clock, .duration: summary.time(atDistance: d).map { $0.timeIntervalSince(start) / 60 }
        }
    }

    var body: some View {
        let pts = points
        let minE = pts.map(\.elevation).min() ?? 0
        let maxE = pts.map(\.elevation).max() ?? 100
        let pad = max(30, (maxE - minE) * 0.15)
        let x0 = pts.first?.x ?? 0, x1 = max((pts.last?.x ?? 1), x0 + 1)
        // 端の目盛りの文字が切れないよう少し余白をとる
        let lo = x0 - (x1 - x0) * 0.03, hi = x1 + (x1 - x0) * 0.03
        Chart {
            ForEach(pts) { p in
                AreaMark(x: .value("x", p.x), yStart: .value("下限", minE - pad), yEnd: .value("標高", p.elevation))
                    .foregroundStyle(Color(white: 0.925))
            }
            ForEach(pts) { p in
                LineMark(x: .value("x", p.x), y: .value("標高", p.elevation))
                    .foregroundStyle(WColor.ink)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            }
        }
        .chartYScale(domain: (minE - pad)...(maxE + pad))
        .chartXScale(domain: lo...hi)
        .chartXAxis {
            AxisMarks(values: xTicks(lo: lo, hi: hi)) { v in
                AxisGridLine().foregroundStyle(WColor.rule)
                AxisValueLabel {
                    if let x = v.as(Double.self) {
                        Text(label(x)).font(.system(size: 10).weight(axis == .clock ? .semibold : .regular))
                            .foregroundStyle(axis == .clock ? WColor.ink : WColor.secondary)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: ElevationChartView.yTicks(lo: minE - pad, hi: maxE + pad)) { v in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3])).foregroundStyle(WColor.rule)
                AxisValueLabel { if let e = v.as(Double.self) { Text("\(Int(e))m").font(.system(size: 9)).foregroundStyle(WColor.secondary) } }
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("標高断面図（\(axis.label)）")
        .accessibilityValue("最高 約\(Int(maxE))メートル、最低 約\(Int(minE))メートル")
    }

    /// 時刻はちょうどの時刻、経過時間はちょうどの時間、距離はきりのよいkmに目盛りを置く（6本以下）
    private func xTicks(lo: Double, hi: Double) -> [Double] {
        let span = hi - lo
        switch axis {
        case .distance:
            let step = [0.5, 1, 2, 5, 10].first { span / $0 <= 6 } ?? 20
            return stride(from: (lo / step).rounded(.up) * step, through: hi, by: step).map { $0 }
        case .duration:
            let step = [15.0, 30, 60, 120, 180].first { span / $0 <= 6 } ?? 240
            return stride(from: (lo / step).rounded(.up) * step, through: hi, by: step).map { $0 }
        case .clock:
            let base = start.timeIntervalSince(JapaneseHolidays.calendar.startOfDay(for: start)) / 60
            let step = [15.0, 30, 60, 120, 180].first { span / $0 <= 6 } ?? 240
            return stride(from: ((base + lo) / step).rounded(.up) * step - base, through: hi, by: step).map { $0 }
        }
    }

    private func label(_ x: Double) -> String {
        switch axis {
        case .distance: String(format: x < 10 ? "%.1fkm" : "%.0fkm", x)
        case .duration: x <= 0 ? "0分" : HikeFormat.duration(x * 60)
        case .clock: HikeFormat.clock(start.addingTimeInterval(x * 60))
        }
    }
}

/// 過去の登山の地図：保存済みの地理院タイルに、予定ルート（灰）と実際の軌跡（黒）を重ねる
struct RecordMapView: UIViewRepresentable {
    let track: [Coordinate]
    let plannedRoute: [Coordinate]
    let tiles: TileStore

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.pointOfInterestFilter = .excludingAll
        map.showsCompass = true
        map.showsScale = true
        map.cameraZoomRange = MKMapView.CameraZoomRange(minCenterCoordinateDistance: 350)
        map.addOverlay(OfflineTileOverlay(store: tiles), level: .aboveLabels)
        func line(_ cs: [Coordinate], _ title: String) {
            guard cs.count >= 2 else { return }
            let l = MKPolyline(coordinates: cs.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }, count: cs.count)
            l.title = title
            map.addOverlay(l, level: .aboveLabels)
        }
        line(plannedRoute, "plan")
        line(track, "casing")
        line(track, "track")
        if let first = track.first, let last = track.last {
            for (c, t) in [(first, "start"), (last, "end")] {
                let a = MKPointAnnotation()
                a.coordinate = CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude)
                a.subtitle = t
                map.addAnnotation(a)
            }
        }
        let rect = map.overlays.compactMap { $0 as? MKPolyline }.reduce(MKMapRect.null) { $0.union($1.boundingMapRect) }
        if !rect.isNull {
            DispatchQueue.main.async {
                map.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 30, left: 24, bottom: 30, right: 24), animated: false)
            }
        }
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {}

    final class Coordinator: NSObject, MKMapViewDelegate {
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let t = overlay as? MKTileOverlay { return MKTileOverlayRenderer(tileOverlay: t) }
            guard let l = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let r = MKPolylineRenderer(polyline: l)
            switch l.title {
            case "plan": r.strokeColor = UIColor(white: 0.65, alpha: 0.9); r.lineWidth = 7
            case "casing": r.strokeColor = .white; r.lineWidth = 6
            default: r.strokeColor = UIColor(white: 0.09, alpha: 1); r.lineWidth = 3
            }
            r.lineJoin = .round
            r.lineCap = .round
            return r
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard !(annotation is MKUserLocation) else { return nil }
            // 始点は白抜き、終点は黒の点
            let isStart = (annotation.subtitle ?? nil) == "start"
            let v = MKAnnotationView(annotation: annotation, reuseIdentifier: isStart ? "s" : "e")
            let size: CGFloat = 12
            v.image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { _ in
                UIColor(white: 0.09, alpha: 1).setFill(); UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: size, height: size)).fill()
                (isStart ? UIColor.white : UIColor(white: 0.09, alpha: 1)).setFill()
                UIBezierPath(ovalIn: CGRect(x: 3, y: 3, width: size - 6, height: size - 6)).fill()
            }
            v.accessibilityLabel = isStart ? "開始" : "終了"
            return v
        }
    }
}
