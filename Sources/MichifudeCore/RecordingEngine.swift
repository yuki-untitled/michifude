import Foundation

// 仕様: docs/spec/raw-logger.md#4-省電力制御
public struct EngineConfig: Sendable {
    /// 待機判定の速度しきい値(1 km/h)
    public var speedThresholdMps: Double = 1.0 / 3.6
    /// 乗り物モード: 速度がしきい値未満で、この秒数続いたら待機
    public var vehicleStandbyAfter: Double = 10
    /// 徒歩・自転車モード: 活動判定が「静止」でこの秒数続いたら待機
    public var walkingStandbyAfter: Double = 60
    /// 乗り物モードの待機中の定期確認(間隔 / 位置を取得する長さ)
    public var periodicCheckInterval: Double = 30
    public var periodicCheckDuration: Double = 5
    /// 自動判定のモード切替に必要な継続時間・信頼度
    public var modeSwitchAfter: Double = 30
    public var minConfidence: ActivityConfidence = .medium
    /// 低電池で終了する残量(5%)
    public var lowBatteryLevel: Double = 0.05
    /// 空き容量: 警告(1 GB) / 停止(200 MB)
    public var storageWarnBytes: Int64 = 1_000_000_000
    public var storageStopBytes: Int64 = 200_000_000
    public init() {}
}

public struct EngineClock {
    public var now: () -> Stamp
    public init(now: @escaping () -> Stamp) { self.now = now }
}

public enum EngineWarning: Equatable, Sendable {
    case lowStorage
}

/// エンジンが OS 側(位置・センサー・保存)に出す指示。
public protocol RecordingEngineDelegate: AnyObject {
    func engine(setLocationUpdating on: Bool, settings: ModeSettings)
    func engine(setIMUUpdating on: Bool, hz: Int)
    /// 待機中の発進検知(低消費電力の動き検知)を使うか
    func engine(setMotionWatch on: Bool)
    func engine(save location: LocationSample)
    func engine(record event: SessionEvent)
    func engine(warn warning: EngineWarning)
    func engine(requestStop reason: EndReason)
}

/// 記録中の判断(待機・モード切替・距離・保存条件・資源監視)をまとめたエンジン。
/// 時刻は `EngineClock` から取得するため、テストで時間を進めて検証できる。
public final class RecordingEngine {
    public let config: EngineConfig
    public let requestedMode: RecordingMode
    public let preset: Preset
    public let imuEnabled: Bool
    public weak var delegate: RecordingEngineDelegate?

    public private(set) var mode: EffectiveMode
    public private(set) var isStandby = false
    public private(set) var distanceMeters = 0.0
    public private(set) var modeSeconds: [EffectiveMode: Double] = [:]
    public private(set) var lastFix: LocationSample?
    public private(set) var lastHorizontalAccuracy: Double?
    public private(set) var lastSpeed: Double?

    private let clock: EngineClock
    private var selector: ModeSelector
    private var stopped = false
    private var lastTickT: Double = 0

    // 距離・保存
    private var ref: (lat: Double, lon: Double)?
    private var lastSaved: LocationSample?
    private var forceSaveNext = true

    // 乗り物の待機判定
    private var lowSince: Double?
    private var lowSample: LocationSample?
    private var pendingDistance = 0.0
    private var standbyPoint: (lat: Double, lon: Double, alt: Double)?
    private var checking = false
    private var checkStartedAt: Double = 0
    private var lastCheckStartedAt: Double = 0

    // 徒歩・自転車の待機判定
    private var stationarySince: Double?

    // 資源監視
    private var storageWarned = false

    public init(requestedMode: RecordingMode, preset: Preset, imuEnabled: Bool,
                clock: EngineClock, config: EngineConfig = EngineConfig()) {
        self.requestedMode = requestedMode
        self.preset = preset
        self.imuEnabled = imuEnabled
        self.clock = clock
        self.config = config
        // 自動判定の開始直後は徒歩(§1.1)
        let initial: EffectiveMode
        switch requestedMode {
        case .auto, .walking: initial = .walking
        case .cycling: initial = .cycling
        case .vehicle: initial = .vehicle
        }
        self.mode = initial
        self.selector = ModeSelector(initial: initial, switchAfter: config.modeSwitchAfter,
                                     minConfidence: config.minConfidence)
    }

    public var settings: ModeSettings { .settings(mode: mode, preset: preset) }

    public func start() {
        lastTickT = clock.now().t
        applyActiveSensors()
        delegate?.engine(setMotionWatch: false)
    }

