import XCTest
@testable import MichifudeCore

// 仕様: docs/spec/raw-logger.md#受入基準
final class ExportTests: XCTestCase {

    /// 走行(100〜109) → 低速(110〜119、待機に置き換わる) → 待機(〜139) → 走行(140〜)
    private func standbySession() -> SessionData {
        var locs = (100...109).map { Fixture.loc(Double($0), lat: 35.0 + Double($0 - 100) * 0.0001) }
        let stopLat = 35.0 + 9 * 0.0001
        locs += (110...119).map { Fixture.loc(Double($0), lat: stopLat + Double($0 % 3) * 0.00005, speed: 0) }
        locs += (140...145).map { Fixture.loc(Double($0), lat: stopLat + Double($0 - 139) * 0.0001) }
        locs.append(Fixture.loc(105.5, speed: -1, hAcc: -1))       // 無効な位置
        locs.sort { $0.t < $1.t }
        let ev = [Fixture.event(.standbyStart, t: 110, lat: stopLat), Fixture.event(.standbyEnd, t: 140, lat: stopLat)]
        return Fixture.data(locations: locs, events: ev)
    }

    private func trkpts(_ gpx: String) -> [(lat: String, lon: String, hasEle: Bool, hasTime: Bool, time: String)] {
        final class P: NSObject, XMLParserDelegate {
            var pts: [(lat: String, lon: String, hasEle: Bool, hasTime: Bool, time: String)] = []
            var cur: (lat: String, lon: String, ele: Bool, time: Bool, t: String)?
            var text = ""
            func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
                if e == "trkpt" { cur = (a["lat"] ?? "", a["lon"] ?? "", false, false, "") }
                if e == "ele" { cur?.ele = true }
                if e == "time", cur != nil { cur?.time = true }
                text = ""
            }
            func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
            func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
                if e == "time", cur != nil { cur?.t = text }
                if e == "trkpt", let c = cur { pts.append((c.lat, c.lon, c.ele, c.time, c.t)); cur = nil }
            }
        }
        let p = P(); let x = XMLParser(data: Data(gpx.utf8)); x.delegate = p
        XCTAssertTrue(x.parse(), "GPX が整形式の XML である: \(String(describing: x.parserError))")
        return p.pts
    }

    // 受入基準 11: 待機・無効な位置が無ければ、位置レコード数 = トラックポイント数。全点が 緯度・経度・標高・時刻 を持つ
    func testGPXPointCountAndRequiredFields() {
        let locs = (0..<50).map { Fixture.loc(Double($0), lat: 35 + Double($0) * 0.0001) }
        let pts = trkpts(Exporter.gpx(Fixture.data(locations: locs)))
        XCTAssertEqual(pts.count, 50)
        XCTAssertTrue(pts.allSatisfy { $0.hasEle && $0.hasTime && !$0.lat.isEmpty && !$0.lon.isEmpty })
        XCTAssertTrue(pts[0].time.hasSuffix("Z"), "UTC 時刻")
        XCTAssertTrue(pts[0].time.contains("."), "ミリ秒まで出力する")
    }

    // 受入基準 28 / 32
    func testGPXReplacesStandbyWithTwoPointsAndDropsInvalid() {
        let pts = trkpts(Exporter.gpx(standbySession()))
        // 走行 10 点 + 待機開始 + 待機終了 + 再開後 5 点。
        // 無効な位置は除外。待機終了と同時刻(t=140)の実測点は、同時刻に別座標の 2 点が並ばないよう待機終了点に置き換わる
        XCTAssertEqual(pts.count, 10 + 2 + 5)
        let startIdx = 10, endIdx = 11
        XCTAssertEqual(pts[startIdx].lat, pts[endIdx].lat, "待機開始点と待機終了点は同じ座標")
        XCTAssertEqual(pts[startIdx].lon, pts[endIdx].lon)
        XCTAssertNotEqual(pts[startIdx].time, pts[endIdx].time)
        XCTAssertTrue(pts[startIdx].time < pts[endIdx].time)
        XCTAssertFalse(standbySession().locations.filter { $0.hAcc < 0 }.isEmpty, "元データには無効な位置が含まれている")
    }

    // 受入基準 37: GPX / KML / KMZ は同じ点の並び
    func testKMLMatchesGPXPointSequence() {
        let data = standbySession()
        let gpxCount = trkpts(Exporter.gpx(data)).count
        let kml = Exporter.kml(data)
        XCTAssertEqual(kml.components(separatedBy: "<gx:coord>").count - 1, gpxCount)
        XCTAssertEqual(kml.components(separatedBy: "<when>").count - 1, gpxCount)
        XCTAssertNotNil(XMLParser(data: Data(kml.utf8)).parse() as Bool?)
    }

    // 受入基準 12 / 32: CSV は全レコード(無効な位置を含む)
    func testCSVHasAllRecords() throws {
        let data = standbySession()
        let files = Dictionary(uniqueKeysWithValues: Exporter.csvFiles(data).map { ($0.key, $0.value) })
        let rows = files["location.csv"]!.split(separator: "\n").count - 1
        XCTAssertEqual(rows, data.locations.count)
        XCTAssertEqual(files.keys.sorted(), ["activity.csv", "barometer.csv", "events.csv", "imu.csv", "location.csv", "pedometer.csv"])
        XCTAssertEqual(files["events.csv"]!.split(separator: "\n").count - 1, data.events.count)
    }

    // 受入基準 35: 形式ごとに 1 ファイル。ZIP として正しい
    func testEachFormatProducesOneValidFile() throws {
        let data = standbySession()
        for f in ExportFormat.allCases {
            let file = Exporter.export(data, format: f)
            XCTAssertTrue(file.filename.hasSuffix("." + f.fileExtension), file.filename)
            XCTAssertFalse(file.data.isEmpty)
        }
        #if os(macOS)
        let dir = Fixture.tempDir()
        for f in [ExportFormat.kmz, .csv] {
            let file = Exporter.export(data, format: f)
            let url = dir.appendingPathComponent(file.filename)
            try file.data.write(to: url)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            p.arguments = ["-t", url.path]
            let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
            try p.run(); p.waitUntilExit()
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            XCTAssertEqual(p.terminationStatus, 0, "unzip -t: \(out)")
            XCTAssertTrue(out.contains("No errors detected"), out)
        }
        #endif
    }

    func testKMZContainsDocKML() throws {
        #if os(macOS)
        let data = standbySession()
        let dir = Fixture.tempDir()
        let url = dir.appendingPathComponent("a.kmz")
        try Exporter.export(data, format: .kmz).data.write(to: url)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-p", url.path, "doc.kml"]
        let pipe = Pipe(); p.standardOutput = pipe
        try p.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(String(data: out, encoding: .utf8), Exporter.kml(data))
        #endif
    }

    // 受入基準 38: 書き出しは生データを変えない
    func testExportDoesNotMutateData() {
        let data = standbySession()
        let before = data.locations
        for f in ExportFormat.allCases { _ = Exporter.export(data, format: f) }
        XCTAssertEqual(data.locations, before)
    }

    func testNonVehicleStandbyIsNotReplaced() {
        var data = standbySession()
        data.events = data.events.map { var e = $0; e.mode = .walking; return e }
        let pts = trkpts(Exporter.gpx(data))
        XCTAssertEqual(pts.count, 10 + 10 + 6, "徒歩の待機は GPX の置き換え対象外(仕様は乗り物モードのみ)")
    }

    func testXMLEscapesName() {
        var d = Fixture.data(locations: [Fixture.loc(0)])
        d.meta.name = "A&B <c>"
        XCTAssertTrue(Exporter.gpx(d).contains("A&amp;B &lt;c&gt;"))
    }
}

