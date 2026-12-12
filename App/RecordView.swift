import SwiftUI
import CoreLocation
import MichifudeCore

// 仕様: docs/spec/raw-logger.md#81-記録タブ
struct RecordView: View {
    @EnvironmentObject var r: RecorderService

    var body: some View {
        NavigationView {
            Group {
                if r.isRecording { recordingBody } else { idleBody }
            }
            .navigationTitle("記録")
            .navigationBarTitleDisplayMode(.inline)
        }
        .navigationViewStyle(.stack)
    }

    // MARK: 記録していないとき: モード・プリセットの選択と開始ボタン
    private var idleBody: some View {
        VStack(spacing: 24) {
            Form {
                Section("モード") {
                    Picker("モード", selection: $r.selectedMode) {
                        ForEach(RecordingMode.allCases, id: \.self) { Text(Fmt.modeName($0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Section("プリセット") {
                    Picker("プリセット", selection: $r.selectedPreset) {
                        ForEach(Preset.allCases, id: \.self) { Text(Fmt.presetName($0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    InfoRow("空き容量", Fmt.bytes(r.freeBytes))
                    if r.authorization != .authorizedAlways {
                        Text(permissionHint).font(.footnote).foregroundColor(.orange)
                    }
                }
            }
            Button(action: { r.start() }) {
                Text("開始")
                    .font(.title2.bold())
                    .foregroundColor(.white)
                    .frame(width: 104, height: 104)   // 仕様: 88 pt 以上。4 インチ機でも Form が潰れない大きさ
                    .background(Circle().fill(Color.red))
            }
            .accessibilityLabel("記録を開始")
            .padding(.bottom, 12)
        }
    }

    private var permissionHint: String {
        switch r.authorization {
        case .denied, .restricted: return "位置情報が許可されていないため、記録を開始できません。「設定」タブから許可してください。"
        case .authorizedWhenInUse: return "画面を消している間も記録するには、位置情報を「常に許可」にしてください。"
        default: return "初回の記録開始時に、位置情報の許可を求めます。"
        }
    }

    // MARK: 記録中: 文字だけの表示(地図は描かない)
    // 小さい画面(iPhone SE 第1世代: 320×568 pt)でも収まるよう、高さが足りないときは文字とボタンを縮める。
    private var recordingBody: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 520
            VStack(spacing: compact ? 6 : 16) {
                HStack(spacing: 8) {
                    Circle().fill(r.isStandby ? Color.orange : Color.red).frame(width: 14, height: 14)
                    Text(r.isStandby ? "待機中" : "記録中").font(.title3.bold())
                    Spacer()
                    Text(Fmt.modeName(r.currentMode)).font(.headline).foregroundColor(.secondary)
                }
                .padding(.horizontal)

                Text(Fmt.duration(r.elapsed))
                    .font(.system(size: compact ? 40 : 56, weight: .semibold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.5)

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(Fmt.speed(r.speedKmh))
                        .font(.system(size: compact ? 64 : 88, weight: .bold, design: .rounded)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Text("km/h").font(.title3).foregroundColor(.secondary)
                }

                HStack(spacing: compact ? 4 : 16) {
                    stat("距離", Fmt.distance(r.distanceMeters))
                    stat("GPS精度", accuracyText)
                    stat("空き容量", Fmt.bytes(r.freeBytes))
                }
                .padding(.horizontal, 8)

                Spacer(minLength: 0)
                LongPressStopButton(size: compact ? 96 : 120) { r.stop() }
                    .padding(.bottom, compact ? 8 : 24)
            }
            .padding(.top, 8)
        }
    }

    private var accuracyText: String {
        guard let a = r.horizontalAccuracy, a >= 0 else { return "測位中" }
        return String(format: "±%.0f m", a)
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption).foregroundColor(.secondary)
            Text(value).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
    }
}

/// 仕様: 停止は 1 秒の長押し。1 秒未満で離したときは停止しない。長押しの進み具合をボタン上に表示する。
struct LongPressStopButton: View {
    var size: CGFloat = 120   // 仕様: 88 pt 以上
    var onStop: () -> Void
    @State private var progress: CGFloat = 0
    @State private var pressing = false
    static let holdSeconds = 1.0

    var body: some View {
        ZStack {
            Circle().fill(Color.gray.opacity(0.25))
            Circle().trim(from: 0, to: progress)
                .stroke(Color.red, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 2) {
                Image(systemName: "stop.fill").font(.title2)
                Text("長押しで停止").font(.caption.bold())
            }
            .foregroundColor(.red)
        }
        .frame(width: max(88, size), height: max(88, size))
        .contentShape(Circle())
        .onLongPressGesture(minimumDuration: Self.holdSeconds, maximumDistance: 60, pressing: { p in
            pressing = p
            if p {
                withAnimation(.linear(duration: Self.holdSeconds)) { progress = 1 }
            } else {
                withAnimation(.easeOut(duration: 0.15)) { progress = 0 }
            }
        }, perform: {
            progress = 0
            onStop()
        })
        .accessibilityLabel("記録を停止(1秒長押し)")
    }
}
