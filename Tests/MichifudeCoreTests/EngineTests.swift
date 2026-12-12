import XCTest
@testable import MichifudeCore

// 仕様: docs/spec/raw-logger.md#受入基準
final class EngineTests: XCTestCase {

    // MARK: 受入基準 18 / §1.1 の表

    func testPresetTable() {
        XCTAssertEqual(ModeSettings.settings(mode: .walking, preset: .highAccuracy),
                       ModeSettings(distanceFilterMeters: 1, accuracy: .best, imuHz: 50))
        XCTAssertEqual(ModeSettings.settings(mode: .vehicle, preset: .powerSaving).distanceFilterMeters, 20)
        let m = Fixture.meta()
        XCTAssertEqual(m.settings["vehicle"]?.distanceFilterMeters, 20)
    }

    func testWalkingHighAccuracyAppliedAtStart() {
        let sim = Sim(mode: .walking, preset: .highAccuracy, imu: true)
        XCTAssertEqual(sim.d.lastSettings?.distanceFilterMeters, 1)
        XCTAssertEqual(sim.d.lastSettings?.imuHz, 50)
        XCTAssertTrue(sim.d.imuOn)
    }

    // MARK: 受入基準 33 IMU 既定

    func testIMUOffUnlessEnabled() {
        let sim = Sim(mode: .vehicle)
        XCTAssertFalse(sim.d.imuOn)
    }

    // MARK: 受入基準 2 位置の無加工保存

    func testInvalidFixIsSaved() {
        let sim = Sim(mode: .vehicle)
        sim.run(3, move: 10, reportedSpeed: 10)
        sim.run(1, move: 0, reportedSpeed: -1, hAcc: -1)
        XCTAssertTrue(sim.d.saved.contains { $0.hAcc < 0 })
    }

    // MARK: 受入基準 26 乗り物の待機突入

    func testVehicleStandbyAfterTenSeconds() {
        let sim = Sim(mode: .vehicle)
        sim.run(5, move: 10, reportedSpeed: 10)
        sim.run(10, reportedSpeed: 0)
        XCTAssertFalse(sim.engine.isStandby, "10 秒目まではまだ待機しない(最初の低速から 9 秒)")
        sim.run(1, reportedSpeed: 0)
        XCTAssertTrue(sim.engine.isStandby)
        XCTAssertFalse(sim.d.locationOn, "待機中は位置の取得を止める")
        XCTAssertFalse(sim.d.imuOn)
        XCTAssertTrue(sim.d.motionWatch)
        XCTAssertEqual(sim.d.events.filter { $0.kind == .standbyStart }.count, 1)
    }

    func testNineSecondsLowSpeedDoesNotStandby() {
        let sim = Sim(mode: .vehicle)
        sim.run(5, move: 10, reportedSpeed: 10)
        sim.run(9, reportedSpeed: 0)
        sim.run(5, move: 5, reportedSpeed: 5)
        XCTAssertFalse(sim.engine.isStandby)
        XCTAssertTrue(sim.d.events.isEmpty)
    }

    func testStandbyStartPointIsFirstLowSpeedRecord() {
        let sim = Sim(mode: .vehicle)
        sim.run(5, move: 10, reportedSpeed: 10)
        sim.run(1, reportedSpeed: 0)
        let firstLowT = sim.box.t
        let firstLowLat = sim.lat
        sim.run(11, reportedSpeed: 0)
        let start = sim.d.events.first { $0.kind == .standbyStart }
        XCTAssertEqual(start?.t, firstLowT)
        XCTAssertEqual(start?.lat ?? 0, firstLowLat, accuracy: 1e-9)
    }

    func testInvalidSpeedDoesNotCountTowardStandby() {
        let sim = Sim(mode: .vehicle)
        sim.run(5, move: 10, reportedSpeed: 10)
        sim.run(30, reportedSpeed: -1)
        XCTAssertFalse(sim.engine.isStandby)
    }

    // MARK: 受入基準 27 停止中の距離

    func testDriftWhileStoppedDoesNotAddDistance() {
        let sim = Sim(mode: .vehicle)
        sim.run(100, move: 10, reportedSpeed: 10)
        // 停止。GPS は停止位置から 20m ずれた座標を通知し続ける
        sim.run(11, reportedSpeed: 0, drift: 20)
        XCTAssertTrue(sim.engine.isStandby)
        let atStandby = sim.engine.distanceMeters
        XCTAssertEqual(atStandby, 1000, accuracy: 25)
        // 待機中の定期確認でも距離は増えない
        sim.tickOnly(30)
        sim.run(3, reportedSpeed: 0, drift: 20)
        XCTAssertTrue(sim.engine.isStandby)
        XCTAssertEqual(sim.engine.distanceMeters, atStandby, accuracy: 0.001)
    }

