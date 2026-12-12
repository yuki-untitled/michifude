import SwiftUI
import MapKit
import MichifudeCore

// 仕様: docs/spec/raw-logger.md#83-履歴タブ
struct HistoryView: View {
    @EnvironmentObject var r: RecorderService

    var body: some View {
        NavigationView {
            List(r.sessions.filter { $0.status == .finished }) { m in
                NavigationLink(destination: LogDetailView(meta: m)) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(m.name).font(.headline)
                        HStack(spacing: 12) {
                            Text(Fmt.duration(m.durationSeconds))
                            Text(Fmt.distance(m.distanceMeters))
                            Text(Fmt.modeName(Fmt.dominantMode(m)))
                            Text(Fmt.bytes(r.store.sizeBytes(id: m.id)))
                        }
                        .font(.caption).foregroundColor(.secondary).monospacedDigit()
                    }
                }
            }
            .overlay {
                if r.sessions.isEmpty { Text("記録はまだありません").foregroundColor(.secondary) }
            }
            .navigationTitle("履歴")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { r.reloadSessions() }
        }
        .navigationViewStyle(.stack)
    }
}

struct LogDetailView: View {
    @EnvironmentObject var r: RecorderService
    @Environment(\.presentationMode) private var presentation
    let meta: SessionMeta

    @State private var lines: [TrackMapView.Line] = []
    @State private var pins: [TrackMapView.Pin] = []
    @State private var confirmDelete = false
    @State private var exporting = false
    @State private var shareItem: ShareItem?
    @State private var errorText: String?

    var body: some View {
        List {
            Section {
                TrackMapView(lines: lines, pins: pins, version: lines.count * 31 + pins.count)
                    .frame(height: 240)
                    .listRowInsets(EdgeInsets())
            }
            Section("要約") {
                row("開始", Fmt.date(meta.startUTC))
                row("終了", meta.endUTC.map(Fmt.date) ?? "--")
                row("記録時間", Fmt.duration(meta.durationSeconds))
                row("総移動距離", Fmt.distance(meta.distanceMeters))
                row("プリセット", Fmt.presetName(meta.preset))
                ForEach(meta.modeSeconds.sorted { $0.key < $1.key }, id: \.key) { k, v in
                    row("モード: \(EffectiveMode(rawValue: k).map(Fmt.modeName) ?? k)", Fmt.duration(v))
                }
                row("終了理由", Fmt.endReason(meta.endReason))
                row("端末", "\(meta.device) / iOS \(meta.osVersion)")
                row("アプリ", meta.appVersion)
                if !meta.unrecordedKinds.isEmpty {
                    row("記録できなかった種別", meta.unrecordedKinds.map(Fmt.kindName).joined(separator: "、"))
                }
                row("サイズ", Fmt.bytes(r.store.sizeBytes(id: meta.id)))
            }
            Section("書き出し") {
                Picker("形式", selection: $r.exportFormat) {
                    ForEach(ExportFormat.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                Button(action: export) {
                    HStack { Text("書き出し"); Spacer(); if exporting { ProgressView() } }
                }
                .disabled(exporting)
                if let e = errorText { Text(e).font(.footnote).foregroundColor(.red) }
            }
            Section {
                Button("削除", role: .destructive) { confirmDelete = true }
            }
        }
        .navigationTitle(meta.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: loadPreview)
        // 仕様 §7: 削除対象(ログ名と記録日時)を示す確認ダイアログ。削除は即時・復元不可
        .alert("このログを削除しますか?", isPresented: $confirmDelete) {
            Button("削除", role: .destructive) {
                r.delete(meta)
                presentation.wrappedValue.dismiss()
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("\(meta.name)\n記録日時: \(Fmt.date(meta.startUTC))\n削除すると元に戻せません。")
        }
        .sheet(item: $shareItem) { item in ShareSheet(url: item.url) }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k); Spacer(); Text(v).foregroundColor(.secondary).multilineTextAlignment(.trailing) }
    }

    private func loadPreview() {
        let store = r.store, id = meta.id
        DispatchQueue.global(qos: .userInitiated).async {
            let locs = store.loadLocations(id: id)
            let events = store.loadEvents(id: id)
            let coords = TrackLoader.coordinates(locs, maxPoints: 3000)
            var pins: [TrackMapView.Pin] = []
            let valid = locs.filter(\.hasValidFix)
            if let f = valid.first { pins.append(.init(coordinate: .init(latitude: f.lat, longitude: f.lon), title: "開始", color: .systemGreen)) }
            if let l = valid.last { pins.append(.init(coordinate: .init(latitude: l.latitude, longitude: l.longitude), title: "終了", color: .systemRed)) }
            let end = Stamp(t: events.map(\.t).max() ?? 0, utc: events.map(\.utc).max() ?? 0)
            for iv in StandbyIntervals.build(from: events, openEnd: end) where iv.mode == .vehicle {
                pins.append(.init(coordinate: .init(latitude: iv.lat, longitude: iv.lon), title: "待機", color: .systemOrange))
            }
            DispatchQueue.main.async {
                lines = [.init(coordinates: coords, color: TrackColors.color(Fmt.dominantMode(meta)))]
                self.pins = pins
            }
        }
    }

    // 仕様 §6: 生データから書き出し用ファイルを作り、共有シートで渡す(ログは変更しない)
    private func export() {
        exporting = true; errorText = nil
        let store = r.store, id = meta.id, format = r.exportFormat
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let data = try store.load(id: id, includeIMU: format == .csv)
                let file = Exporter.export(data, format: format)
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appendingPathComponent(file.filename)
                try file.data.write(to: url)
                DispatchQueue.main.async { exporting = false; shareItem = ShareItem(url: url) }
            } catch {
                DispatchQueue.main.async { exporting = false; errorText = "書き出しに失敗しました: \(error.localizedDescription)" }
            }
        }
    }
}

private extension LocationSample {
    var latitude: Double { lat }
    var longitude: Double { lon }
}

struct ShareItem: Identifiable { let id = UUID(); let url: URL }

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
