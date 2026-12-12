import Foundation

// 仕様: docs/spec/raw-logger.md#7-保存保持容量
/// 読み込んだセッションの全データ。IMU は大きいため、必要なときだけ読む。
public struct SessionData {
    public var meta: SessionMeta
    public var locations: [LocationSample]
    public var activities: [ActivitySample]
    public var barometer: [BarometerSample]
    public var pedometer: [PedometerSample]
    public var imu: [IMUSample]
    public var events: [SessionEvent]

    public var standbyIntervals: [StandbyInterval] {
        let end = Stamp(t: events.map(\.t).max() ?? locations.last?.t ?? 0,
                        utc: meta.endUTC ?? events.map(\.utc).max() ?? meta.startUTC)
        return StandbyIntervals.build(from: events, openEnd: end)
    }
}

enum LogFile {
    static let meta = "meta.json"
    // 位置と要約は、IMU などの生データと独立して読み出せるよう別ファイルにする(iCloud 同期の前提)
    static let location = "location.jsonl"
    static let activity = "activity.jsonl"
    static let barometer = "barometer.jsonl"
    static let pedometer = "pedometer.jsonl"
    static let imu = "imu.jsonl"
    static let events = "events.jsonl"
}

/// 追記専用の JSON Lines ファイル
final class JSONLAppender {
    private let url: URL
    private var handle: FileHandle?
    private var buffer = Data()
    private let encoder = JSONEncoder()

    init(url: URL) { self.url = url }

    func append<T: Encodable>(_ value: T) {
        guard let data = try? encoder.encode(value) else { return }
        buffer.append(data)
        buffer.append(0x0A)
    }

    var hasPending: Bool { !buffer.isEmpty }

    func flush() {
        guard !buffer.isEmpty else { return }
        if handle == nil {
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            handle = try? FileHandle(forWritingTo: url)
            _ = try? handle?.seekToEnd()
        }
        try? handle?.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }

    func close() {
        flush()
        try? handle?.close()
        handle = nil
    }
}

/// 1 セッション分の書き込み。ディスクへの書き込みは `flushInterval` 秒ぶんをまとめる(強制終了時に失うのは最大この時間)。
public final class SessionWriter {
    public let id: String
    public let directory: URL
    public private(set) var meta: SessionMeta
    public static let flushInterval: Double = 10

    private let location: JSONLAppender
    private let activity: JSONLAppender
    private let barometer: JSONLAppender
    private let pedometer: JSONLAppender
    private let imu: JSONLAppender
    private let events: JSONLAppender
    private var lastFlushT: Double?

    init(directory: URL, meta: SessionMeta) throws {
        self.id = meta.id
        self.directory = directory
        self.meta = meta
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        location = JSONLAppender(url: directory.appendingPathComponent(LogFile.location))
        activity = JSONLAppender(url: directory.appendingPathComponent(LogFile.activity))
        barometer = JSONLAppender(url: directory.appendingPathComponent(LogFile.barometer))
        pedometer = JSONLAppender(url: directory.appendingPathComponent(LogFile.pedometer))
        imu = JSONLAppender(url: directory.appendingPathComponent(LogFile.imu))
        events = JSONLAppender(url: directory.appendingPathComponent(LogFile.events))
        try Self.writeMeta(meta, to: directory)
    }

    public func append(_ s: LocationSample) { location.append(s) }
    public func append(_ s: ActivitySample) { activity.append(s) }
    public func append(_ s: BarometerSample) { barometer.append(s) }
    public func append(_ s: PedometerSample) { pedometer.append(s) }
    public func append(_ s: IMUSample) { imu.append(s) }
    public func append(_ e: SessionEvent) { events.append(e) }

    /// 前回の書き込みから `flushInterval` 秒以上たっていれば書き込む
    public func flushIfNeeded(nowT: Double) {
        if let last = lastFlushT, nowT - last < Self.flushInterval { return }
        lastFlushT = nowT
        flush()
    }

    public func flush() {
        for f in [location, activity, barometer, pedometer, imu, events] { f.flush() }
    }

    /// 終了を確定する(要約を書く)
    public func finish(endUTC: Double, reason: EndReason, distanceMeters: Double,
                       modeSeconds: [EffectiveMode: Double]) throws {
        for f in [location, activity, barometer, pedometer, imu, events] { f.close() }
        meta.endUTC = endUTC
        meta.endReason = reason
        meta.status = .finished
        meta.distanceMeters = distanceMeters
        meta.modeSeconds = Dictionary(uniqueKeysWithValues: modeSeconds.map { ($0.key.rawValue, $0.value) })
        try Self.writeMeta(meta, to: directory)
    }

    static func writeMeta(_ meta: SessionMeta, to dir: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(meta).write(to: dir.appendingPathComponent(LogFile.meta), options: .atomic)
    }
}

public final class LogStore {
    public let root: URL

