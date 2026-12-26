<div align="center">
    <h1>TSUZURA</h1>
    <img src="Resources/tsuzura.png" alt="TSUZURAのロゴ" width="256" />
    <h3>葛籠</h3>
    <p>ファイルエクスプローラーと簡易エディターをNeovimのような操作感で使えるmacOSアプリ</p>
    <p>
        <a href="https://github.com/tadashi-aikawa/tsuzura/releases/latest"><img src="https://img.shields.io/github/release/tadashi-aikawa/tsuzura" alt="release" /></a>
        <a href="https://github.com/tadashi-aikawa/tsuzura/actions/workflows/ci.yml"><img src="https://github.com/tadashi-aikawa/tsuzura/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
        <a href="https://github.com/tadashi-aikawa/tsuzura/blob/main/LICENSE"><img src="https://img.shields.io/github/license/tadashi-aikawa/tsuzura" alt="License" /></a>
    </p>
</div>

---

[グローバルホットキー](docs/settings.md#グローバルホットキー)ひとつで、どこからでも呼び出せます。

![TSUZURAで旅行ノートの京都.mdにカーソルを合わせ、右側に旅程の表と持ち物リストをプレビューしているウィンドウ](docs/tsuzura.webp)

## インストール

Apple silicon 搭載の Mac と macOS 26 以降が必要です。

```sh
brew install --cask tadashi-aikawa/tap/tsuzura
```

手動で入れる場合は、[Releases](https://github.com/tadashi-aikawa/tsuzura/releases/latest) から `TSUZURA-<version>.zip` をダウンロード・展開し、`TSUZURA.app` を `/Applications` に移動します。

> [!NOTE]
> TSUZURA は自己署名の未公証アプリです。初回起動がブロックされた場合は、システム設定の「プライバシーとセキュリティ」で「このまま開く」を選んでください。

## 基本操作

初回はホームフォルダが開きます。緑のカーソルを動かすと、右側にファイルの内容やフォルダの中身が表示されます。

| 一覧での入力 | 操作 |
| --- | --- |
| `j` / `k` | 下の行へ / 上の行へ |
| `l` / `h` | フォルダに入る / 親フォルダへ戻る |
| Enter | テキスト・画像・動画・音声・3Dモデルは同じペインで、ほかのファイルは既定のアプリで開く |
| `gx` | どのファイルも既定のアプリで開く |
| `,m` / `,M` | 更新日時の古い順 / 新しい順に並べ替える。`,,` で標準に戻す |
| `/` | 今の一覧で名前を検索する |
| `f` | サブフォルダも含めて名前やパスで探す |
| `r` | 最近エディターで開いたファイルを選び、Enterで編集する |
| `yy` / `x` | コピー / 切り取り。貼り付け先で `p` |
| `c` / `o` | 名前の変更 / 新規作成。フォルダを作るときは名前の末尾に `/` |
| `dd` / `u` | ゴミ箱へ移動 / 直前の操作を取り消す |
| Ctrl+W → `v` | 左右に分割。Ctrl+W → `w` で次のペインへ |
| `t` / ⌘T | 同じフォルダを新しいタブで開く |
| `gt`、Ctrl+Tab | 次のタブへ |
| `gT`、Ctrl+Shift+Tab | 前のタブへ |
| タブを横にドラッグ | タブを並べ替える |
| タブ右端の × | そのタブを閉じる |
| `P` | プレビューの表示を切り替える |
| `q` | 今のペインを閉じる。タブ内で最後のペインなら ⌘W と同じ |
| ⌘W | 今のタブを閉じる。最後のタブではTSUZURAを隠す |

TSUZURAを終了するには ⌘Q を使います。

### テキストを探して編集する

1. 一覧で `f` に続けてファイル名の一部を入力します。
2. ↓・↑ で候補を選び、Enter でそのファイルのあるフォルダへ移動します。
3. もう一度 Enter でファイルを開き、`i` で入力を始めます。
4. Esc で入力を終え、`:wq` に続けて Enter で保存して一覧に戻ります。

編集できるのは 1 MiB 以下の UTF-8 テキストです。

## 操作ガイド

- [一覧とファイル操作](docs/files.md) — 並べ替え、複数選択、ペイン分割、タブ、取り消し
- [ファイルの検索](docs/search.md) — フォルダ履歴 `z`、全文検索 `F`、Gitの変更 `gs`
- [Gitビュー](docs/git-view.md) — コミットグラフ、差分、ステージとコミット
- [プレビュー](docs/preview.md) — Markdown、画像、ソースコード
- [エディター](docs/editor.md) — Vimのキー操作、本文の検索、保存
- [設定と外部アプリとの連携](docs/settings.md) — 外観、フォント、グローバルホットキー、ripgrep、URLスキーム

[ソースからビルドする](docs/build.md) · [ライセンス](LICENSE)
