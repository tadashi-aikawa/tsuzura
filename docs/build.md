# ビルドと起動

macOS 26以降とSwift 6.2以降が必要です。

```sh
./scripts/make-app.sh debug
open .build/TSUZURA.app
```

## ライセンス

アプリバンドルの `Contents/Resources/Licenses/` にライセンス文を7ファイル同梱します。

- [TSUZURA](../LICENSE)、TOMLKit、toml++、markdown-itはそれぞれのライセンス文を同梱します。
- Shikiには文法・テーマ・依存ライブラリを含みます。
- GitビューにはVue、差分ライブラリ、Pele、Octicons、Material Icon Themeと依存ライブラリを含みます。MarkdownプレビューのPeleもここに含みます。
- [Git公式ロゴ](https://git-scm.com/community/logos)の作者はJason Longです。[CC BY 3.0](https://creativecommons.org/licenses/by/3.0/)に基づくクレジットと表示時の変更内容は [git-logo.txt](../Resources/git-logo-NOTICE.txt) に記載しています。
