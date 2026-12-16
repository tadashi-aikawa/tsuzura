<script setup lang="ts">
/**
 * 画像の新旧を並べる。parliamentの `a4582e7d` の `DiffImagePair.vue` と `diff-image.ts` を写した。
 *
 * バイナリの画像もSVGも同じ形で並べる。中身はSwiftのスキームのハンドラーが
 * 今の文書の番号と画像の世代のURL(`tsuzura-git-image:`)で渡す。
 * 在るか・大きさ・読まずに分かる断りの理由はSwiftが一緒に渡し、寸法は `<img>` が読み込んでから聞く。
 *
 * 左右のフェイスは同じ大きさの箱で、画像は `object-fit: contain` でその中に収める。
 * 透過は市松で読ませる。単色の背景では、ライトで白い服が、ダークで黒い線画が背景に溶ける。
 */
import { computed, ref, watch, watchEffect } from "vue";
import { changedRatio, diffPixels, MAX_DIFF_PIXELS } from "./image-diff";

type Face =
  | { state: "absent" }
  | { state: "error"; message: string }
  | { state: "ready"; bytes: number };
type Side = "old" | "new";

const props = defineProps<{
  old: Face;
  new: Face;
  /** その版の画像のURL。画像の世代が進むと替わる */
  oldSrc: string | null;
  newSrc: string | null;
  /** split なら横に並べ、unified なら縦に積む(ソース差分・描画差分と共通の1つ) */
  layout: "split" | "unified";
  /**
   * TSUZURAで足した見せ方。pair は並べる、highlight は差分の強調、flip は同じ位置で新旧を切り替える。
   * 新旧が両方とも読める画像のときだけ highlight・flip を受け、それ以外は並べる(呼ぶ側が決める)
   */
  mode?: "pair" | "highlight" | "flip";
  /** flip で変更前を見せているか。既定は変更後 */
  flipped?: boolean;
  /**
   * 動く画像になりうるか(GIF)。キャンバスには既定の画像か先頭のフレームしか描けないので、差分でそのことを添える。
   * WebP・PNG・AVIFの動く画像も同じだが、まれなので拡張子だけでは言わない
   */
  animated?: boolean;
}>();
const emit = defineEmits<{ flip: [] }>();

/** 容量。1024区切りで小数第1位まで出し、`.0` は落とす。B の桁は整数のまま */
const formatBytes = (bytes: number): string => {
  if (!Number.isFinite(bytes) || bytes < 0) return "";
  if (bytes < 1024) return `${Math.trunc(bytes)} B`;
  const trim = (value: number) => (Math.round(value * 10) / 10).toFixed(1).replace(/\.0$/, "");
  const mega = bytes / (1024 * 1024);
  return mega >= 1 ? `${trim(mega)} MB` : `${trim(bytes / 1024)} KB`;
};

/** 寸法。測れなかった(0)なら出さない。幅高さの無いSVGでブラウザが答える既定の箱を寸法として出さない */
const formatSize = (width: number, height: number): string | null =>
  width > 0 && height > 0 ? `${width}×${height}` : null;

const sizes = ref<Record<Side, string | null>>({ old: null, new: null });
/**
 * 画像として描けなかった側。スキームのハンドラーは拡張子で型を名乗るので、Git LFSのポインタや
 * 壊れた画像は届いてから描けない。市松の空箱を「透明な画像」と読ませない。
 */
const broken = ref<Record<Side, boolean>>({ old: false, new: false });

const srcOf = (side: Side): string | null =>
  props[side].state === "ready" ? (side === "old" ? props.oldSrc : props.newSrc) : null;

// 忘れるのは画像が替わった側だけ。2枚は別々に届くので、両方を捨てると先に読み終えた側の寸法が戻らない。
for (const side of ["old", "new"] as const) {
  watch(() => srcOf(side), () => {
    sizes.value = { ...sizes.value, [side]: null };
    broken.value = { ...broken.value, [side]: false };
  });
}

const onLoad = (side: Side, event: Event): void => {
  const image = event.target as HTMLImageElement;
  sizes.value = { ...sizes.value, [side]: formatSize(image.naturalWidth, image.naturalHeight) };
};
const onError = (side: Side): void => {
  broken.value = { ...broken.value, [side]: true };
};

const faces = computed(() =>
  ([["old", "変更前"], ["new", "変更後"]] as const).map(([key, label]) => {
    const face = props[key];
    const src = srcOf(key);
    return {
      key, label, face, src, broken: broken.value[key],
      // 描けなかった側では容量も出さない。中身が届いたことの証にならない。
      bytes: face.state === "ready" && src && !broken.value[key] ? formatBytes(face.bytes) : null,
    };
  }));

// 交互に切り替えで見せている側。
const shown = computed(() => faces.value[props.flipped ? 0 : 1]);