    // MARK: - 入力

    /// GPS が通知した位置(約 1 秒ごと)。待機判定には全件を使い、保存は最小移動距離で絞る。
    public func handle(location s: LocationSample) {
        guard !stopped else { return }
        if s.hasValidFix { lastFix = s }
        lastHorizontalAccuracy = s.hAcc
        lastSpeed = s.hasValidSpeed ? s.speed : nil

        if isStandby {
            if mode == .vehicle, checking, s.hasValidSpeed, s.speed >= config.speedThresholdMps {
                resumeVehicle(at: Stamp(t: s.t, utc: s.utc))
            } else {
                // 待機中に届いた位置(定期確認)は生データとして保存する
                if mode == .vehicle { saveIfNeeded(s) }
                return
            }
        }

        saveIfNeeded(s)
        guard s.hasValidFix else { return }

        var d = 0.0
        if let r = ref { d = Geo.haversine(lat1: r.lat, lon1: r.lon, lat2: s.lat, lon2: s.lon) }
        ref = (s.lat, s.lon)

        guard mode == .vehicle else {
            distanceMeters += d
            return
        }

        // 乗り物: 待機の判定には速度だけを使う。速度が無効なレコードは判定に使わない。
        guard s.hasValidSpeed else {
            if lowSince != nil { pendingDistance += d } else { distanceMeters += d }
            return
        }
        if s.speed < config.speedThresholdMps {
            if lowSince == nil {
                distanceMeters += d          // 停止位置までの移動は加算する
                lowSince = s.t
                lowSample = s
                pendingDistance = 0
            } else {
                pendingDistance += d         // 停止中の位置の変化は保留(待機に入れば捨てる)
            }
            if let since = lowSince, s.t - since >= config.vehicleStandbyAfter, let start = lowSample {
                enterVehicleStandby(from: start)
            }
        } else {
            distanceMeters += pendingDistance + d
            pendingDistance = 0
            lowSince = nil
            lowSample = nil
        }
    }

    public func handle(activity a: ActivitySample) {
        guard !stopped else { return }
        let now = clock.now()
        selector.update(activity: a, now: now.t)
        if mode != .vehicle {
            if a.kind == .stationary {
                if stationarySince == nil { stationarySince = now.t }
            } else {
                stationarySince = nil
                if isStandby { resumeWalking() }
            }
        }
        applyModeSwitchIfNeeded(now: now)
    }

    /// 待機中に端末の動き(発進)を検知した
    public func handleMotionDetected() {
        guard !stopped, isStandby, mode == .vehicle else { return }
        resumeVehicle(at: clock.now())
    }

    /// 1 秒程度の間隔で呼ぶ。時間経過で成立する判定を進める。
    public func tick() {
        guard !stopped else { return }
        let now = clock.now()
        let dt = max(0, now.t - lastTickT)
        lastTickT = now.t
        modeSeconds[mode, default: 0] += dt

        if mode == .vehicle, isStandby {
            runPeriodicCheck(now: now)
        }
        if mode != .vehicle, !isStandby, let since = stationarySince,
           now.t - since >= config.walkingStandbyAfter {
            enterWalkingStandby(now: now)
        }
        applyModeSwitchIfNeeded(now: now)
    }

    /// 電池残量(0...1)と空き容量(バイト)。値が分からないときは nil。
    public func handle(batteryLevel: Double?, freeBytes: Int64?) {
        guard !stopped else { return }
        if let b = batteryLevel, b >= 0, b <= config.lowBatteryLevel {
            delegate?.engine(requestStop: .lowBattery)
            return
        }
        if let f = freeBytes {
            if f < config.storageStopBytes {
                delegate?.engine(requestStop: .lowStorage)
                return
            }
            if f < config.storageWarnBytes, !storageWarned {
                storageWarned = true
                delegate?.engine(warn: .lowStorage)
            }
        }
    }

    /// 記録を終了する。待機中なら待機終了点を書いて閉じる。
    public func finish() {
        guard !stopped else { return }
        let now = clock.now()
        modeSeconds[mode, default: 0] += max(0, now.t - lastTickT)
        lastTickT = now.t
        if isStandby {
            emitStandbyEnd(at: now)
            isStandby = false
        }
        stopped = true
        delegate?.engine(setLocationUpdating: false, settings: settings)
        delegate?.engine(setIMUUpdating: false, hz: settings.imuHz)
        delegate?.engine(setMotionWatch: false)
    }

