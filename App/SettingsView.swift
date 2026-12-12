import SwiftUI
import CoreLocation

// 仕様: docs/spec/raw-logger.md#84-設定タブ
struct SettingsView: View {
    @EnvironmentObject var r: RecorderService

    /// 公開時にプライバシーポリシーの URL に差し替える(App Store 公開準備で仕様化する)
    static let privacyPolicyURL = URL(string: "https://example.com/privacy")

    var body: some View {
        NavigationView {
            Form {
                Section(footer: Text("加速度・角速度・姿勢・地磁気を記録します。電池と容量を多く使うため、後処理を試すときだけオンにしてください。")) {
                    Toggle("IMU を記録する", isOn: $r.imuEnabled)
                        .disabled(r.isRecording)
                }
                Section("位置情報") {
                    InfoRow("許可状態", authText)
                    if r.authorization != .authorizedAlways {
                        Text("画面を消している間も記録するには「常に許可」にしてください。")
                            .font(.footnote).foregroundColor(.secondary)
                        Button("設定アプリを開く") {
                            if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                        }
                    }
                }
                Section("アプリ情報") {
                    InfoRow("バージョン", version)
                    if let u = Self.privacyPolicyURL { Link("プライバシーポリシー", destination: u) }
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
        }
        .navigationViewStyle(.stack)
    }

    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }

    private var authText: String {
        switch r.authorization {
        case .authorizedAlways: return "常に許可"
        case .authorizedWhenInUse: return "使用中のみ"
        case .denied: return "拒否"
        case .restricted: return "制限あり"
        case .notDetermined: return "未設定"
        @unknown default: return "不明"
        }
    }
}
