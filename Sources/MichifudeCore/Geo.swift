import Foundation

// 仕様: docs/spec/raw-logger.md#4-省電力制御 (総移動距離)
public enum Geo {
    /// 2 点間の大円距離(メートル)
    public static func haversine(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let r = 6_371_008.8
        let p1 = lat1 * .pi / 180, p2 = lat2 * .pi / 180
        let dp = (lat2 - lat1) * .pi / 180
        let dl = (lon2 - lon1) * .pi / 180
        let a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * asin(min(1, sqrt(a)))
    }
}

public enum DistanceCalculator {
    /// 保存済みの位置と待機区間から総移動距離を求める。
    /// 待機区間(開始点より後〜終了点まで)の位置は加算しない。待機後の最初の区間は待機開始点から測る。
    /// RecordingEngine がオンラインで積算する値と一致する。
    public static func offline(locations: [LocationSample], standbys: [StandbyInterval]) -> Double {
        let vehicle = standbys.filter { $0.mode == .vehicle }.sorted { $0.start.t < $1.start.t }
        var total = 0.0
        var ref: (Double, Double)?
        for s in locations where s.hasValidFix {
            if let iv = vehicle.first(where: { s.t > $0.start.t && s.t <= $0.end.t }) {
                ref = (iv.lat, iv.lon)
                continue
            }
            if let r = ref { total += Geo.haversine(lat1: r.0, lon1: r.1, lat2: s.lat, lon2: s.lon) }
            ref = (s.lat, s.lon)
        }
        return total
    }
}

public enum StandbyIntervals {
    /// イベント列から待機区間を組み立てる。終了していない区間は `openEnd` で閉じる。
    public static func build(from events: [SessionEvent], openEnd: Stamp?) -> [StandbyInterval] {
        var result: [StandbyInterval] = []
        var open: SessionEvent?
        for e in events.sorted(by: { $0.t < $1.t }) {
            switch e.kind {
            case .standbyStart:
                open = e
            case .standbyEnd:
                if let s = open, let lat = s.lat, let lon = s.lon {
                    result.append(StandbyInterval(mode: s.mode ?? .vehicle,
                                                  start: Stamp(t: s.t, utc: s.utc),
                                                  end: Stamp(t: e.t, utc: e.utc),
                                                  lat: lat, lon: lon, alt: s.alt ?? 0))
                }
                open = nil
            default: break
            }
        }
        if let s = open, let lat = s.lat, let lon = s.lon, let end = openEnd {
            result.append(StandbyInterval(mode: s.mode ?? .vehicle,
                                          start: Stamp(t: s.t, utc: s.utc), end: end,
                                          lat: lat, lon: lon, alt: s.alt ?? 0))
        }
        return result
    }
}
