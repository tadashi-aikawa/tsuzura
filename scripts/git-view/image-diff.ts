/**
 * 画像の差分の強調。新旧を左上でそろえて画素を比べ、変わった画素を赤で塗り、
 * 変わらない画素は変更後の画素を薄くして残す。TSUZURAで足した見せ方で、parliamentには無い。
 */

/** `ImageData` と同じ形。テストではキャンバス無しで組む */
export type Pixels = { width: number; height: number; data: Uint8ClampedArray };

/**
 * 比べる画素の上限。これを超える画像は計算しない。
 * 1600万画素でRGBAの配列が1枚64 MB。新旧の2枚を持ち、出力は変更後の配列へ上書きする
 */
export const MAX_DIFF_PIXELS = 16_000_000;

/**
 * 同じとみなす色の差。どれかの成分がこれより離れたら変わった画素にする。
 * 0にすると、同じ見た目でも書き出し直しで揺れた画素まで赤くなる
 */
export const PIXEL_TOLERANCE = 8;

/** 変わった画素の色。差分の削除と同じ赤系で、ライトでもダークでも背景から浮く */
const CHANGED: readonly [number, number, number, number] = [229, 72, 77, 255];
/** 変わらない画素の濃さ。形は追えて、赤が主役になる薄さ */
const UNCHANGED_ALPHA = 0.22;

/**
 * 同じ大きさの2枚(大きさの違う画像は、大きいほうの寸法のキャンバスへ左上でそろえて描いたもの)を比べる。
 * `out` へ強調した姿を書き、変わった画素の数を返す。`out` は `after` と同じ配列でよい(画素ごとに読んでから書く)
 */
export function diffPixels(before: Pixels, after: Pixels, out: Pixels): number {
  const { width, height } = out;
  if (before.width !== width || after.width !== width || before.height !== height || after.height !== height) {
    throw new RangeError("画像の大きさがそろっていません");
  }
  const a = before.data;
  const b = after.data;
  const o = out.data;
  let changed = 0;
  for (let i = 0; i < width * height * 4; i += 4) {
    // 見える色で比べる。色に不透明度を掛けるので、透明に近い画素の色の違いは見えた分だけ数える。
    // 外側の透明どうしは色が違っても同じ画素になる。
    const alphaA = a[i + 3];
    const alphaB = b[i + 3];
    const near = (k: number) => Math.abs(a[i + k] * alphaA - b[i + k] * alphaB) <= PIXEL_TOLERANCE * 255;
    const same = Math.abs(alphaA - alphaB) <= PIXEL_TOLERANCE && near(0) && near(1) && near(2);
    if (same) {
      o[i] = b[i];
      o[i + 1] = b[i + 1];
      o[i + 2] = b[i + 2];
      o[i + 3] = Math.round(b[i + 3] * UNCHANGED_ALPHA);
    } else {
      changed++;
      o[i] = CHANGED[0];
      o[i + 1] = CHANGED[1];
      o[i + 2] = CHANGED[2];
      o[i + 3] = CHANGED[3];
    }
  }
  return changed;
}

/** 変わった画素の割合の表示。0より大きければ0.1%未満でも「0%」とは言わない */
export function changedRatio(changed: number, total: number): string {
  if (total <= 0 || changed <= 0) return "0%";
  // 0.1%未満かは丸める前に判定する。0.05% を「0.1%」と言わない
  if (changed * 1000 < total) return "0.1%未満";
  // 千分率を整数で丸める。百分率に10を掛けてから丸めると、28.75 が浮動小数点の誤差で 28.7 になる
  const permille = Math.round((changed * 1000) / total);
  return `${(permille / 10).toFixed(1).replace(/\.0$/, "")}%`;
}
