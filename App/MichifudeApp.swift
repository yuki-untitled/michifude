import SwiftUI
import MichifudeCore

// 仕様: docs/spec/raw-logger.md#8-画面構成
@main
struct MichifudeApp: App {
    @StateObject private var recorder = RecorderService()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(recorder)
                .onChange(of: scenePhase) { phase in
                    recorder.appIsActive = (phase == .active)
                    if phase == .active { recorder.refreshDisplay() }
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var recorder: RecorderService

    var body: some View {
        // 仕様 §8: 記録 / 地図 / 履歴 / 設定 の順。起動時は「記録」
        TabView {
            RecordView()
                .tabItem { Label("記録", systemImage: "record.circle") }
            MapTabView()
                .tabItem { Label("地図", systemImage: "map") }
            HistoryView()
                .tabItem { Label("履歴", systemImage: "clock") }
            SettingsView()
                .tabItem { Label("設定", systemImage: "gearshape") }
        }
        .alert(item: $recorder.alert) { a in
            Alert(title: Text(a.title), message: Text(a.message), dismissButton: .default(Text("OK")))
        }
        // iOS 15 では 1 つのビューに複数の alert を付けると最後の 1 つしか出ないため、別のビューに付ける
        .background(
            Color.clear
                // 仕様 §8.3: 起動時に未完了のセッションがあれば、保存か破棄を選ばせる
                .alert(item: $recorder.incompleteSession) { m in
                    Alert(title: Text("未完了の記録があります"),
                          message: Text("\(m.name) の記録が途中で終了していました。保存しますか?"),
                          primaryButton: .default(Text("終了して保存")) { recorder.finishIncomplete(m) },
                          secondaryButton: .destructive(Text("破棄")) { recorder.discardIncomplete(m) })
                }
        )
    }
}
