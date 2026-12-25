# TSUZURA

Vimのキー操作でフォルダを移動し、テキストを編集できるmacOS用ファイルエクスプローラーです。

## リポジトリ構成

- エディターのキー解釈・本文・保存は `Sources/TsuzuraCore/`、日本語入力・描画は `Sources/Tsuzura/FileEditorView.swift` にあります。シンタックスハイライトの解析と描画時の文字色は `Sources/Tsuzura/EditorSyntax.swift` が担当します。設計は [docs/editor-design.md](docs/editor-design.md) にあります。
- `Sources/TsuzuraCore/` にペインの状態、キー解釈、一覧の読み込み、ファイル操作と項目ごとの結果があります。
- `Sources/Tsuzura/` にAppKitのウィンドウとペイン、名前の入力、クリップボードとドラッグ、アプリを隠すときと終了するときにアクティブなペインのフォルダを保存する処理があります。
- `Tests/TsuzuraCoreTests/` にSwift Testingのテストがあります。
- `Tests/TsuzuraTests/` に非表示ウィンドウで実行するAppKitの回帰テストがあります。
- `Resources/Info.plist` と `scripts/make-app.sh` でアプリバンドルを組み立てます。
  - アプリバンドルの `Contents/Resources/Licenses/` にライセンス文を8ファイル同梱します。GitビューのVue・差分ライブラリ・Pele・アイコンと依存ライブラリのライセンスと、描画差分を写したparliamentの扱いは `git-view.txt` にまとめます。MarkdownプレビューのPeleも同じ版なので、ここに含めます。Shikiの文法・テーマ・依存ライブラリのライセンスは `shiki.txt` にまとめます。
  - `Resources/git-logo.svg` はGit公式ロゴです。作者と利用条件を `git-logo.txt` に同梱します。`Resources/git-branch.svg` はGitビューの `GraphRefIcon.vue` と同じOcticonsの `git-branch` です。ライセンスは `git-view.txt` に含めます。
  - `Resources/markdown-it.min.js` は markdown-it 15.0.3 の公式npm配布版です。`Resources/markdown-preview.js` と `Resources/markdown-preview.css` でMarkdownの本文を描画します。
  - `Resources/markdown-mermaid.min.js` はMarkdownプレビューのmermaidの図を描くPeleです。`scripts/git-view/` の `npm run bundle` が、描画差分と同じ `markdown/mermaid.ts` から作ります。
  - `Resources/shiki.min.js` はShiki 4.6.1、JavaScriptの正規表現エンジン、プレビューとエディターで使う文法とGitHubのテーマをまとめたものです。ファイル名と文法の対応はCoreの `PreviewLanguage` にあります。
  - `Resources/git-graph.min.js` と `Resources/git-graph.css` でGitビューのコミットグラフを描画します。ファイルツリーとソース差分は `Resources/git-diff.min.js` と `Resources/git-diff.css` で描画します。Vueのコンポーネントとバンドル用のスクリプトは `scripts/git-view/` にあります。
  - `Resources/model-view.min.js` はGLBを描くthree.js 0.188.0です。`scripts/model-view/` の `npm run bundle` が作ります。ライセンスは `model-view.txt` に同梱します。
  - `Resources/tomlplusplus-LICENSE.txt` は TOMLKit が含む toml++ のライセンス文です。
- `Resources/tsuzura.png` は「雀のつづら」の元画像を変換したもので、アプリアイコンとウィンドウ右上の雀に使います。元画像のパスと変換手順は [docs/logo.md](docs/logo.md) にあります。
- `./scripts/make-icon.sh` で `Resources/tsuzura.png` から `Resources/tsuzura.icns` を再生成します。
- `./scripts/make-loading.sh` で `Resources/tsuzura.png` から、Gitビューの読み込み中の雀の3枚の層 `Resources/git-loading-{back,sparrow,front}.webp` を再生成します。

## 設計の前提

- ファイル操作で内容が変わったフォルダを表示するペインも読み直します。コピーではコピー先、移動では移動元と移動先が対象です。切り取り表示は全ペインで更新します。アプリがアクティブになると全ペインを読み直します。
  - これらの処理と非アクティブになったときの入力の破棄、終了時の未保存の確認とファイル操作の判定には裏のタブも含めます。
  - 取り消しとやり直しでも、内容が変わったフォルダを表示するペインを読み直します。操作したペイン以外では外部の変更として扱います。
