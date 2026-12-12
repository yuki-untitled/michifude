import SwiftUI
import MapKit
import MichifudeCore

// 仕様: docs/spec/raw-logger.md#82-地図タブ
struct MapTabView: View {
    @EnvironmentObject var r: RecorderService
    @State private var period: Period = .all
    @State private var modeFilter: ModeFilter = .all
    @State private var past: [(meta: SessionMeta, coords: [CLLocationCoordinate2D])] = []
    @State private var loadedIDs: [String] = []
    @State private var version = 0

    enum Period: String, CaseIterable, Identifiable {
        case all = "全期間", week = "7日", month = "30日", year = "1年"
        var id: String { rawValue }
        var seconds: Double? {
            switch self { case .all: return nil; case .week: return 7 * 86400; case .month: return 30 * 86400; case .year: return 365 * 86400 }
        }
    }
    enum ModeFilter: String, CaseIterable, Identifiable {
        case all = "すべて", walking = "徒歩", cycling = "自転車", vehicle = "乗り物"
        var id: String { rawValue }
        var mode: EffectiveMode? {
            switch self { case .all: return nil; case .walking: return .walking; case .cycling: return .cycling; case .vehicle: return .vehicle }
        }
    }

    var body: some View {
        NavigationView {
            ZStack(alignment: .top) {
                if r.isRecording { liveMap } else { pastMap }
            }
            .navigationTitle("地図")
            .navigationBarTitleDisplayMode(.inline)
            // iOS 15 では ToolbarContent の条件分岐が使えないため、項目は常に置き、中身だけ切り替える
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !r.isRecording {
                        Menu {
                            Picker("期間", selection: $period) { ForEach(Period.allCases) { Text($0.rawValue).tag($0) } }
                            Picker("モード", selection: $modeFilter) { ForEach(ModeFilter.allCases) { Text($0.rawValue).tag($0) } }
                        } label: { Label("絞り込み", systemImage: "line.3.horizontal.decrease.circle") }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear { r.mapTabVisible = true; r.refreshDisplay() }
        .onDisappear { r.mapTabVisible = false }
    }

    // 記録中: 現在地と記録中の軌跡。タブを開いている間だけ描画する
    private var liveMap: some View {
        let coords = Array(r.livePath.suffix(4000))
        return TrackMapView(lines: [.init(coordinates: coords, color: TrackColors.color(r.currentMode))],
                            showsUser: true, version: r.liveMapVersion, fitToContent: false)
            .ignoresSafeArea(edges: .bottom)
    }

    // 記録していないとき: 保存済みログの軌跡をまとめて表示(記録中のログとは重ねない)
    private var pastMap: some View {
        let filtered = past.filter { item in
            if let s = period.seconds, item.meta.startUTC < Date().timeIntervalSince1970 - s { return false }
            if let m = modeFilter.mode, Fmt.dominantMode(item.meta) != m { return false }
            return true
        }
        return ZStack {
            TrackMapView(lines: filtered.map { .init(coordinates: $0.coords, color: TrackColors.color(Fmt.dominantMode($0.meta))) },
                         version: filterVersion(filtered))
                .ignoresSafeArea(edges: .bottom)
            if filtered.isEmpty {
                Text("表示できる記録がありません").padding(10)
                    .background(.ultraThinMaterial).cornerRadius(8)
            }
        }
        .onAppear { loadPast() }
        .onChange(of: r.sessions.map(\.id)) { _ in loadPast() }
    }

    private func filterVersion(_ items: [(meta: SessionMeta, coords: [CLLocationCoordinate2D])]) -> Int {
        var h = Hasher()
        h.combine(items.map(\.meta.id)); h.combine(version)
        return h.finalize()
    }

    private func loadPast() {
        let ids = r.sessions.filter { $0.status == .finished }.map(\.id)
        guard ids != loadedIDs else { return }
        loadedIDs = ids
        let store = r.store
        let metas = r.sessions.filter { $0.status == .finished }
        DispatchQueue.global(qos: .userInitiated).async {
            let items = metas.map { m in (meta: m, coords: TrackLoader.coordinates(store.loadLocations(id: m.id))) }
            DispatchQueue.main.async { past = items; version += 1 }
        }
    }
}