    public init(root: URL) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    public static func makeID(date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: date) + "-" + String(UUID().uuidString.prefix(4))
    }

    private func dir(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    public func createSession(meta: SessionMeta) throws -> SessionWriter {
        try SessionWriter(directory: dir(meta.id), meta: meta)
    }

    /// 要約の一覧(新しい順)。IMU などの生データは読み込まない。
    public func listSummaries() -> [SessionMeta] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { loadMeta(at: $0) }.sorted { $0.startUTC > $1.startUTC }
    }

    public func loadMeta(id: String) -> SessionMeta? { loadMeta(at: dir(id)) }

    private func loadMeta(at d: URL) -> SessionMeta? {
        guard let data = try? Data(contentsOf: d.appendingPathComponent(LogFile.meta)) else { return nil }
        return try? JSONDecoder().decode(SessionMeta.self, from: data)
    }

    /// 位置データだけを読む(IMU を読まずに GPX を書き出すため)
    public func loadLocations(id: String) -> [LocationSample] {
        Self.readLines(dir(id).appendingPathComponent(LogFile.location))
    }

    public func loadEvents(id: String) -> [SessionEvent] {
        Self.readLines(dir(id).appendingPathComponent(LogFile.events))
    }

    public func load(id: String, includeIMU: Bool) throws -> SessionData {
        guard let meta = loadMeta(id: id) else { throw CocoaError(.fileReadNoSuchFile) }
        let d = dir(id)
        return SessionData(
            meta: meta,
            locations: Self.readLines(d.appendingPathComponent(LogFile.location)),
            activities: Self.readLines(d.appendingPathComponent(LogFile.activity)),
            barometer: Self.readLines(d.appendingPathComponent(LogFile.barometer)),
            pedometer: Self.readLines(d.appendingPathComponent(LogFile.pedometer)),
            imu: includeIMU ? Self.readLines(d.appendingPathComponent(LogFile.imu)) : [],
            events: Self.readLines(d.appendingPathComponent(LogFile.events)))
    }

    public func sizeBytes(id: String) -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir(id), includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // 仕様: docs/spec/raw-logger.md#7-保存保持容量 (削除は即時・復元なし)
    public func delete(id: String) throws {
        try FileManager.default.removeItem(at: dir(id))
    }

    // MARK: - 強制終了からの復旧

    /// 記録中のまま残っているセッション(アプリが強制終了された)
    public func incompleteSessions() -> [SessionMeta] {
        listSummaries().filter { $0.status == .recording }
    }

    /// 未完了セッションを保存済みデータから確定する。終了理由は「強制終了からの復旧」。
    @discardableResult
    public func recoverAndFinish(id: String) throws -> SessionMeta {
        var data = try load(id: id, includeIMU: false)
        let lastT = max(data.locations.last?.utc ?? 0,
                        data.events.last?.utc ?? 0,
                        data.activities.last?.utc ?? 0,
                        data.barometer.last?.utc ?? 0,
                        data.pedometer.last?.utc ?? 0,
                        data.meta.startUTC)
        // 待機中に終了した場合は、最後に確認できた時刻で待機を閉じる
        let lastMono = max(data.locations.last?.t ?? 0, data.events.last?.t ?? 0)
        let intervals = StandbyIntervals.build(from: data.events, openEnd: Stamp(t: lastMono, utc: lastT))
        let open = data.events.sorted { $0.t < $1.t }.last(where: { $0.kind == .standbyStart || $0.kind == .standbyEnd })
        if let o = open, o.kind == .standbyStart {
            let end = SessionEvent(kind: .standbyEnd, t: lastMono, utc: lastT, mode: o.mode,
                                   lat: o.lat, lon: o.lon, alt: o.alt)
            let line = try JSONEncoder().encode(end) + Data([0x0A])
            let url = dir(id).appendingPathComponent(LogFile.events)
            if let h = try? FileHandle(forWritingTo: url) {
                _ = try? h.seekToEnd(); try? h.write(contentsOf: line); try? h.close()
            }
            data.events.append(end)
        }
        data.meta.endUTC = lastT
        data.meta.endReason = .recoveredAfterCrash
        data.meta.status = .finished
        data.meta.distanceMeters = DistanceCalculator.offline(locations: data.locations, standbys: intervals)
        data.meta.modeSeconds = Self.modeSeconds(meta: data.meta, events: data.events)
        try SessionWriter.writeMeta(data.meta, to: dir(id))
        return data.meta
    }

    static func modeSeconds(meta: SessionMeta, events: [SessionEvent]) -> [String: Double] {
        var result: [String: Double] = [:]
        var mode = meta.initialMode
        var since = meta.startUTC
        for e in events.filter({ $0.kind == .modeChange }).sorted(by: { $0.utc < $1.utc }) {
            result[mode.rawValue, default: 0] += max(0, e.utc - since)
            mode = e.toMode ?? mode
            since = e.utc
        }
        result[mode.rawValue, default: 0] += max(0, (meta.endUTC ?? since) - since)
        return result
    }

    // 最終行が途中で切れていても読み飛ばす
    static func readLines<T: Decodable>(_ url: URL) -> [T] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder()
        return data.split(separator: 0x0A, omittingEmptySubsequences: true).compactMap {
            try? dec.decode(T.self, from: Data($0))
        }
    }
}