- AppKitは現在のASCIIキーボード配列で文字を取得し、修飾キーとともにアクティブなペインへ渡します。Coreの `PaneKeys` が一覧、`PanePrefixKeys` がペイン操作、`VimEditor` がエディターのキーを解釈します。
- Coreのファイルシステムアクセスは `FileSystem` を通します。一覧の Enter と `l` は1 MiB以下でNULを含まないUTF-8の通常ファイルを同じペインで編集し、画像・動画・音声・3Dモデルを同じペインで表示します。ほかのファイルとパッケージは既定のアプリで開きます。
- 名前とパスの入力中はキーの割り当てと一覧の再読み込みを止めます。入力欄からフォーカスが移った場合は編集を取り消します。
- App Sandboxは使いません。

## 設計ノート

機能ごとの設計は `docs/*-design.md` にあります。**触る前に、下の表から触る場所の行を引き、ノートを最後まで読みます**。コードを読んだだけで直し始めません。複数の行に当たるときは、どの行のノートも読みます。括弧の中は主なファイルの名前です。

| 触る場所 | 触る前に読むノート |
|---|---|
| 設定ファイルの読み込みと項目・外観・フォント・グローバルホットキー(`TsuzuraConfig`・`GlobalHotKeyController`・`PaneFont`) | `docs/settings-design.md` と、その設定を使う機能の行のノート |
| タブ・ペインの分割と移動・閉じる・隠す・終了・ウィンドウの大きさと復元・タイトルバー・`g?`・メニュー(`TabList`・`TabBar`・`PaneLayout`・`PaneWorkspace`・`KeymapView`・`MainMenu`・`ShortcutMenu`) | `docs/window-design.md` |
| `open -a`・`tsuzura://edit`(`ExternalOpenRequest`) | `docs/external-open-design.md` |
| 画像・動画・音声・3Dモデルの全面表示・`tsuzura://view`(`MediaKind`・`MediaView`・`MediaWebView`・`scripts/model-view/`) | `docs/media-view-design.md`<br>`docs/external-open-design.md` |
| 一覧の表示・並べ替え・カーソルと選択・`gr`・フォルダの履歴・`/` の検索・`s` のジャンプ・隠しファイル・パスの行・ステータス行(`PaneState`・`FileListView`・`RowJump`) | `docs/list-design.md` |
| 一覧と `f`・`F` の候補のGitの印・ステータス行のブランチ名(`GitStatus`・`GitStatusLoader`) | `docs/list-design.md` |
| コピー・移動・改名・新規作成・ゴミ箱・取り消しとやり直し・クリップボード・ドラッグとドロップ・操作の結果の演出(`FileOperations`・`FileUndo`・`FilePasteboard`・`FileDrop`・`RowFeedback`) | `docs/files-design.md` |
| `f`・`z`・`r`・`e`・`gs`・`gz`・パス入力・全文検索の `F`・エディターの ⌘J・候補一覧(`DescendantSearch`・`PathInput`・`PathListFilter`・`GrepSearch`・`GitRepositories`・`PathCompletionList`) | `docs/search-design.md` |
| プレビューの対象と比率・フォルダの中身・テキスト・Shikiの色・下端の項目情報(`PreviewController`・`FolderPreviewList`・`PreviewLanguage`) | `docs/preview-design.md` |
| 候補を選んでいる間のプレビュー(`GitChangePreview`) | `docs/preview-design.md`<br>`docs/search-design.md` |
| Markdownのプレビュー(`WebPreview`・`Resources/markdown-preview.js`・`MarkdownImageLookup`) | `docs/preview-markdown-design.md`<br>`docs/preview-design.md` |
| プレビューと描画差分で共用するmermaid(`scripts/git-view/markdown/mermaid.ts`) | `docs/preview-markdown-design.md`<br>`docs/git-view-markdown-design.md` |
| エディターのキー・オペレーター・テキストオブジェクト・本文の検索・`s` のジャンプ・ジャンプリスト(`VimEditor`・`EditorBuffer`・`EditorSearch`) | `docs/editor-keys-design.md`<br>`docs/editor-design.md` |
| エディターの `gf`・`gx`(`EditorLink`・`EditorWikiLink`) | `docs/editor-keys-design.md`<br>`docs/editor-design.md`<br>開き方は `docs/search-design.md` |
| エディターの開閉・保存・本文の共有・Git差分のガター・シンタックスハイライト・折り返し・スクロール・`Space o`(`FileEditorView`・`EditorFile`・`EditorGitDiff`・`EditorSyntax`) | `docs/editor-view-design.md`<br>`docs/editor-design.md` |
| Gitビューの `gl`・行の移動・範囲選択・`/` の検索・境目のドラッグ・Enterで開くエディター・読み直し・閉じる(`GitView`・`GitViewState`・`GitViewSplit`) | `docs/git-view-design.md` |
| コミットグラフの行・作者の画像・読み込み中の雀・ほかのworktreeの行・`F` の絞り込み(`GitCommitGraph`・`GitAuthorImages`・`GitWorktreeIdentity`・`GitCommitFilter`・`CommitHistory.vue`) | `docs/git-view-graph-design.md`<br>`docs/git-view-design.md` |
| ブランチとタグの一覧・ラベルの固定・fetch・pull・push・自動fetch(`GitSync`・`GitPushPanel`・`PaneOperations`・`HistoryRefs.vue`) | `docs/git-view-refs-design.md`<br>`docs/git-view-design.md` |
| Gitビューのファイルツリー・「見出し」タブの操作・ステージ・コミット・変更を戻す操作・`o`(`GitStaging`・`GitCommitPanel`・`GitDiscardPanel`・`DiffFileTree.vue`) | `docs/git-view-files-design.md`<br>`docs/git-view-design.md` |
| Gitビューのソース差分・比べ方・画像の新旧の並置・`s` の並べ方・変更のかたまりの移動(`GitDiff`・`GitDiffContent`・`DiffSourceView.vue`・`DiffImagePair.vue`) | `docs/git-view-diff-design.md`<br>`docs/git-view-design.md` |
| GitビューのMarkdown描画差分・その中の画像と図・見出しの一覧の描画(`scripts/git-view/markdown/`・`GitImageLoader`) | `docs/git-view-markdown-design.md`<br>`docs/git-view-diff-design.md` |

