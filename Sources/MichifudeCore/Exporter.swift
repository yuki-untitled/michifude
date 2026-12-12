import Foundation

// 仕様: docs/spec/raw-logger.md#6-エクスポート
public enum ExportFormat: String, CaseIterable, Codable, Sendable {
    case gpx, kml, kmz, csv

    public var displayName: String {
        switch self {
        case .gpx: return "GPX"
        case .kml: return "KML"
        case .kmz: return "KMZ"
        case .csv: return "CSV (ZIP)"
        }
    }
    public var fileExtension: String { self == .csv ? "zip" : rawValue }
}

public struct ExportedFile {
    public let filename: String
    public let data: Data
}

/// 書き出し用の 1 点
public struct TrackPoint: Equatable {
    public enum Kind: Equatable { case fix, standbyStart, standbyEnd }
    public var kind: Kind
    public var utc: Double
    public var lat: Double
    public var lon: Double
    public var alt: Double
    public var hAcc: Double?
    public var speed: Double?
    public var course: Double?
}

public enum TrackBuilder {
    /// GPX / KML / KMZ に共通の点列を作る。
    /// - 水平精度が無効のレコードは出力しない
    /// - 乗り物モードの待機区間は、待機開始点と待機終了点の 2 点に置き換える(同じ座標)
    public static func build(from data: SessionData) -> [TrackPoint] {
        let intervals = data.standbyIntervals.filter { $0.mode == .vehicle }
        var points: [(t: Double, p: TrackPoint)] = []
        for s in data.locations where s.hasValidFix {
            if intervals.contains(where: { s.t >= $0.start.t && s.t <= $0.end.t }) { continue }
            points.append((s.t, TrackPoint(kind: .fix, utc: s.utc, lat: s.lat, lon: s.lon, alt: s.alt,
                                           hAcc: s.hAcc,
                                           speed: s.hasValidSpeed ? s.speed : nil,
                                           course: s.course >= 0 ? s.course : nil)))
        }
        for iv in intervals {
            points.append((iv.start.t, TrackPoint(kind: .standbyStart, utc: iv.start.utc,
                                                  lat: iv.lat, lon: iv.lon, alt: iv.alt,
                                                  hAcc: nil, speed: 0, course: nil)))
            points.append((iv.end.t, TrackPoint(kind: .standbyEnd, utc: iv.end.utc,
                                                lat: iv.lat, lon: iv.lon, alt: iv.alt,
                                                hAcc: nil, speed: 0, course: nil)))
        }
        // 同時刻なら 待機開始 → 通常 → 待機終了 の順にする
        return points.sorted {
            if $0.t != $1.t { return $0.t < $1.t }
            return rank($0.p.kind) < rank($1.p.kind)
        }.map(\.p)
    }

    private static func rank(_ k: TrackPoint.Kind) -> Int {
        switch k { case .standbyStart: return 0; case .fix: return 1; case .standbyEnd: return 2 }
    }
}

public enum Exporter {
    public static func export(_ data: SessionData, format: ExportFormat) -> ExportedFile {
        let base = safeName(data.meta.name)
        switch format {
        case .gpx:
            return ExportedFile(filename: "\(base).gpx", data: Data(gpx(data).utf8))
        case .kml:
            return ExportedFile(filename: "\(base).kml", data: Data(kml(data).utf8))
        case .kmz:
            let z = ZipWriter.archive([("doc.kml", Data(kml(data).utf8))])
            return ExportedFile(filename: "\(base).kmz", data: z)
        case .csv:
            let z = ZipWriter.archive(csvFiles(data).map { ($0.key, Data($0.value.utf8)) })
            return ExportedFile(filename: "\(base)_csv.zip", data: z)
        }
    }

    // MARK: - GPX