    func testDistanceOnlineMatchesOfflineForStraightRoute() {
        let sim = Sim(mode: .vehicle)
        sim.run(60, move: 15, reportedSpeed: 15)
        sim.run(11, reportedSpeed: 0, drift: 15)
        sim.engine.handleMotionDetected()
        sim.run(40, move: 15, reportedSpeed: 15)
        sim.engine.finish()
        let events = sim.d.events
        let intervals = StandbyIntervals.build(from: events, openEnd: sim.now)
        let offline = DistanceCalculator.offline(locations: sim.d.saved, standbys: intervals)
        XCTAssertEqual(offline, sim.engine.distanceMeters, accuracy: 30)
        XCTAssertEqual(sim.engine.distanceMeters, 100 * 15, accuracy: 60)
    }

    // MARK: 受入基準 29 / 30 再開

    func testMotionResumesWithinFiveSeconds() {
        let sim = Sim(mode: .vehicle)
        sim.run(5, move: 10, reportedSpeed: 10)
        sim.run(12, reportedSpeed: 0)
        XCTAssertTrue(sim.engine.isStandby)
        sim.box.t += 3
        sim.engine.handleMotionDetected()
        XCTAssertFalse(sim.engine.isStandby)
        XCTAssertTrue(sim.d.locationOn, "検知と同時に位置の取得を再開する")
        let end = sim.d.events.last { $0.kind == .standbyEnd }
        let start = sim.d.events.first { $0.kind == .standbyStart }
        XCTAssertEqual(end?.lat, start?.lat, "待機終了点は待機開始点と同じ座標")
        XCTAssertEqual(end?.lon, start?.lon)
        XCTAssertFalse(sim.d.motionWatch)
    }

    func testPeriodicCheckResumesFerryDeparture() {
        let sim = Sim(mode: .vehicle)
        sim.run(5, move: 10, reportedSpeed: 10)
        sim.run(12, reportedSpeed: 0)
        XCTAssertTrue(sim.engine.isStandby)
        let standbyAt = sim.box.t
        // 動きは検知されないが、船が動き出す
        var resumedAfter: Double?
        for _ in 0..<40 {
            sim.run(1, move: 2, reportedSpeed: 2)
            if !sim.engine.isStandby { resumedAfter = sim.box.t - standbyAt; break }
        }
        XCTAssertNotNil(resumedAfter)
        XCTAssertLessThanOrEqual(resumedAfter ?? 99, 35, "定期確認の間隔 30 秒 + 確認 5 秒以内に再開する")
    }

    func testPeriodicCheckTurnsLocationOnThenOff() {
        let sim = Sim(mode: .vehicle)
        sim.run(5, move: 10, reportedSpeed: 10)
        sim.run(12, reportedSpeed: 0)
        sim.d.locationOnHistory.removeAll()
        sim.run(40, reportedSpeed: 0)
        XCTAssertEqual(sim.d.locationOnHistory.first, true, "30 秒後に確認のため位置を取得する")
        XCTAssertTrue(sim.d.locationOnHistory.contains(false), "5 秒後に止める")
        XCTAssertTrue(sim.engine.isStandby)
    }

    // MARK: 受入基準 31 フェリー

    func testFerryDoesNotStandbyWhenActivityIsStationaryButSpeedIsHigh() {
        let sim = Sim(mode: .vehicle)
        sim.activity(.stationary)
        sim.run(120, move: 8, reportedSpeed: 8)
        XCTAssertFalse(sim.engine.isStandby)
        XCTAssertTrue(sim.d.locationOn)
    }

    // MARK: 受入基準 5 / 6 徒歩の待機

    func testWalkingStandbyAfterSixtySecondsStationary() {
        let sim = Sim(mode: .walking)
        sim.run(10, move: 1.4, reportedSpeed: 1.4)
        sim.activity(.stationary)
        sim.tickOnly(59)
        XCTAssertFalse(sim.engine.isStandby)
        sim.tickOnly(1)
        XCTAssertTrue(sim.engine.isStandby)
        XCTAssertFalse(sim.d.locationOn)
        let before = sim.d.saved.count
        sim.tickOnly(30)
        XCTAssertEqual(sim.d.saved.count, before, "待機後は位置レコードが増えない")
    }

    func testWalkingResumesWhenActivityChanges() {
        let sim = Sim(mode: .walking)
        sim.run(5, move: 1.4, reportedSpeed: 1.4)
        sim.activity(.stationary)
        sim.tickOnly(61)
        XCTAssertTrue(sim.engine.isStandby)
        sim.activity(.walking)
        XCTAssertFalse(sim.engine.isStandby)
        XCTAssertTrue(sim.d.locationOn)
    }

    // MARK: 受入基準 14〜17 モード

    func testFixedModeDoesNotSwitch() {
        let sim = Sim(mode: .cycling)
        sim.activity(.automotive)
        sim.tickOnly(300)
        XCTAssertEqual(sim.engine.mode, .cycling)
        XCTAssertTrue(sim.d.events.filter { $0.kind == .modeChange }.isEmpty)
    }