- 機能の設計を変えたら、このファイルではなく、表にあるノートを直します。
  - このファイルへ足すのは、どの機能を触るときにも要る決まりだけです。
- ノートの中のパスは、リポジトリのルートからの相対パスです。リンク先だけは、ノートからの相対パスで書きます。
- 利用者向けの操作ガイドは、`-design` の付かない `docs/*.md` です。設計の説明は書きません。
- ノートは1つ40,000バイトまで、このファイルは30,000バイトまでです。超えそうなら話題で分け、表に行を足します。
  - 理由: 1つの変更で2〜3個のノートを読んでも、読む量が膨らまないようにするためです。
  - ノートかこのファイルを変えたら `./scripts/check-docs.sh` を実行します。大きさと、表とノートの過不足を検査します。CIでも実行します。

## コミット規約

Conventional Commits形式で日本語のdescriptionを使います。

owleryメンバーの作業ではauthorをメンバー名にします。委譲時のコミット禁止指示があればそちらを優先します。

## ビルドとテスト

macOS 26以降とSwift 6.2以降が必要です。

```sh
swift build
./scripts/test-shard.sh all
./scripts/make-app.sh debug
open .build/TSUZURA.app
```

- CIはビルド、CoreとAppKitのテスト、アプリバンドルの組み立てを検証します。
  - テストは `scripts/test-shard.sh` で4つの組に分け、別々のジョブで同時に実行します。ジョブの中では直列です。
    - 組はテストのファイル名で決めます。4番目の組は残りすべてを実行するので、新しいテストファイルを書き足さなくても漏れません。
    - 組の所要時間が偏ったら、スクリプトの `FILES_1`〜`FILES_3` の間でファイルを移します。
  - 依存ライブラリを含む `.build` をキャッシュします。Swift・SDK・`Package.swift`・`Package.resolved` のどれかが変わると作り直します。
