import Foundation

// 仕様: docs/spec/raw-logger.md#1-記録セッション
public enum RecordingMode: String, Codable, CaseIterable, Sendable {
    case auto, walking, cycling, vehicle
}

// 仕様: docs/spec/raw-logger.md#11-記録モードとプリセット
/// 実際に適用されているモード(自動判定の結果を含む)
public enum EffectiveMode: String, Codable, CaseIterable, Sendable {
    case walking, cycling, vehicle
}

public enum Preset: String, Codable, CaseIterable, Sendable {
    case powerSaving, highAccuracy
}

public enum AccuracyTarget: String, Codable, Sendable {
    case tenMeters, best
}

// 仕様: docs/spec/raw-logger.md#11-記録モードとプリセット (表)
public struct ModeSettings: Codable, Equatable, Sendable {
    public let distanceFilterMeters: Double
    public let accuracy: AccuracyTarget
    public let imuHz: Int

    public static func settings(mode: EffectiveMode, preset: Preset) -> ModeSettings {
        switch (mode, preset) {
        case (.walking, .powerSaving): return .init(distanceFilterMeters: 5, accuracy: .tenMeters, imuHz: 25)
        case (.walking, .highAccuracy): return .init(distanceFilterMeters: 1, accuracy: .best, imuHz: 50)
        case (.cycling, .powerSaving): return .init(distanceFilterMeters: 10, accuracy: .tenMeters, imuHz: 25)
        case (.cycling, .highAccuracy): return .init(distanceFilterMeters: 3, accuracy: .best, imuHz: 50)
        case (.vehicle, .powerSaving): return .init(distanceFilterMeters: 20, accuracy: .tenMeters, imuHz: 25)
        case (.vehicle, .highAccuracy): return .init(distanceFilterMeters: 5, accuracy: .best, imuHz: 50)
        }
    }
}

/// 端末の単調増加時刻(起動からの経過秒)と UTC 時刻の組
public struct Stamp: Equatable, Codable, Sendable {
    public var t: Double
    public var utc: Double
    public init(t: Double, utc: Double) { self.t = t; self.utc = utc }
}

// 仕様: docs/spec/raw-logger.md#2-記録するデータ
public struct LocationSample: Codable, Equatable, Sendable {
    public var t: Double
    public var utc: Double
    public var lat: Double
    public var lon: Double
    public var alt: Double
    public var hAcc: Double
    public var vAcc: Double
    public var speed: Double
    public var speedAcc: Double
    public var course: Double
    public var courseAcc: Double

    public init(t: Double, utc: Double, lat: Double, lon: Double, alt: Double = 0,
                hAcc: Double = 5, vAcc: Double = 5, speed: Double = -1, speedAcc: Double = -1,
                course: Double = -1, courseAcc: Double = -1) {
        self.t = t; self.utc = utc; self.lat = lat; self.lon = lon; self.alt = alt
        self.hAcc = hAcc; self.vAcc = vAcc; self.speed = speed; self.speedAcc = speedAcc
        self.course = course; self.courseAcc = courseAcc
    }

    /// 水平精度が負の値のとき、位置は無効(保存はするが距離・書き出しには使わない)
    public var hasValidFix: Bool { hAcc >= 0 }
    /// 速度が負の値のとき、速度は無効
    public var hasValidSpeed: Bool { speed >= 0 }
}

public enum ActivityKind: String, Codable, Sendable {
    case stationary, walking, running, cycling, automotive, unknown
}

