import Foundation
import CoreLocation
import CoreMotion
import UIKit
import UserNotifications
import MichifudeCore

struct AlertItem: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

// 仕様: docs/spec/raw-logger.md#1-記録セッション
/// OS のセンサー(位置・モーション・気圧・歩数)と MichifudeCore の RecordingEngine・LogStore をつなぐ。
/// すべてメインスレッドで動かす(センサーのコールバックを main キューで受ける)。
final class RecorderService: NSObject, ObservableObject {
    // MARK: 設定(UserDefaults に保存)
    // 仕様: 初回の既定は「乗り物」。2回目以降は前回選んだモード
    @Published var selectedMode: RecordingMode {
        didSet { UserDefaults.standard.set(selectedMode.rawValue, forKey: "mode") }
    }
    @Published var selectedPreset: Preset {
        didSet { UserDefaults.standard.set(selectedPreset.rawValue, forKey: "preset") }
    }
    // 仕様: IMU 記録の既定はオフ
    @Published var imuEnabled: Bool {
        didSet { UserDefaults.standard.set(imuEnabled, forKey: "imu") }
    }
    @Published var exportFormat: ExportFormat {
        didSet { UserDefaults.standard.set(exportFormat.rawValue, forKey: "exportFormat") }
    }

    // MARK: 画面に出す状態
    @Published private(set) var isRecording = false
    @Published private(set) var isStandby = false
    @Published private(set) var currentMode: EffectiveMode = .vehicle
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var distanceMeters: Double = 0
    @Published private(set) var speedKmh: Double?
    @Published private(set) var horizontalAccuracy: Double?
    @Published private(set) var freeBytes: Int64?
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published private(set) var sessions: [SessionMeta] = []
    @Published var incompleteSession: SessionMeta?
    @Published var alert: AlertItem?
    /// 地図タブがライブ表示するための更新カウンタ(地図タブを開いている間だけ増える)
    @Published private(set) var liveMapVersion = 0

    /// 地図タブが表示中か / アプリが前面か。どちらかが偽なら地図の描画更新をしない(仕様 §8.2)
    var mapTabVisible = false
    var appIsActive = true

    let store: LogStore
    private(set) var livePath: [CLLocationCoordinate2D] = []

    private let manager = CLLocationManager()
    private let motion = CMMotionManager()
    private let activityManager = CMMotionActivityManager()
    private let altimeter = CMAltimeter()
    private let pedometer = CMPedometer()

    private var engine: RecordingEngine?
    private var writer: SessionWriter?
    private var timer: Timer?
    private var startUTC: Double = 0
    private var startUptime: Double = 0
    private var bootUTC: Double = 0
    private var tickCount = 0
    private var gpsActive = false
    private var pendingStart = false
    private var accelWindow: [Double] = []
    private var motionHits: [Bool] = []
    private var imuRunning = false

    override init() {
        let d = UserDefaults.standard
        selectedMode = RecordingMode(rawValue: d.string(forKey: "mode") ?? "") ?? .vehicle
        selectedPreset = Preset(rawValue: d.string(forKey: "preset") ?? "") ?? .powerSaving
        imuEnabled = d.bool(forKey: "imu")
        exportFormat = ExportFormat(rawValue: d.string(forKey: "exportFormat") ?? "") ?? .gpx
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        store = LogStore(root: docs.appendingPathComponent("Sessions", isDirectory: true))
        super.init()
        manager.delegate = self
        authorization = manager.authorizationStatus
        reloadSessions()
        incompleteSession = store.incompleteSessions().first
        freeBytes = Self.freeDiskBytes()
        UIDevice.current.isBatteryMonitoringEnabled = true
        // 低電池・容量不足の通知用。走行中に許可ダイアログが出ないよう、記録していない起動時に求める
        #if !DEBUG
        requestNotificationPermission()
        #else
        if ProcessInfo.processInfo.environment["MICHIFUDE_AUTOSTART"] == nil { requestNotificationPermission() }
        #endif
        #if DEBUG
        // シミュレーターでの動作確認用: 環境変数 MICHIFUDE_AUTOSTART があれば起動直後に記録を開始する
        if let m = ProcessInfo.processInfo.environment["MICHIFUDE_AUTOSTART"] {
            if let mode = RecordingMode(rawValue: m) { selectedMode = mode }
            DispatchQueue.main.async { [weak self] in self?.start() }
        }
        #endif
    }

    func reloadSessions() { sessions = store.listSummaries() }

    // MARK: - 開始 / 停止