final class StoreTests: XCTestCase {
    private func makeStore() -> LogStore { LogStore(root: Fixture.tempDir()) }

    private func newMeta(_ id: String) -> SessionMeta {
        var m = Fixture.meta(id: id)
        m.status = .recording
        m.endUTC = nil
        return m
    }

    // 受入基準 1 / 19 / 24 / 25
    func testRoundTripAndFinish() throws {
        let store = makeStore()
        let w = try store.createSession(meta: newMeta("a"))
        for i in 0..<5 { w.append(Fixture.loc(Double(i))) }
        w.append(IMUSample(t: 1, utc: Fixture.utc0 + 1, ax: 0, ay: 0, az: -1, rx: 0, ry: 0, rz: 0, qx: 0, qy: 0, qz: 0, qw: 1))
        w.append(Fixture.event(.standbyStart, t: 3))
        try w.finish(endUTC: Fixture.utc0 + 10, reason: .userStopped, distanceMeters: 123, modeSeconds: [.vehicle: 10])

        let reopened = LogStore(root: store.root)
        let list = reopened.listSummaries()
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].status, .finished)
        XCTAssertEqual(list[0].endReason, .userStopped)
        XCTAssertEqual(list[0].distanceMeters, 123)
        XCTAssertEqual(list[0].modeSeconds["vehicle"], 10)
        XCTAssertEqual(list[0].device, "iPhone8,1")
        XCTAssertEqual(reopened.incompleteSessions().count, 0)

        // IMU を読まずに位置と要約だけ読める(iCloud 同期の前提)
        XCTAssertEqual(reopened.loadLocations(id: "a").count, 5)
        let d = try reopened.load(id: "a", includeIMU: false)
        XCTAssertTrue(d.imu.isEmpty)
        XCTAssertFalse(Exporter.gpx(d).isEmpty)
        XCTAssertEqual(try reopened.load(id: "a", includeIMU: true).imu.count, 1)
        XCTAssertGreaterThan(reopened.sizeBytes(id: "a"), 0)
    }

    // 受入基準 8 / 24: 強制終了。最後に書き込んだ時点までが残り、未完了として検出、「強制終了からの復旧」で確定
    func testCrashRecovery() throws {
        let store = makeStore()
        let w = try store.createSession(meta: newMeta("crash"))
        for i in 0..<10 { w.append(Fixture.loc(Double(i), lat: 35 + Double(i) * 0.0001)) }
        w.append(Fixture.event(.standbyStart, t: 9, lat: 35.0009))
        w.flush()
        w.append(Fixture.loc(10))   // 書き込み前にアプリが強制終了 → 失われてよい最後の分
        // w を破棄(finish しない)

        let reopened = LogStore(root: store.root)
        let incomplete = reopened.incompleteSessions()
        XCTAssertEqual(incomplete.map(\.id), ["crash"])
        let m = try reopened.recoverAndFinish(id: "crash")
        XCTAssertEqual(m.status, .finished)
        XCTAssertEqual(m.endReason, .recoveredAfterCrash)
        XCTAssertGreaterThan(m.distanceMeters, 0)
        XCTAssertNotNil(m.endUTC)
        let d = try reopened.load(id: "crash", includeIMU: false)
        XCTAssertEqual(d.locations.count, 10)
        XCTAssertEqual(d.events.filter { $0.kind == .standbyEnd }.count, 1, "待機中に終了した場合は待機を閉じる")
        XCTAssertEqual(reopened.incompleteSessions().count, 0)
    }

    // 書き込みは 10 秒ぶんまとめる
    func testFlushIntervalBatchesWrites() throws {
        let store = makeStore()
        let w = try store.createSession(meta: newMeta("b"))
        w.append(Fixture.loc(0)); w.flushIfNeeded(nowT: 0)
        w.append(Fixture.loc(1)); w.flushIfNeeded(nowT: 5)
        XCTAssertEqual(store.loadLocations(id: "b").count, 1)
        w.append(Fixture.loc(2)); w.flushIfNeeded(nowT: 10)
        XCTAssertEqual(store.loadLocations(id: "b").count, 3)
    }

    // 最後の行が途中で切れても読める
    func testTruncatedLastLineIsIgnored() throws {
        let store = makeStore()
        let w = try store.createSession(meta: newMeta("c"))
        w.append(Fixture.loc(0)); w.flush()
        let url = store.root.appendingPathComponent("c/location.jsonl")
        let h = try FileHandle(forWritingTo: url)
        _ = try h.seekToEnd(); try h.write(contentsOf: Data("{\"t\":1,\"ut".utf8)); try h.close()
        XCTAssertEqual(store.loadLocations(id: "c").count, 1)
    }

    // 受入基準 20: 削除すると一覧から消える
    func testDelete() throws {
        let store = makeStore()
        _ = try store.createSession(meta: newMeta("d"))
        XCTAssertEqual(store.listSummaries().count, 1)
        try store.delete(id: "d")
        XCTAssertEqual(store.listSummaries().count, 0)
    }

    func testListIsNewestFirst() throws {
        let store = makeStore()
        var a = newMeta("old"); a.startUTC = 1000
        var b = newMeta("new"); b.startUTC = 2000
        _ = try store.createSession(meta: a); _ = try store.createSession(meta: b)
        XCTAssertEqual(store.listSummaries().map(\.id), ["new", "old"])
    }
}