/**
 * 差分の強調。新旧を読み込み、大きいほうの寸法のキャンバスへ左上でそろえて描いて画素を比べる。
 * スキームのハンドラーはCORSを許すので、crossOrigin の画像ならキャンバスが汚れず画素を読める。
 */
const canvas = ref<HTMLCanvasElement | null>(null);
const highlight = ref<{ state: "loading" } | { state: "error"; message: string }
  | { state: "ready"; changed: number; total: number; resized: boolean }>({ state: "loading" });

const loadImage = (src: string): Promise<HTMLImageElement> => new Promise((resolve, reject) => {
  const image = new Image();
  image.crossOrigin = "anonymous";
  image.decoding = "async";
  image.onload = () => resolve(image);
  image.onerror = () => reject(new Error("load"));
  image.src = src;
});

const pixelsOf = (image: HTMLImageElement, width: number, height: number): ImageData => {
  const scratch = document.createElement("canvas");
  scratch.width = width;
  scratch.height = height;
  const context = scratch.getContext("2d", { willReadFrequently: true })!;
  context.drawImage(image, 0, 0);
  return context.getImageData(0, 0, width, height);
};

// 計算は表示する文書ごとに1回。途中で画像や見せ方が替わったら、古い結果を描かない。
let computation = 0;
watchEffect(() => {
  const run = ++computation;
  const oldSrc = srcOf("old");
  const newSrc = srcOf("new");
  const target = canvas.value;
  if (props.mode !== "highlight" || !oldSrc || !newSrc || !target) return;
  highlight.value = { state: "loading" };
  void Promise.all([loadImage(oldSrc), loadImage(newSrc)]).then(([before, after]) => {
    if (run !== computation) return;
    const width = Math.max(before.naturalWidth, after.naturalWidth);
    const height = Math.max(before.naturalHeight, after.naturalHeight);
    if (width <= 0 || height <= 0) {
      highlight.value = { state: "error", message: "寸法の分からない画像は比べられません" };
      return;
    }
    if (width * height > MAX_DIFF_PIXELS) {
      highlight.value = { state: "error", message: "画素が多すぎるため差分を計算しません" };
      return;
    }
    const a = pixelsOf(before, width, height);
    const b = pixelsOf(after, width, height);
    target.width = width;
    target.height = height;
    // 出力は変更後の配列へ上書きする。上限の画像で配列をもう1枚持たない。
    const changed = diffPixels(a, b, b);
    target.getContext("2d")!.putImageData(b, 0, 0);
    const resized = before.naturalWidth !== after.naturalWidth || before.naturalHeight !== after.naturalHeight;
    highlight.value = { state: "ready", changed, total: width * height, resized };
  }).catch(() => {
    if (run === computation) highlight.value = { state: "error", message: "差分を計算できませんでした" };
  });
});

const highlightMeta = computed(() => {
  const value = highlight.value;
  if (value.state !== "ready") return null;
  if (value.changed === 0) return "画素の違いはありません";
  return `変わった画素 ${value.changed.toLocaleString()}(${changedRatio(value.changed, value.total)})`;
});
</script>

<template>
  <!-- 差分の強調。変わった画素を赤で塗った1枚 -->
  <div v-if="mode === 'highlight'" class="pair single">
    <figure class="face" data-side="highlight">
      <figcaption class="label">差分</figcaption>
      <div class="stage">
        <p v-if="highlight.state === 'error'" class="note alert">{{ highlight.message }}</p>
        <canvas v-show="highlight.state === 'ready'" ref="canvas" role="img" aria-label="変わった画素を赤で塗った画像"></canvas>
      </div>
      <figcaption class="meta">
        <span v-if="highlightMeta">{{ highlightMeta }}</span>
        <template v-if="highlight.state === 'ready' && highlight.resized">
          <span class="sep">·</span><span>大きさが違うため左上をそろえて比べています</span>
        </template>
        <template v-if="highlight.state === 'ready' && animated">
          <span class="sep">·</span><span>先頭のフレームだけを比べています</span>
        </template>
      </figcaption>
    </figure>
  </div>
  <!-- 交互に切り替え。同じ位置に新旧のどちらかを出し、クリックか Space で入れ替える -->
  <div v-else-if="mode === 'flip'" class="pair single">
    <figure class="face" :data-side="shown.key">
      <figcaption class="label">{{ shown.label }}</figcaption>
      <!-- 新旧の両方を重ねて読み込んでおき、見せる側だけを出す。ラベルと画像を同じ瞬間に入れ替える -->
      <div class="stage flip" title="クリックか Space で変更前と変更後を切り替えます" @click="emit('flip')">
        <p v-if="shown.broken" class="note alert">画像として読めませんでした</p>
        <!-- URLが替わった側の <img> は作り直す。読み込みの間に前の画像を残さない -->
        <template v-for="entry in faces" :key="`${entry.key}:${entry.src}`">
          <img v-if="entry.src && !entry.broken" :src="entry.src" :alt="`${entry.label}の画像`" decoding="async"
            :class="{ hidden: entry.key !== shown.key }" :aria-hidden="entry.key !== shown.key"
            @load="onLoad(entry.key, $event)" @error="onError(entry.key)" />
        </template>
      </div>
      <figcaption class="meta">
        <span v-if="sizes[shown.key] && !shown.broken">{{ sizes[shown.key] }}</span>
        <span v-if="sizes[shown.key] && !shown.broken && shown.bytes" class="sep">·</span>
        <span v-if="shown.bytes">{{ shown.bytes }}</span>
      </figcaption>
    </figure>
  </div>
  <div v-else class="pair" :class="layout">
    <figure v-for="entry in faces" :key="entry.key" class="face" :data-side="entry.key">
      <figcaption class="label">{{ entry.label }}</figcaption>
      <!-- 空の側も同じ大きさで置く。片側だけ縮むと「同じ条件で見比べる」にならない -->
      <div class="stage" :class="{ absent: !entry.src || entry.broken }">
        <p v-if="entry.broken" class="note alert">画像として読めませんでした</p>
        <img v-else-if="entry.src" :src="entry.src" :alt="`${entry.label}の画像`" decoding="async"
          @load="onLoad(entry.key, $event)" @error="onError(entry.key)" />
        <p v-else-if="entry.face.state === 'error'" class="note alert">{{ entry.face.message }}</p>
        <p v-else class="note">この版にはありません</p>
      </div>
      <!-- 寸法と容量。分かったものだけ出す -->
      <figcaption class="meta">
        <span v-if="sizes[entry.key] && !entry.broken">{{ sizes[entry.key] }}</span>
        <span v-if="sizes[entry.key] && !entry.broken && entry.bytes" class="sep">·</span>
        <span v-if="entry.bytes">{{ entry.bytes }}</span>
      </figcaption>
    </figure>
  </div>
