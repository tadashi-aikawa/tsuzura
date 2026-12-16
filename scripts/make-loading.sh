#!/usr/bin/env bash
# Resources/tsuzura.png から、Gitビューの初回の読み込み中に出す雀の3枚の層を作る。
# 奥(つづらの縁の奥側と中)・雀(蓋ごと動く)・手前(縁の手前側と胴)に分け、雀だけを動かす。
# 座標は 1024×1024 px の元画像のもの。手前の縁の上端が 585 px(中央は 584 px まで雀の胴の色)。
# 切り口を変えたら `GitLoadingView.rim` も合わせる。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="$ROOT/Resources/tsuzura.png"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

# 緑の背景を抜き、境目の緑のにじみを1 px削ってぼかす。
magick "$SOURCE" -alpha set -channel A \
  -fx '(g-r>0.06 && g-b>0.10) ? 0 : a' \
  -morphology Erode Disk:1 -blur 0x0.7 +channel "$WORK_DIR/cut.png"

# 白を残すマスクを、切り抜いた画像の不透明度へ掛ける。1つ目の引数が出力で、残りがマスクを描く指定。
mask() {
  local out="$1"
  shift
  magick "$WORK_DIR/cut.png" -alpha extract \( -size 1024x1024 xc:black -fill white "$@" \) \
    -compose Multiply -composite "$WORK_DIR/alpha.png"
  magick "$WORK_DIR/cut.png" "$WORK_DIR/alpha.png" -compose CopyOpacity -composite "$out"
}

# 雀と蓋。縁の両脇の奥側は奥の層に任せる(雀と一緒に沈ませない)。
mask "$WORK_DIR/sparrow.png" -draw 'rectangle 0,0 1023,584' \
  -fill black -draw 'rectangle 0,535 232,584' -draw 'rectangle 734,535 1023,584'
# 縁の手前側と胴。
mask "$WORK_DIR/front.png" -draw 'rectangle 0,585 1023,1023'
# 縁の奥側と中。雀の後ろは元の絵に無いので、縁の色で描く。手前の層が下を隠す。
magick -size 1024x1024 xc:none \
  -fill '#95461b' -draw 'roundrectangle 193,541 822,640 40,40' \
  -fill '#5a2a0e' -draw 'roundrectangle 216,553 800,640 30,30' \
  -fill none -draw 'rectangle 0,600 1023,1023' "$WORK_DIR/back.png"

for layer in back sparrow front; do
  magick "$WORK_DIR/$layer.png" -crop 660x780+182+128 +repage -resize 330x390 \
    -quality 88 -define webp:alpha-quality=100 "$ROOT/Resources/git-loading-$layer.webp"
done
echo "Generated: $ROOT/Resources/git-loading-{back,sparrow,front}.webp"
