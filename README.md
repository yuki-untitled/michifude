# michifude（道筆）

iPhone 向け GPS ロガー。バイク・ドライブ等の走行ルートを GPX / KML / KMZ / CSV で書き出す。
仕様: [docs/spec/raw-logger.md](docs/spec/raw-logger.md)

## 構成
- `Sources/MichifudeCore/` — UI・OS API に依存しないロジック(待機判定、モード切替、距離、書き出し、ログ保存)
- `Tests/MichifudeCoreTests/` — 上記のテスト(受入基準に対応)
- `App/` — SwiftUI アプリ(CoreLocation / CoreMotion / MapKit)
- `project.yml` — XcodeGen の設定(`michifude.xcodeproj` はここから生成する)

## ビルド
```sh
brew install xcodegen          # 初回のみ
xcodegen generate              # michifude.xcodeproj を生成
open michifude.xcodeproj
```
実機で動かすには、`project.yml` の `PRODUCT_BUNDLE_IDENTIFIER` と `DEVELOPMENT_TEAM` を自分のものにしてから、再度 `xcodegen generate` する。

## テスト
```sh
swift test                     # コアのテスト(Mac 上で実行)
```

## シミュレーターでの動作確認(Debug ビルドのみ)
環境変数 `MICHIFUDE_AUTOSTART=vehicle`(`walking` / `cycling` / `auto` も可)で、起動直後に記録を開始する。
```sh
SIMCTL_CHILD_MICHIFUDE_AUTOSTART=vehicle xcrun simctl launch <UDID> <bundle id>
xcrun simctl location <UDID> start --speed=15 35.680,139.760 35.685,139.760   # 走行
xcrun simctl location <UDID> start --speed=0.1 35.685,139.760 35.686,139.760  # 停止相当(待機に入る)
```
