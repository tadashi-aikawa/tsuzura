# ビルドと起動

macOS 26以降とSwift 6.2以降が必要です。

```sh
./scripts/make-app.sh debug
open .build/TSUZURA.app
```

## ライセンス

アプリバンドルの `Contents/Resources/Licenses/` にライセンス文を5ファイル同梱します。[TSUZURA](../LICENSE)、TOMLKit、toml++、markdown-itに加え、Shikiとその文法・テーマ・依存ライブラリのライセンスを収録しています。