    func start() {
        guard !isRecording else { return }
        switch authorization {
        case .denied, .restricted:
            alert = AlertItem(title: "位置情報が許可されていません",
                              message: "記録には位置情報が必要です。「設定」アプリで、このアプリの位置情報を許可してください。")
            return
        case .notDetermined:
            pendingStart = true
            manager.requestWhenInUseAuthorization()
            return
        case .authorizedWhenInUse:
            // 仕様 §5: 「常に許可」への変更を案内する(記録は開始する)
            manager.requestAlwaysAuthorization()
            alert = AlertItem(title: "「常に許可」をおすすめします",
                              message: "画面を消している間も記録するには、位置情報を「常に許可」にしてください。「設定」タブから変更できます。")
        default: break
        }
        beginSession()
    }

    private func beginSession() {
        let mode = selectedMode
        let preset = selectedPreset
        let imu = imuEnabled
        let nowUTC = Date().timeIntervalSince1970
        startUTC = nowUTC
        startUptime = ProcessInfo.processInfo.systemUptime
        bootUTC = nowUTC - startUptime

        let engine = RecordingEngine(requestedMode: mode, preset: preset, imuEnabled: imu,
                                     clock: EngineClock { Self.nowStamp() })
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        var meta = SessionMeta(id: LogStore.makeID(), name: df.string(from: Date()), startUTC: nowUTC,
                               requestedMode: mode, initialMode: engine.mode, preset: preset, imuEnabled: imu,
                               device: Self.deviceIdentifier(), osVersion: UIDevice.current.systemVersion,
                               appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")
        // 仕様 §2: 端末が対応しない種別は欠損として、メタ情報に記載する
        if !CMAltimeter.isRelativeAltitudeAvailable() { meta.unrecordedKinds.append("barometer") }
        if !CMPedometer.isStepCountingAvailable() { meta.unrecordedKinds.append("pedometer") }
        if !CMMotionActivityManager.isActivityAvailable() { meta.unrecordedKinds.append("activity") }
        if imu && !motion.isDeviceMotionAvailable { meta.unrecordedKinds.append("imu") }

        do {
            writer = try store.createSession(meta: meta)
        } catch {
            alert = AlertItem(title: "記録を開始できません", message: "ログの保存先を作成できませんでした。\(error.localizedDescription)")
            return
        }
        self.engine = engine
        engine.delegate = self
        livePath = []
        currentMode = engine.mode
        distanceMeters = 0; elapsed = 0; speedKmh = nil; horizontalAccuracy = nil
        isStandby = false
        isRecording = true
        tickCount = 0

        manager.allowsBackgroundLocationUpdates = true
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        startPassiveSensors()
        engine.start()

        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.onTick() }
        RunLoop.main.add(timer!, forMode: .common)
    }

    func stop(reason: EndReason = .userStopped) {
        guard isRecording, let engine, let writer else { return }
        timer?.invalidate(); timer = nil
        engine.finish()
        stopAllSensors()
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
        do {
            try writer.finish(endUTC: Date().timeIntervalSince1970, reason: reason,
                              distanceMeters: engine.distanceMeters, modeSeconds: engine.modeSeconds)
        } catch {
            alert = AlertItem(title: "保存に失敗しました", message: error.localizedDescription)
        }
        self.engine = nil
        self.writer = nil
        isRecording = false
        isStandby = false
        gpsActive = false
        reloadSessions()
        freeBytes = Self.freeDiskBytes()
    }

    // MARK: - 未完了セッション(仕様 §5)

    func finishIncomplete(_ meta: SessionMeta) {
        _ = try? store.recoverAndFinish(id: meta.id)
        incompleteSession = nil
        reloadSessions()
    }

    func discardIncomplete(_ meta: SessionMeta) {
        try? store.delete(id: meta.id)
        incompleteSession = nil
        reloadSessions()
    }

    func delete(_ meta: SessionMeta) {
        try? store.delete(id: meta.id)
        reloadSessions()
        freeBytes = Self.freeDiskBytes()
    }

    // MARK: - 1 秒ごと

    private func onTick() {
        guard let engine, let writer else { return }
        engine.tick()
        writer.flushIfNeeded(nowT: ProcessInfo.processInfo.systemUptime)
        tickCount += 1
        if tickCount % 10 == 0 {
            freeBytes = Self.freeDiskBytes()
            let level = UIDevice.current.batteryLevel
            engine.handle(batteryLevel: level < 0 ? nil : Double(level), freeBytes: freeBytes)
        }
        guard isRecording else { return }
        // 画面が見えているときだけ表示用の状態を更新する(仕様 §4: 画面オフ中は更新しない)
        guard appIsActive else { return }
        elapsed = Date().timeIntervalSince1970 - startUTC
        distanceMeters = engine.distanceMeters
        isStandby = engine.isStandby
        currentMode = engine.mode
        horizontalAccuracy = engine.lastHorizontalAccuracy
        speedKmh = engine.lastSpeed.map { $0 * 3.6 }
        if mapTabVisible, tickCount % 5 == 0 { liveMapVersion += 1 }
    }