</template>

<style scoped>
.pair {
  display: grid;
  gap: 14px;
  padding: 14px 16px 20px;
}

/* 左右は同じ幅の2列。画像の大小を箱ではなく画像で語らせる */
.pair.split {
  grid-template-columns: 1fr 1fr;
}

.face {
  display: flex;
  flex-direction: column;
  gap: 5px;
  margin: 0;
  min-width: 0;
}

.label {
  color: var(--fg-dim);
  font-size: 11px;
  letter-spacing: 0.04em;
}

/* 透過を読ませる市松。無彩色の薄い格子にし、ライトでもダークでも背景として沈める */
.stage {
  display: flex;
  /* 相手と同じ高さまで伸ばす */
  flex: 1;
  align-items: center;
  justify-content: center;
  min-height: 120px;
  padding: 10px;
  border: 1px solid var(--line-soft);
  border-radius: 8px;
  background-color: var(--card-2);
  background-image:
    linear-gradient(45deg, color-mix(in srgb, var(--fg-dim) 6%, transparent) 25%, transparent 25%),
    linear-gradient(-45deg, color-mix(in srgb, var(--fg-dim) 6%, transparent) 25%, transparent 25%),
    linear-gradient(45deg, transparent 75%, color-mix(in srgb, var(--fg-dim) 6%, transparent) 75%),
    linear-gradient(-45deg, transparent 75%, color-mix(in srgb, var(--fg-dim) 6%, transparent) 75%);
  background-position: 0 0, 0 8px, 8px -8px, -8px 0;
  background-size: 16px 16px;
}

/* 画像の無い側は状態の色を持たない。何が起きたかは反対側の画像が語る */
.stage.absent {
  border-style: dashed;
  background-color: color-mix(in srgb, var(--fg-dim) 8%, transparent);
  background-image: none;
}

/* 新旧を同じ升に重ねる。隠した側も読み込みと寸法は保ち、大きいほうの丈で升を保つ */
.stage.flip {
  display: grid;
  place-items: center;
  cursor: pointer;
}

.stage.flip > * {
  grid-area: 1 / 1;
}

.stage.flip img.hidden {
  visibility: hidden;
}

.stage img,
.stage canvas {
  display: block;
  max-width: 100%;
  /* 1枚がウィンドウの丈を越えない */
  max-height: min(62vh, 620px);
  object-fit: contain;
}

/* 1枚で見せるときは並べるときと同じ丈まで使う */
.stage canvas {
  max-height: min(62vh, 620px);
}

/* 1列は丈を詰め、次の側の頭が見えるところまで近づける */
.pair.unified .stage img {
  max-height: min(42vh, 420px);
}

.note {
  margin: 0;
  color: var(--fg-dim);
  font-size: 12px;
}

.note.alert {
  color: var(--diff-del);
}

.meta {
  display: flex;
  gap: 5px;
  min-height: 1.4em;
  color: var(--fg-dim);
  font-size: 11px;
  font-variant-numeric: tabular-nums;
}

.sep {
  opacity: 0.6;
}
</style>
