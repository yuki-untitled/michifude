import Foundation
import MichifudeCore

enum Fmt {
    static func duration(_ s: TimeInterval) -> String {
        let t = Int(max(0, s))
        return String(format: "%02d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
    }

    static func distance(_ m: Double) -> String {
        m < 1000 ? String(format: "%.0f m", m) : String(format: "%.2f km", m / 1000)
    }

    static func speed(_ kmh: Double?) -> String {
        guard let k = kmh else { return "--" }
        return String(format: "%.0f", k)
    }

    static func bytes(_ b: Int64?) -> String {
        guard let b else { return "--" }
        return ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }

    static func date(_ utc: Double) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateStyle = .medium; f.timeStyle = .short
        return f.string(from: Date(timeIntervalSince1970: utc))
    }

    static func modeName(_ m: RecordingMode) -> String {
        switch m {
        case .auto: return "自動判定"
        case .walking: return "徒歩"
        case .cycling: return "自転車"
        case .vehicle: return "乗り物"
        }
    }

    static func modeName(_ m: EffectiveMode) -> String {
        switch m {
        case .walking: return "徒歩"
        case .cycling: return "自転車"
        case .vehicle: return "乗り物"
        }
    }

    static func presetName(_ p: Preset) -> String { p == .powerSaving ? "省電力" : "高精度" }

    static func endReason(_ r: EndReason?) -> String {
        switch r {
        case .userStopped: return "ユーザーが停止"
        case .lowBattery: return "電池残量が少ないため終了"
        case .lowStorage: return "空き容量が少ないため終了"
        case .recoveredAfterCrash: return "強制終了からの復旧"
        case nil: return "記録中"
        }
    }

    static func kindName(_ k: String) -> String {
        switch k {
        case "barometer": return "気圧"
        case "pedometer": return "歩数"
        case "activity": return "活動判定"
        case "imu": return "IMU"
        default: return k
        }
    }

    /// 記録時間が最も長かったモード
    static func dominantMode(_ m: SessionMeta) -> EffectiveMode {
        let best = m.modeSeconds.max { $0.value < $1.value }?.key
        return best.flatMap(EffectiveMode.init(rawValue:)) ?? m.initialMode
    }
}

import SwiftUI

/// iOS 15 でも使える「ラベル + 値」の行(LabeledContent は iOS 16 以降のため使わない)
struct InfoRow: View {
    let title: String
    let value: String
    init(_ title: String, _ value: String) { self.title = title; self.value = value }
    var body: some View {
        HStack { Text(title); Spacer(); Text(value).foregroundColor(.secondary) }
    }
}
