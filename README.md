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

Vimのキーを知らなくても、矢印キー、⌘ を使うショートカット、マウスでファイルを操作できます。今使える操作とキーは、右クリックメニューやメニューバーで探せます。

右の列が空欄の操作には、「Vimのキー」の列にあるキーを使います。

一覧とGitビューでは、**`g` に続けて `?` を入力すると、キーマップが開きます。** エディターではノーマルモードで使えます。

### 一覧の移動と検索

初回はホームフォルダが開きます。緑のカーソルを動かすと、右側にファイルの内容やフォルダの中身が表示されます。

| 操作 | Vimのキー | 矢印・⌘・マウス |
| --- | --- | --- |
| 下の行へ / 上の行へ | `j` / `k` | ↓ / ↑ |
| 先頭へ / 末尾へ | `gg` / `G` | Home / End |
| 1ページ下へ / 上へ | | PageDown / PageUp |
| フォルダに入る | `l` | →、Enter、ダブルクリック |
| 親フォルダへ移動する | `h` | ←、パスの左の「親フォルダ」をクリック |
| 履歴を戻る / 進む | Ctrl+O / Ctrl+I | ⌘O / ⌘I、パスの左の「戻る」/「進む」をクリック |
| ファイルを開く | `l` | Enter、ダブルクリック |
| ファイルを既定のアプリで開く | `gx` | ファイルの行を右クリックして「既定のアプリで開く」 |
| プレビューの表示を切り替える | `P` | |
| 更新日時の古い順 / 新しい順 / 標準に並べる | `,m` / `,M` / `,,` | 行の下の余白を右クリックして「並べ替え」 |
| 今の一覧で名前を検索する | `/` | |
| サブフォルダも含めて名前やパスで探す | `f` | |
| 最近エディターで開いたファイルを編集する | `r` → 候補を選んで Enter | |

- Enter、ダブルクリック、`l` で開くと、編集できるテキスト・画像・動画・音声・3Dモデルは同じペインに表示されます。ほかのファイルは既定のアプリで開きます。
- 一覧ではマウスの第4ボタンで履歴を戻り、第5ボタンで進めます。

### ファイルの選択と操作

| 操作 | Vimのキー | 矢印・⌘・マウス |
| --- | --- | --- |
| 範囲を選ぶ | `v` のあとにカーソルを移動 | Shift+↓ / Shift+↑、Shift+クリック |
| 1行ずつ選択を切り替える | | ⌘クリック |
| すべて選ぶ | | ⌘A |
| コピーする | `yy`、選択中は `y` | ⌘C |
| 切り取る | `x` | ⌘X |
| 今のフォルダに貼り付ける | `p` | ⌘V |
| 名前を変更する | `c` | F2、行を右クリックして「名前を変更」 |
| ファイルを作る | `o` | 行の下の余白を右クリックして「新規作成」 |
| フォルダを作る | `o` で名前の末尾に `/` を付ける | ⌘⇧N |
| ゴミ箱へ移動する | `dd`、選択中は `d` | ⌘⌫ |
| 直前のファイル操作を取り消す / やり直す | `u` / Ctrl+R | ⌘Z / ⌘⇧Z |

選択中は Enter、ダブルクリック、`l` のどれでもファイルを既定のアプリで開きます。Esc で選択をすべて解除できます。

### タブとペイン

| 操作 | Vimのキー | 矢印・⌘・マウス |
| --- | --- | --- |
| 同じフォルダを新しいタブで開く | 一覧で `t` | ⌘T、最後のタブの右の「+」をクリック |
| 次のタブへ / 前のタブへ | `gt` / `gT` | Ctrl+Tab / Ctrl+Shift+Tab、⌘⇧] / ⌘⇧[ |
| 左から1〜8番目のタブへ / 最後のタブへ | | ⌘1〜⌘8 / ⌘9 |
| 指定したタブへ移動する | | タブをクリック |
| タブを並べ替える | | タブを横にドラッグ |
| タブを閉じる | | ⌘W、タブ右端の × をクリック、タブを中クリック |
| 閉じたタブを開き直す | | ⌘⇧T |
| ペインを左右に分割する | Ctrl+W → `v` | |
| カーソル行を右の新しいペインに開く | Ctrl+Enter | ⌘Enter、行を右クリックして「右に開く」 |
| 次のペインへ移動する | Ctrl+W → `w` | 移動先のペインをクリック |
| 今のペインを閉じる | 一覧で `q` | |

タブ内で最後のペインなら、`q` は ⌘W と同じです。最後のタブでは、タブを残したままTSUZURAを隠します。終了するには ⌘Q を使います。

### テキストを探して編集する

エディターはVimのキーで操作します。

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