    /// 前面に戻ったときに表示を最新にする
    func refreshDisplay() {
        guard isRecording, let engine else { return }
        elapsed = Date().timeIntervalSince1970 - startUTC
        distanceMeters = engine.distanceMeters
        isStandby = engine.isStandby
        currentMode = engine.mode
        liveMapVersion += 1
    }

    // MARK: - センサー

    private func startPassiveSensors() {
        if CMMotionActivityManager.isActivityAvailable() {
            activityManager.startActivityUpdates(to: .main) { [weak self] a in
                guard let self, let a, let engine = self.engine else { return }
                let s = Self.activitySample(a)
                self.writer?.append(s)
                engine.handle(activity: s)
            }
        }
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] d, _ in
                guard let self, let d else { return }
                self.writer?.append(BarometerSample(t: d.timestamp, utc: self.bootUTC + d.timestamp,
                                                    pressureKPa: d.pressure.doubleValue,
                                                    relativeAltitudeM: d.relativeAltitude.doubleValue))
            }
        }
        if CMPedometer.isStepCountingAvailable() {
            pedometer.startUpdates(from: Date()) { [weak self] d, _ in
                guard let self, let d else { return }
                DispatchQueue.main.async {
                    self.writer?.append(PedometerSample(t: ProcessInfo.processInfo.systemUptime,
                                                        utc: d.endDate.timeIntervalSince1970,
                                                        steps: d.numberOfSteps.intValue,
                                                        distanceM: d.distance?.doubleValue,
                                                        floorsAscended: d.floorsAscended?.intValue,
                                                        floorsDescended: d.floorsDescended?.intValue))
                }
            }
        }
    }

    private func stopAllSensors() {
        activityManager.stopActivityUpdates()
        altimeter.stopRelativeAltitudeUpdates()
        pedometer.stopUpdates()
        stopIMU()
        stopMotionWatch()
    }

    private func startIMU(hz: Int) {
        guard motion.isDeviceMotionAvailable else { return }
        if imuRunning { motion.stopDeviceMotionUpdates() }
        motion.deviceMotionUpdateInterval = 1.0 / Double(max(1, hz))
        let frames = CMMotionManager.availableAttitudeReferenceFrames()
        let frame: CMAttitudeReferenceFrame = frames.contains(.xMagneticNorthZVertical)
            ? .xMagneticNorthZVertical : .xArbitraryCorrectedZVertical
        motion.startDeviceMotionUpdates(using: frame, to: .main) { [weak self] dm, _ in
            guard let self, let dm else { return }
            let q = dm.attitude.quaternion
            let m = dm.magneticField
            let hasMag = m.accuracy != .uncalibrated
            self.writer?.append(IMUSample(
                t: dm.timestamp, utc: self.bootUTC + dm.timestamp,
                ax: dm.userAcceleration.x + dm.gravity.x, ay: dm.userAcceleration.y + dm.gravity.y,
                az: dm.userAcceleration.z + dm.gravity.z,
                rx: dm.rotationRate.x, ry: dm.rotationRate.y, rz: dm.rotationRate.z,
                qx: q.x, qy: q.y, qz: q.z, qw: q.w,
                mx: hasMag ? m.field.x : nil, my: hasMag ? m.field.y : nil, mz: hasMag ? m.field.z : nil,
                magAccuracy: Int(m.accuracy.rawValue)))
        }
        imuRunning = true
    }

    private func stopIMU() {
        if imuRunning { motion.stopDeviceMotionUpdates(); imuRunning = false }
    }

    /// 待機中の発進検知。加速度の揺れが続いたら動いたとみなす(しきい値は初期値)
    private func startMotionWatch() {
        guard motion.isAccelerometerAvailable else { return }
        accelWindow.removeAll(); motionHits.removeAll()
        motion.accelerometerUpdateInterval = 0.1
        motion.startAccelerometerUpdates(to: .main) { [weak self] d, _ in
            guard let self, let a = d?.acceleration else { return }
            let mag = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
            self.accelWindow.append(mag)
            if self.accelWindow.count > 10 { self.accelWindow.removeFirst() }
            let mean = self.accelWindow.reduce(0, +) / Double(self.accelWindow.count)
            self.motionHits.append(abs(mag - mean) > 0.05)
            if self.motionHits.count > 5 { self.motionHits.removeFirst() }
            if self.motionHits.filter({ $0 }).count >= 3 {
                self.motionHits.removeAll()
                self.engine?.handleMotionDetected()
            }
        }
    }

    private func stopMotionWatch() {
        motion.stopAccelerometerUpdates()
    }

    // MARK: - 補助

    static func nowStamp() -> Stamp {
        Stamp(t: ProcessInfo.processInfo.systemUptime, utc: Date().timeIntervalSince1970)
    }

    static func freeDiskBytes() -> Int64? {
        let v = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage
    }

    static func deviceIdentifier() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafePointer(to: &info.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }

    static func activitySample(_ a: CMMotionActivity) -> ActivitySample {
        let kind: ActivityKind
        if a.automotive { kind = .automotive }
        else if a.cycling { kind = .cycling }
        else if a.running { kind = .running }
        else if a.walking { kind = .walking }
        else if a.stationary { kind = .stationary }
        else { kind = .unknown }
        let conf: ActivityConfidence
        switch a.confidence { case .low: conf = .low; case .medium: conf = .medium; case .high: conf = .high; @unknown default: conf = .low }
        let age = Date().timeIntervalSince(a.startDate)
        return ActivitySample(t: ProcessInfo.processInfo.systemUptime - age,
                              utc: a.startDate.timeIntervalSince1970, kind: kind, confidence: conf)
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

// MARK: - 位置情報
extension RecorderService: CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
        if pendingStart, authorization == .authorizedWhenInUse || authorization == .authorizedAlways {
            pendingStart = false
            start()
        } else if authorization == .denied || authorization == .restricted {
            pendingStart = false
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // 待機中の低精度測位(アプリを生かすためだけの更新)は記録しない
        guard gpsActive, let engine else { return }
        for l in locations {
            // 記録開始前にキャッシュされていた古い位置は使わない
            if l.timestamp.timeIntervalSince1970 < startUTC - 2 { continue }
            let age = Date().timeIntervalSince(l.timestamp)
            let s = LocationSample(t: ProcessInfo.processInfo.systemUptime - age,
                                   utc: l.timestamp.timeIntervalSince1970,
                                   lat: l.coordinate.latitude, lon: l.coordinate.longitude, alt: l.altitude,
                                   hAcc: l.horizontalAccuracy, vAcc: l.verticalAccuracy,
                                   speed: l.speed, speedAcc: l.speedAccuracy,
                                   course: l.course, courseAcc: l.courseAccuracy)
            engine.handle(location: s)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // 一時的な失敗は無視する(測位が回復すれば更新が再開する)
    }
}

// MARK: - エンジンからの指示
extension RecorderService: RecordingEngineDelegate {
    func engine(setLocationUpdating on: Bool, settings: ModeSettings) {
        if on {
            manager.desiredAccuracy = settings.accuracy == .best ? kCLLocationAccuracyBest : kCLLocationAccuracyNearestTenMeters
            // 待機判定には全レコードが必要なため、OS のフィルターは使わない。最小移動距離は保存の条件(RecordingEngine)
            manager.distanceFilter = kCLDistanceFilterNone
            manager.activityType = (self.engine?.mode ?? currentMode) == .vehicle ? .automotiveNavigation : .fitness
            gpsActive = true
        } else {
            // GPS を止める。ただし位置の更新自体を止めるとバックグラウンドで一時停止され、
            // 待機中の動き検知・定期確認が動かなくなる。そのため低精度(GPS を使わない)測位に切り替えて
            // アプリを生かし、その位置は記録しない(gpsActive = false)。
            manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
            manager.distanceFilter = 3000
            gpsActive = false
        }
    }

    func engine(setIMUUpdating on: Bool, hz: Int) {
        if on { startIMU(hz: hz) } else { stopIMU() }
    }

    func engine(setMotionWatch on: Bool) {
        if on { startMotionWatch() } else { stopMotionWatch() }
    }

    func engine(save location: LocationSample) {
        writer?.append(location)
        if location.hasValidFix {
            livePath.append(CLLocationCoordinate2D(latitude: location.lat, longitude: location.lon))
        }
    }

    func engine(record event: SessionEvent) {
        writer?.append(event)
        if event.kind == .standbyStart || event.kind == .standbyEnd {
            isStandby = event.kind == .standbyStart
        }
    }

    func engine(warn warning: EngineWarning) {
        if warning == .lowStorage {
            alert = AlertItem(title: "空き容量が少なくなっています",
                              message: "空き容量が 1 GB を下回りました。記録は継続しますが、200 MB を下回ると自動で停止します。")
        }
    }

    func engine(requestStop reason: EndReason) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRecording else { return }
            self.stop(reason: reason)
            let msg = reason == .lowBattery ? "電池残量が 5% 以下になったため、記録を終了して保存しました。"
                                            : "空き容量が 200 MB を下回ったため、記録を終了して保存しました。"
            self.alert = AlertItem(title: "記録を終了しました", message: msg)
            self.notify(title: "記録を終了しました", body: msg)
        }
    }
}