- 手元の全テストは `./scripts/test-shard.sh all` で実行します。ビルドしてから、CIと同じ4つの組を別々のプロセスで同時に実行します。
  - CPUをほぼ使い切るので、優先度を下げ、マシン全体で1つずつ実行します。別のworktreeやセッションで `all` が実行中なら、終わるまで待ってからビルドを始めます。待つ間は `waiting for another test run` と実行中のパスを表示します。
    - 待ち時間が加わるので、Agentはバックグラウンドで実行します。
    - 組の番号の指定と `swift test --filter` は待ちません。
  - 1つのプロセスの中では `--no-parallel` で直列に実行します。並行にすると、AppKitのテストが時間切れになります。一部だけを実行するときは `nice -n 10 swift test --no-parallel --filter <名前>` を使います。
    - `nice` を付けるのは、複数のセッションのテストが重なっても、人が使っているアプリを操作できるようにするためです。
  - 失敗した組はログを残し、そのパスを表示します。
  - `swift build` と `swift test` が一時フォルダに残すファイルを溜めないよう、`TMPDIR` を使い捨ての `/tmp/tsuzura-test-tmp.*` に替えて実行します。終わったときも途中で止めたときも、スクリプトがこのフォルダを消します。
    - SwiftPMの `.build` のロックも `TMPDIR` にあるので、スクリプトの外の `swift build` や `swift test` とは待ち合いません。同じworktreeでは同時に実行しないでください。
    - `FileManager.temporaryDirectory` は `TMPDIR` を見ません。テストが作るフォルダは元の一時フォルダにできるので、テストの中で消します。途中で止めたテストの分は残ります。
  - 途中でMacがスリープすると、待っていたテストが時間切れで失敗します。`pmset -g log` でスリープの時刻を確かめてから再実行します。
  - 非表示ウィンドウでQuick LookのHTML描画時のHTTP要求を計測するには `TSUZURA_QUICK_LOOK_HTTP_TEST=1 swift test --no-parallel --filter quickLookHTMLDrawsWithoutRemoteRequests` を実行します。サムネイル生成は `python3 scripts/check-quick-look-html.py` で計測します。
  - 色付け時間の計測は `TSUZURA_PREVIEW_BENCHMARK=1 swift test --no-parallel --filter syntaxPreviewMeasures16KiBInWebKit` で実行します。
  - エディターの初回描画・1文字の入力・再解析の計測は `TSUZURA_EDITOR_BENCHMARK=1 swift test --no-parallel --filter editorSyntaxMeasuresOpenAndInsert` で実行します。
  - CIでは成功を示す集計行 `Test run with … passed` が出なければ失敗にします。
- CoreのTOMLの解釈にはTOMLKit 0.6.0を使います。バージョンは `Package.swift` と `Package.resolved` で固定します。
- Gitビューの更新時は `scripts/git-view/` で `npm ci --ignore-scripts` と `npm run bundle` を順に実行します。生成したJS・CSSとライセンス文をコミットします。
  - 生成したJSは直接直しません。`.gitattributes` で `Resources/*.min.js` を `git diff --check` の空白の検査から外しています。
- Shikiの更新時だけ `scripts/shiki/` で `npm ci --ignore-scripts` と `npm run bundle` を順に実行します。通常のビルドとテストでは、コミット済みのJSとライセンス文を使います。
- three.jsの更新時だけ `scripts/model-view/` で、Shikiと同じ2つのコマンドを実行します。
- テストのファイル操作は一時フォルダで行い、ゴミ箱にはテスト用の移動先を使います。
- `CODESIGN_IDENTITY` の指定がなければ `tsuzura-dev` を探し、見つからなければ ad-hoc 署名を使います。通常の CI は `CODESIGN_IDENTITY=-` で ad-hoc 署名を指定します。

## リリース方法

- 初回リリースの前に、後続に `feat` がある初期コミットを指す基準タグ `v0.0.0` をリモートへ反映します。初回は `0.1.0` です。
- main で Release ワークフローを手動起動します。semantic-release がバージョンを決め、GitHub Releases に ZIP を公開します。公開に成功すると `tadashi-aikawa/homebrew-tap` の `Casks/tsuzura.rb` を更新します。
  - タグを作成する前に、`git push --dry-run` で tap への認証を確認します。
- Release ワークフローには `MACOS_CERT_P12_BASE64`、`MACOS_CERT_PASSWORD`、`TAP_GITHUB_TOKEN` が必要です。署名に使う PKCS#12 には `tsuzura-dev` と対応する秘密鍵を含めます。
- `./scripts/build_release.sh <version>` で `dist/TSUZURA-<version>.zip` を作ります。`CI=true` では `tsuzura-dev` の署名が必要です。
  - ZIPを展開し、ライセンス文8ファイルとGitのアイコン、プレビュー・Gitビュー・3Dモデル用のJS・CSSを検証します。
- `./scripts/render_cask.sh <version> <sha256>` で Cask を標準出力に書き出します。
- semantic-release の依存は `.github/release/package.json` と `pnpm-lock.yaml` で固定します。pnpm を更新するときは `release.yml` と `package.json` のバージョンをそろえ、lockfile を作り直します。

### tap 更新だけに失敗した場合

`TAP_GITHUB_TOKEN` を環境変数に設定し、リポジトリのルートで公開済みのバージョンを指定して実行します。Cask の SHA-256 は公開済み ZIP と一致する必要があります。

```sh
version=0.1.0
gh release download "v$version" --repo tadashi-aikawa/tsuzura \
  --pattern "TSUZURA-$version.zip" --dir dist --clobber &&
  ./scripts/update_tap.sh "$version"
```
