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
import { computed, ref, watch } from "vue";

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
}>();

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
</script>

<template>
  <div class="pair" :class="layout">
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

.stage img {
  display: block;
  max-width: 100%;
  /* 1枚がウィンドウの丈を越えない */
  max-height: min(62vh, 620px);
  object-fit: contain;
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