    func testAutoSwitchesAfterThirtySeconds() {
        let sim = Sim(mode: .auto)
        XCTAssertEqual(sim.engine.mode, .walking)
        sim.activity(.cycling)
        sim.tickOnly(29)
        XCTAssertEqual(sim.engine.mode, .walking)
        sim.tickOnly(1)
        XCTAssertEqual(sim.engine.mode, .cycling)
        let ev = sim.d.events.filter { $0.kind == .modeChange }
        XCTAssertEqual(ev.count, 1)
        XCTAssertEqual(ev.first?.fromMode, .walking)
        XCTAssertEqual(ev.first?.toMode, .cycling)
        XCTAssertEqual(ev.first?.reason, .auto)
        XCTAssertEqual(sim.d.lastSettings?.distanceFilterMeters, 10, "切替後のモードの設定を適用する")
    }

    func testAutoDoesNotSwitchIfCandidateEndsAt29Seconds() {
        let sim = Sim(mode: .auto)
        sim.activity(.cycling)
        sim.tickOnly(29)
        sim.activity(.walking)
        sim.tickOnly(60)
        XCTAssertEqual(sim.engine.mode, .walking)
        XCTAssertTrue(sim.d.events.filter { $0.kind == .modeChange }.isEmpty)
    }

    func testAutoIgnoresLowConfidence() {
        let sim = Sim(mode: .auto)
        sim.activity(.automotive, .low)
        sim.tickOnly(120)
        XCTAssertEqual(sim.engine.mode, .walking)
    }

    func testAutoKeepsModeWhenStationary() {
        let sim = Sim(mode: .auto)
        sim.activity(.automotive)
        sim.tickOnly(30)
        XCTAssertEqual(sim.engine.mode, .vehicle)
        sim.activity(.stationary)
        sim.tickOnly(120)
        XCTAssertEqual(sim.engine.mode, .vehicle)
    }

    // MARK: 受入基準 10 / 22 / 23 電池・容量

    func testLowBatteryStops() {
        let sim = Sim(mode: .vehicle)
        sim.engine.handle(batteryLevel: 0.06, freeBytes: 5_000_000_000)
        XCTAssertTrue(sim.d.stops.isEmpty)
        sim.engine.handle(batteryLevel: 0.05, freeBytes: 5_000_000_000)
        XCTAssertEqual(sim.d.stops, [.lowBattery])
    }

    func testStorageWarnsOnceThenStops() {
        let sim = Sim(mode: .vehicle)
        sim.engine.handle(batteryLevel: 0.8, freeBytes: 900_000_000)
        sim.engine.handle(batteryLevel: 0.8, freeBytes: 800_000_000)
        XCTAssertEqual(sim.d.warnings, [.lowStorage], "警告は 1 セッションにつき 1 回")
        XCTAssertTrue(sim.d.stops.isEmpty, "警告中も記録は継続する")
        sim.engine.handle(batteryLevel: 0.8, freeBytes: 199_000_000)
        XCTAssertEqual(sim.d.stops, [.lowStorage])
    }

    // MARK: 保存条件(最小移動距離)

    func testMinimumDistanceFilterThinsSavedRecordsButNotStandbyDetection() {
        let sim = Sim(mode: .vehicle, preset: .powerSaving)   // 20 m
        sim.run(20, move: 5, reportedSpeed: 5)                // 100 m 進む
        XCTAssertLessThan(sim.d.saved.count, 10, "5 m ごとの通知は 20 m ごとに間引いて保存する")
        XCTAssertGreaterThan(sim.d.saved.count, 3)
        sim.run(11, reportedSpeed: 0)
        XCTAssertTrue(sim.engine.isStandby, "待機判定には全レコードを使う")
    }

    func testFirstRecordAfterResumeIsSaved() {
        let sim = Sim(mode: .vehicle)
        sim.run(5, move: 10, reportedSpeed: 10)
        sim.run(12, reportedSpeed: 0)
        let before = sim.d.saved.count
        sim.engine.handleMotionDetected()
        sim.run(1, move: 0.5, reportedSpeed: 0.5)
        XCTAssertEqual(sim.d.saved.count, before + 1)
    }

    // MARK: 終了

    func testFinishClosesOpenStandby() {
        let sim = Sim(mode: .vehicle)
        sim.run(5, move: 10, reportedSpeed: 10)
        sim.run(12, reportedSpeed: 0)
        sim.engine.finish()
        XCTAssertEqual(sim.d.events.filter { $0.kind == .standbyEnd }.count, 1)
        XCTAssertFalse(sim.d.locationOn)
    }

    func testModeSecondsAccumulate() {
        let sim = Sim(mode: .auto)
        sim.tickOnly(10)
        sim.activity(.automotive)
        sim.tickOnly(60)
        sim.engine.finish()
        XCTAssertEqual(sim.engine.modeSeconds[.walking] ?? 0, 40, accuracy: 1.5)
        XCTAssertEqual(sim.engine.modeSeconds[.vehicle] ?? 0, 30, accuracy: 1.5)
    }
}