    // MARK: - 保存

    private func saveIfNeeded(_ s: LocationSample) {
        let save: Bool
        if forceSaveNext || !s.hasValidFix {
            save = true
        } else if let last = lastSaved {
            let d = Geo.haversine(lat1: last.lat, lon1: last.lon, lat2: s.lat, lon2: s.lon)
            save = d >= settings.distanceFilterMeters
        } else {
            save = true
        }
        guard save else { return }
        delegate?.engine(save: s)
        if s.hasValidFix {
            lastSaved = s
            forceSaveNext = false
        }
    }

    // MARK: - 乗り物の待機

    private func enterVehicleStandby(from start: LocationSample) {
        isStandby = true
        standbyPoint = (start.lat, start.lon, start.alt)
        ref = (start.lat, start.lon)
        lowSince = nil
        lowSample = nil
        pendingDistance = 0            // 停止中の位置の変化は距離に入れない
        checking = false
        lastCheckStartedAt = clock.now().t
        delegate?.engine(record: SessionEvent(kind: .standbyStart, t: start.t, utc: start.utc, mode: .vehicle,
                                              lat: start.lat, lon: start.lon, alt: start.alt))
        delegate?.engine(setLocationUpdating: false, settings: settings)
        delegate?.engine(setIMUUpdating: false, hz: settings.imuHz)
        delegate?.engine(setMotionWatch: true)
    }

    private func runPeriodicCheck(now: Stamp) {
        if checking {
            if now.t - checkStartedAt >= config.periodicCheckDuration {
                checking = false
                lastCheckStartedAt = now.t
                delegate?.engine(setLocationUpdating: false, settings: settings)
            }
        } else if now.t - lastCheckStartedAt >= config.periodicCheckInterval {
            checking = true
            checkStartedAt = now.t
            delegate?.engine(setLocationUpdating: true, settings: settings)
        }
    }

    private func resumeVehicle(at stamp: Stamp) {
        emitStandbyEnd(at: stamp)
        isStandby = false
        checking = false
        forceSaveNext = true
        if let p = standbyPoint { ref = (p.lat, p.lon) }
        lowSince = nil
        lowSample = nil
        pendingDistance = 0
        applyActiveSensors()
        delegate?.engine(setMotionWatch: false)
    }

    private func emitStandbyEnd(at stamp: Stamp) {
        let p = standbyPoint ?? (lat: lastFix?.lat ?? 0, lon: lastFix?.lon ?? 0, alt: lastFix?.alt ?? 0)
        delegate?.engine(record: SessionEvent(kind: .standbyEnd, t: stamp.t, utc: stamp.utc, mode: mode,
                                              lat: p.lat, lon: p.lon, alt: p.alt))
    }

    // MARK: - 徒歩・自転車の待機

    private func enterWalkingStandby(now: Stamp) {
        isStandby = true
        let p = lastFix.map { (lat: $0.lat, lon: $0.lon, alt: $0.alt) }
        standbyPoint = p
        delegate?.engine(record: SessionEvent(kind: .standbyStart, t: now.t, utc: now.utc, mode: mode,
                                              lat: p?.lat, lon: p?.lon, alt: p?.alt))
        delegate?.engine(setLocationUpdating: false, settings: settings)
        delegate?.engine(setIMUUpdating: false, hz: settings.imuHz)
    }

    private func resumeWalking() {
        let now = clock.now()
        emitStandbyEnd(at: now)
        isStandby = false
        forceSaveNext = true
        applyActiveSensors()
    }

    // MARK: - モード切替

    private func applyModeSwitchIfNeeded(now: Stamp) {
        guard requestedMode == .auto, let new = selector.evaluate(now: now.t), new != mode else { return }
        let old = mode
        if isStandby {
            emitStandbyEnd(at: now)
            isStandby = false
            checking = false
        }
        mode = new
        lowSince = nil
        lowSample = nil
        pendingDistance = 0
        stationarySince = nil
        forceSaveNext = true
        delegate?.engine(record: SessionEvent(kind: .modeChange, t: now.t, utc: now.utc,
                                              fromMode: old, toMode: new, reason: .auto))
        applyActiveSensors()
        delegate?.engine(setMotionWatch: false)
    }

    private func applyActiveSensors() {
        delegate?.engine(setLocationUpdating: true, settings: settings)
        delegate?.engine(setIMUUpdating: imuEnabled, hz: settings.imuHz)
    }
}
