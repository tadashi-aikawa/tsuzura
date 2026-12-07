# TSUZURA

Vimのキー操作でフォルダを移動し、ファイルを既定のアプリで開くmacOS用ファイルエクスプローラーです。

## リポジトリ構成

- `Sources/TsuzuraCore/` にペインの状態、キー解釈、フォルダの読み込みとファイルシステムのプロトコルがあります。
- `Sources/Tsuzura/` にAppKitのウィンドウと一覧、キーイベントの変換と配送、終了時のフォルダ保存があります。
- `Tests/TsuzuraCoreTests/` にSwift Testingのテストがあります。
- `Resources/Info.plist` と `scripts/make-app.sh` でアプリバンドルを組み立てます。

## 設計の前提

- ウィンドウはペインの一覧とアクティブなペインを持ちます。アプリがアクティブになると全ペインを読み直します。
- AppKitは現在のASCIIキーボード配列で文字を取得し、修飾キーとともにアクティブなペインへ届けます。キーの割り当てはCoreの `PaneKeys` にあります。
- フォルダの列挙と並べ替えはバックグラウンドで行います。`PaneState` は最新の読み込み結果だけを反映します。
- 読み込み中も `h` で親へ戻れます。行に対するキー操作は破棄します。
- カーソルはパスで追跡します。選択は同じパス、ボリューム、ファイルIDがそろった行に引き継ぎます。
- Coreのファイルシステムアクセスは `FileSystem` を通します。ファイルとパッケージはAppKitが既定のアプリで開きます。
- 終了時のアクティブなフォルダをUserDefaultsに保存します。初回と保存先のフォルダが消えたときはホームを開きます。
- App Sandboxは使いません。

## コミット規約

Conventional Commits形式で日本語のdescriptionを使います。

owleryメンバーの作業ではauthorをメンバー名にします。委譲時のコミット禁止指示があればそちらを優先します。

## ビルドとテスト

macOS 26以降とSwift 6.2以降が必要です。

```sh
swift build
swift test
./scripts/make-app.sh debug
open .build/TSUZURA.app
```

- CIはビルド、`TsuzuraCoreTests`、アプリバンドルの組み立てを検証します。
- テストのファイル操作は一時フォルダで行います。
- 署名には `tsuzura-dev` を使います。`CODESIGN_IDENTITY` で変更できます。証明書がなければad-hoc署名になります。