public enum ActivityConfidence: Int, Codable, Comparable, Sendable {
    case low = 0, medium = 1, high = 2
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public struct ActivitySample: Codable, Equatable, Sendable {
    public var t: Double
    public var utc: Double
    public var kind: ActivityKind
    public var confidence: ActivityConfidence
    public init(t: Double, utc: Double, kind: ActivityKind, confidence: ActivityConfidence) {
        self.t = t; self.utc = utc; self.kind = kind; self.confidence = confidence
    }
}

public struct BarometerSample: Codable, Equatable, Sendable {
    public var t: Double
    public var utc: Double
    public var pressureKPa: Double
    public var relativeAltitudeM: Double
    public init(t: Double, utc: Double, pressureKPa: Double, relativeAltitudeM: Double) {
        self.t = t; self.utc = utc; self.pressureKPa = pressureKPa; self.relativeAltitudeM = relativeAltitudeM
    }
}

public struct PedometerSample: Codable, Equatable, Sendable {
    public var t: Double
    public var utc: Double
    public var steps: Int
    public var distanceM: Double?
    public var floorsAscended: Int?
    public var floorsDescended: Int?
    public init(t: Double, utc: Double, steps: Int, distanceM: Double? = nil,
                floorsAscended: Int? = nil, floorsDescended: Int? = nil) {
        self.t = t; self.utc = utc; self.steps = steps; self.distanceM = distanceM
        self.floorsAscended = floorsAscended; self.floorsDescended = floorsDescended
    }
}

public struct IMUSample: Codable, Equatable, Sendable {
    public var t: Double
    public var utc: Double
    public var ax: Double, ay: Double, az: Double
    public var rx: Double, ry: Double, rz: Double
    public var qx: Double, qy: Double, qz: Double, qw: Double
    public var mx: Double?, my: Double?, mz: Double?
    public var magAccuracy: Int?
    public init(t: Double, utc: Double, ax: Double, ay: Double, az: Double,
                rx: Double, ry: Double, rz: Double,
                qx: Double, qy: Double, qz: Double, qw: Double,
                mx: Double? = nil, my: Double? = nil, mz: Double? = nil, magAccuracy: Int? = nil) {
        self.t = t; self.utc = utc
        self.ax = ax; self.ay = ay; self.az = az
        self.rx = rx; self.ry = ry; self.rz = rz
        self.qx = qx; self.qy = qy; self.qz = qz; self.qw = qw
        self.mx = mx; self.my = my; self.mz = mz; self.magAccuracy = magAccuracy
    }
}

// 仕様: docs/spec/raw-logger.md#7-保存保持容量 (記録の終了理由)
public enum EndReason: String, Codable, Sendable {
    case userStopped, lowBattery, lowStorage, recoveredAfterCrash
}

public enum ChangeReason: String, Codable, Sendable {
    case auto, manual
}

/// モード切替と待機の開始・終了を記録するイベント
public struct SessionEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case modeChange, standbyStart, standbyEnd, warning
    }
    public var kind: Kind
    public var t: Double
    public var utc: Double
    public var mode: EffectiveMode?
    public var fromMode: EffectiveMode?
    public var toMode: EffectiveMode?
    public var reason: ChangeReason?
    public var lat: Double?
    public var lon: Double?
    public var alt: Double?
    public var message: String?

    public init(kind: Kind, t: Double, utc: Double, mode: EffectiveMode? = nil,
                fromMode: EffectiveMode? = nil, toMode: EffectiveMode? = nil, reason: ChangeReason? = nil,
                lat: Double? = nil, lon: Double? = nil, alt: Double? = nil, message: String? = nil) {
        self.kind = kind; self.t = t; self.utc = utc; self.mode = mode
        self.fromMode = fromMode; self.toMode = toMode; self.reason = reason
        self.lat = lat; self.lon = lon; self.alt = alt; self.message = message
    }
}

/// 待機区間(乗り物モードの待機開始点〜待機終了点)
public struct StandbyInterval: Equatable, Sendable {
    public var mode: EffectiveMode
    public var start: Stamp
    public var end: Stamp
    public var lat: Double
    public var lon: Double
    public var alt: Double
}

// 仕様: docs/spec/raw-logger.md#7-保存保持容量 (要約)
public struct SessionMeta: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable { case recording, finished }

    public var id: String
    public var name: String
    public var startUTC: Double
    public var endUTC: Double?
    public var requestedMode: RecordingMode
    public var initialMode: EffectiveMode
    public var preset: Preset
    public var imuEnabled: Bool
    /// モードごとの適用設定(位置の最小移動距離・IMU 取得頻度)。受入基準 18
    public var settings: [String: ModeSettings]
    public var device: String
    public var osVersion: String
    public var appVersion: String
    public var unrecordedKinds: [String]
    public var status: Status
    public var endReason: EndReason?
    public var distanceMeters: Double
    public var modeSeconds: [String: Double]

    public var durationSeconds: Double { max(0, (endUTC ?? startUTC) - startUTC) }

    public init(id: String, name: String, startUTC: Double, requestedMode: RecordingMode,
                initialMode: EffectiveMode, preset: Preset, imuEnabled: Bool,
                device: String, osVersion: String, appVersion: String,
                unrecordedKinds: [String] = []) {
        self.id = id; self.name = name; self.startUTC = startUTC; self.endUTC = nil
        self.requestedMode = requestedMode; self.initialMode = initialMode
        self.preset = preset; self.imuEnabled = imuEnabled
        var s: [String: ModeSettings] = [:]
        for m in EffectiveMode.allCases { s[m.rawValue] = .settings(mode: m, preset: preset) }
        self.settings = s
        self.device = device; self.osVersion = osVersion; self.appVersion = appVersion
        self.unrecordedKinds = unrecordedKinds
        self.status = .recording; self.endReason = nil
        self.distanceMeters = 0; self.modeSeconds = [:]
    }
}