    public static func gpx(_ data: SessionData) -> String {
        let points = TrackBuilder.build(from: data)
        let iso = isoFormatter()
        var s = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="michifude" xmlns="http://www.topografix.com/GPX/1/1" \
        xmlns:mf="https://michifude.example/ns/1" \
        xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" \
        xsi:schemaLocation="http://www.topografix.com/GPX/1/1 http://www.topografix.com/GPX/1/1/gpx.xsd">
        <metadata><name>\(xml(data.meta.name))</name><time>\(iso(data.meta.startUTC))</time></metadata>
        <trk><name>\(xml(data.meta.name))</name><trkseg>

        """
        for p in points {
            s += "<trkpt lat=\"\(num(p.lat, 8))\" lon=\"\(num(p.lon, 8))\">"
            s += "<ele>\(num(p.alt, 2))</ele><time>\(iso(p.utc))</time>"
            var ext = ""
            if let h = p.hAcc { ext += "<mf:hacc>\(num(h, 2))</mf:hacc>" }
            if let v = p.speed { ext += "<mf:speed>\(num(v, 3))</mf:speed>" }
            if let c = p.course { ext += "<mf:course>\(num(c, 1))</mf:course>" }
            switch p.kind {
            case .standbyStart: ext += "<mf:standby>start</mf:standby>"
            case .standbyEnd: ext += "<mf:standby>end</mf:standby>"
            case .fix: break
            }
            if !ext.isEmpty { s += "<extensions>\(ext)</extensions>" }
            s += "</trkpt>\n"
        }
        s += "</trkseg></trk>\n</gpx>\n"
        return s
    }

    // MARK: - KML

    public static func kml(_ data: SessionData) -> String {
        let points = TrackBuilder.build(from: data)
        let iso = isoFormatter()
        var s = """
        <?xml version="1.0" encoding="UTF-8"?>
        <kml xmlns="http://www.opengis.net/kml/2.2" xmlns:gx="http://www.google.com/kml/ext/2.2">
        <Document><name>\(xml(data.meta.name))</name>
        <Placemark><name>\(xml(data.meta.name))</name>
        <gx:Track><altitudeMode>absolute</altitudeMode>

        """
        for p in points {
            s += "<when>\(iso(p.utc))</when><gx:coord>\(num(p.lon, 8)) \(num(p.lat, 8)) \(num(p.alt, 2))</gx:coord>\n"
        }
        s += "</gx:Track></Placemark></Document>\n</kml>\n"
        return s
    }

    // MARK: - CSV(種別ごとに別ファイル、全レコード)

    public static func csvFiles(_ d: SessionData) -> [(key: String, value: String)] {
        let iso = isoFormatter()
        func csv(_ header: String, _ rows: [String]) -> String { header + "\n" + rows.joined(separator: "\n") + (rows.isEmpty ? "" : "\n") }
        let loc = csv("utc,monotonic_s,lat,lon,alt,h_acc,v_acc,speed,speed_acc,course,course_acc",
            d.locations.map { "\(iso($0.utc)),\(num($0.t, 3)),\(num($0.lat, 8)),\(num($0.lon, 8)),\(num($0.alt, 2)),\(num($0.hAcc, 2)),\(num($0.vAcc, 2)),\(num($0.speed, 3)),\(num($0.speedAcc, 3)),\(num($0.course, 1)),\(num($0.courseAcc, 1))" })
        let act = csv("utc,monotonic_s,activity,confidence",
            d.activities.map { "\(iso($0.utc)),\(num($0.t, 3)),\($0.kind.rawValue),\($0.confidence.rawValue)" })
        let baro = csv("utc,monotonic_s,pressure_kpa,relative_altitude_m",
            d.barometer.map { "\(iso($0.utc)),\(num($0.t, 3)),\(num($0.pressureKPa, 4)),\(num($0.relativeAltitudeM, 3))" })
        let ped = csv("utc,monotonic_s,steps,distance_m,floors_ascended,floors_descended",
            d.pedometer.map { "\(iso($0.utc)),\(num($0.t, 3)),\($0.steps),\($0.distanceM.map { num($0, 2) } ?? ""),\($0.floorsAscended.map(String.init) ?? ""),\($0.floorsDescended.map(String.init) ?? "")" })
        let imu = csv("utc,monotonic_s,ax,ay,az,rx,ry,rz,qx,qy,qz,qw,mx,my,mz,mag_accuracy",
            d.imu.map { "\(iso($0.utc)),\(num($0.t, 3)),\(num($0.ax, 5)),\(num($0.ay, 5)),\(num($0.az, 5)),\(num($0.rx, 5)),\(num($0.ry, 5)),\(num($0.rz, 5)),\(num($0.qx, 6)),\(num($0.qy, 6)),\(num($0.qz, 6)),\(num($0.qw, 6)),\($0.mx.map { num($0, 3) } ?? ""),\($0.my.map { num($0, 3) } ?? ""),\($0.mz.map { num($0, 3) } ?? ""),\($0.magAccuracy.map(String.init) ?? "")" })
        let ev = csv("utc,monotonic_s,kind,mode,from_mode,to_mode,reason,lat,lon,alt,message",
            d.events.map { e in
                [iso(e.utc), num(e.t, 3), e.kind.rawValue, e.mode?.rawValue ?? "", e.fromMode?.rawValue ?? "",
                 e.toMode?.rawValue ?? "", e.reason?.rawValue ?? "", e.lat.map { num($0, 8) } ?? "",
                 e.lon.map { num($0, 8) } ?? "", e.alt.map { num($0, 2) } ?? "", csvField(e.message ?? "")].joined(separator: ",")
            })
        return [("location.csv", loc), ("activity.csv", act), ("barometer.csv", baro),
                ("pedometer.csv", ped), ("imu.csv", imu), ("events.csv", ev)]
    }

    // MARK: - 補助

    static func isoFormatter() -> (Double) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return { f.string(from: Date(timeIntervalSince1970: $0)) }
    }

    static func num(_ v: Double, _ digits: Int) -> String { String(format: "%.\(digits)f", v) }

    static func xml(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func csvField(_ s: String) -> String {
        s.contains(",") || s.contains("\"") || s.contains("\n") ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }

    static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\n")
        let cleaned = s.components(separatedBy: bad).joined(separator: "_").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "gpslog" : cleaned
    }
}
