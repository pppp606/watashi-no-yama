import SeriesShared
import CoreLocation
import Foundation
import UIKit
import WatashiCore

/// 位置取得。登山中のみ動作し、測位頻度は LocationPolicy で自動調整する（低消費電力が既定の動作）
@MainActor
final class LocationService: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published private(set) var accuracyAuthorization: CLAccuracyAuthorization = .fullAccuracy
    @Published private(set) var servicesEnabled = true
    @Published private(set) var isRunning = false
    @Published private(set) var currentPolicy: LocationPolicy?
    @Published private(set) var lastError: String?
    /// 利用状況ログに書いた最後の測位エラー（同じエラーが続くときは一度だけ書く）
    private var loggedErrorCode: Int?

    var onFix: ((LocationFix) -> Void)?

    private let manager = CLLocationManager()
    private var backgroundSession: CLBackgroundActivitySession?

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .fitness
        manager.pausesLocationUpdatesAutomatically = false
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 10
        authorization = manager.authorizationStatus
        accuracyAuthorization = manager.accuracyAuthorization
    }

    /// 通知や記録を保証できない状態の説明（隠さず表示する）
    var limitations: [String] {
        var out: [String] = []
        if !servicesEnabled { out.append("位置情報オフ") }
        switch authorization {
        case .denied: out.append("位置情報 不許可")
        case .restricted: out.append("位置情報 制限")
        case .notDetermined: out.append("位置情報 未設定")
        default: break
        }
        if accuracyAuthorization == .reducedAccuracy { out.append("正確な位置情報オフ：逸脱・分岐判定不可") }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { out.append("低電力モード：測位・通知が遅れる") }
        if UIApplication.shared.backgroundRefreshStatus != .available { out.append("バックグラウンド更新 制限") }
        return out
    }

    func requestPermission() {
        manager.requestWhenInUseAuthorization()
    }

    func start() {
        guard !isRunning else { return }
        servicesEnabled = CLLocationManager.locationServicesEnabled()
        if authorization == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        // 前面で開始したセッションを画面ロック中も維持する
        backgroundSession = CLBackgroundActivitySession()
        manager.startUpdatingLocation()
        // 強制終了以外でアプリが終了した場合の再起動のきっかけ（精度は低い）
        if CLLocationManager.significantLocationChangeMonitoringAvailable() { manager.startMonitoringSignificantLocationChanges() }
        isRunning = true
    }

    /// 登山終了時：位置取得を完全に停止する
    func stop() {
        manager.stopUpdatingLocation()
        manager.stopMonitoringSignificantLocationChanges()
        manager.allowsBackgroundLocationUpdates = false
        backgroundSession?.invalidate()
        backgroundSession = nil
        isRunning = false
        currentPolicy = nil
    }

    func apply(_ policy: LocationPolicy) {
        guard isRunning, policy != currentPolicy else { return }
        currentPolicy = policy
        switch policy.accuracy {
        case .best: manager.desiredAccuracy = kCLLocationAccuracyBest
        case .tenMeters: manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        case .hundredMeters: manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        }
        manager.distanceFilter = policy.distanceFilter
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        let acc = manager.accuracyAuthorization
        SeriesLog.event("location.auth", ["status": .int(Int(status.rawValue)), "fullAccuracy": .bool(acc == .fullAccuracy)])
        Task { @MainActor in
            self.authorization = status
            self.accuracyAuthorization = acc
            self.servicesEnabled = CLLocationManager.locationServicesEnabled()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let fixes = locations.map { l in
            LocationFix(coordinate: Coordinate(latitude: l.coordinate.latitude, longitude: l.coordinate.longitude),
                        horizontalAccuracy: l.horizontalAccuracy,
                        altitude: l.verticalAccuracy >= 0 ? l.altitude : nil,
                        verticalAccuracy: l.verticalAccuracy >= 0 ? l.verticalAccuracy : nil,
                        timestamp: l.timestamp,
                        course: l.courseAccuracy >= 0 && l.course >= 0 ? l.course : nil,
                        speed: l.speedAccuracy >= 0 && l.speed >= 0 ? l.speed : nil)
        }
        Task { @MainActor in
            self.lastError = nil
            self.loggedErrorCode = nil
            for f in fixes { self.onFix?(f) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let code = (error as NSError).code
        let kind = SeriesLog.kind(of: error)
        let msg: String
        if let e = error as? CLError, e.code == .locationUnknown { msg = "現在地を取得できません（再試行中）" }
        else if let e = error as? CLError, e.code == .denied { msg = "位置情報の利用が許可されていません" }
        else { msg = error.localizedDescription }
        Task { @MainActor in
            self.lastError = msg
            if self.loggedErrorCode != code { self.loggedErrorCode = code; SeriesLog.error("location", nil, ["kind": .tag(of: kind)]) }
        }
    }
}
