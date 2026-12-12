import Foundation
@testable import MichifudeCore

final class TimeBox { var t: Double = 1000; let utc0: Double = 1_700_000_000 }

final class FakeDelegate: RecordingEngineDelegate {
    var saved: [LocationSample] = []
    var events: [SessionEvent] = []
    var locationOn = false
    var imuOn = false
    var motionWatch = false
    var lastSettings: ModeSettings?
    var warnings: [EngineWarning] = []
    var stops: [EndReason] = []
    var locationOnHistory: [Bool] = []

    func engine(setLocationUpdating on: Bool, settings: ModeSettings) {
        locationOn = on; lastSettings = settings; locationOnHistory.append(on)
    }
    func engine(setIMUUpdating on: Bool, hz: Int) { imuOn = on }
    func engine(setMotionWatch on: Bool) { motionWatch = on }
    func engine(save location: LocationSample) { saved.append(location) }
    func engine(record event: SessionEvent) { events.append(event) }
    func engine(warn warning: EngineWarning) { warnings.append(warning) }
    func engine(requestStop reason: EndReason) { stops.append(reason) }
}

/// 1 秒刻みで時間を進め、OS が位置を通知する状況を再現する
final class Sim {
    let box = TimeBox()
    let engine: RecordingEngine
    let d = FakeDelegate()
    var lat = 35.0
    let lon = 139.0
    static let metersPerDegLat = 111_195.0

    init(mode: RecordingMode, preset: Preset = .powerSaving, imu: Bool = false, config: EngineConfig = EngineConfig()) {
        let box = self.box
        engine = RecordingEngine(requestedMode: mode, preset: preset, imuEnabled: imu,
                                 clock: EngineClock { Stamp(t: box.t, utc: box.utc0 + box.t) },
                                 config: config)
        engine.delegate = d
        engine.start()
    }

    var now: Stamp { Stamp(t: box.t, utc: box.utc0 + box.t) }

    func sample(speed: Double, hAcc: Double = 5) -> LocationSample {
        LocationSample(t: box.t, utc: box.utc0 + box.t, lat: lat, lon: lon, alt: 10,
                       hAcc: hAcc, vAcc: 5, speed: speed, speedAcc: 1, course: 0, courseAcc: 5)
    }

    /// `seconds` 秒進める。位置が有効な間は毎秒 1 件通知する。
    /// `move` は 1 秒あたりに北へ進む距離(m)、`reportedSpeed` は GPS が通知する速度
    func run(_ seconds: Int, move: Double = 0, reportedSpeed: Double, drift: Double = 0, hAcc: Double = 5) {
        for _ in 0..<seconds {
            box.t += 1
            lat += move / Self.metersPerDegLat
            if d.locationOn {
                var s = sample(speed: reportedSpeed, hAcc: hAcc)
                s.lat += drift / Self.metersPerDegLat
                engine.handle(location: s)
            }
            engine.tick()
        }
    }

    func activity(_ kind: ActivityKind, _ conf: ActivityConfidence = .high) {
        engine.handle(activity: ActivitySample(t: box.t, utc: box.utc0 + box.t, kind: kind, confidence: conf))
    }

    func tickOnly(_ seconds: Int) {
        for _ in 0..<seconds { box.t += 1; engine.tick() }
    }
}

enum Fixture {
    static let utc0 = 1_700_000_000.0

    static func meta(name: String = "テスト走行", id: String = "t1") -> SessionMeta {
        var m = SessionMeta(id: id, name: name, startUTC: utc0, requestedMode: .vehicle, initialMode: .vehicle,
                            preset: .powerSaving, imuEnabled: false,
                            device: "iPhone8,1", osVersion: "15.8", appVersion: "1.0")
        m.endUTC = utc0 + 300
        m.status = .finished
        return m
    }

    static func loc(_ t: Double, lat: Double = 35.0, lon: Double = 139.0, speed: Double = 10, hAcc: Double = 5) -> LocationSample {
        LocationSample(t: t, utc: utc0 + t, lat: lat, lon: lon, alt: 12.5, hAcc: hAcc, vAcc: 5,
                       speed: speed, speedAcc: 1, course: 90, courseAcc: 5)
    }

    static func event(_ kind: SessionEvent.Kind, t: Double, lat: Double = 35.0, lon: Double = 139.0) -> SessionEvent {
        SessionEvent(kind: kind, t: t, utc: utc0 + t, mode: .vehicle, lat: lat, lon: lon, alt: 12.5)
    }

    static func data(locations: [LocationSample], events: [SessionEvent] = []) -> SessionData {
        SessionData(meta: meta(), locations: locations, activities: [], barometer: [], pedometer: [], imu: [], events: events)
    }

    static func tempDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("gpsl-test-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}
