# ロゴの管理

採用デザインは「雀のつづら」です。

- 元画像は owlery Vault の `shared/images/tsuzura-logo-concepts/a-suzume.webp` にあります。
- `Resources/tsuzura.png` は元画像を変換した 1024×1024 px の透過 PNG です。README とアイコン生成に使います。
- `Resources/tsuzura.icns` は 16、32、128、256、512 ポイントの 1 倍・2 倍画像を収録します。`./scripts/make-app.sh` がバンドルに同梱します。
  - 参照キーは `CFBundleIconFile` です。[Apple Developer Documentation](https://developer.apple.com/documentation/bundleresources/information-property-list/cfbundleiconfile)

元画像から作り直す場合は、リポジトリのルートで実行します。PNG からアイコンだけを再生成する場合は、最後のコマンドを実行します。

```sh
sips -s format png "$HOME/work/owlery/shared/images/tsuzura-logo-concepts/a-suzume.webp" \
  --out Resources/tsuzura.png
./scripts/make-icon.sh
```
