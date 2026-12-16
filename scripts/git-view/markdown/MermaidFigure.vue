<script setup lang="ts">
/**
 * ```` ```mermaid ```` フェンスを図として置くコンテナ。parliamentの `MermaidFigure.vue` から写した。
 *
 * 出すのは **`<img src="data:image/svg+xml,…">`** だけ ── 生のSVGをDOMへ差し込まない。
 *
 * 状態は3つ。**どれもコンテナの丈を持つ**ので、待ちから図へ替わっても行が飛ばない:
 *
 * - 待ち: 同じコンテナのまま「図を描画中」とだけ言う
 * - 描けた: 図
 * - 描けなかった: **コードブロック**(構文エラー・Peleが描けない図)── 黙って消さない。字で見えれば直せる
 *
 * TSUZURA: 写した元の、押して拡大するオーバーレイ(`ZoomDialog`)は写していない。
 * 配色はページのCSS変数から読み(`pagePalette`)、外観が変わったら描き直す。
 *
 * TSUZURA: 写した元は画面に近づいた図から描く(`IntersectionObserver`)。TSUZURAは図をマウントした時点で描く。
 * Peleは同梱していて描画は同期なので、描き終えるのはマウントと同じタスクの中で、待ちの丈のまま
 * レイアウトされない。遅らせると、描けた図が待ちの56pxから描いた高さへ後から伸びる。差分の本文は
 * スクロールのアンカーを切っている(`diff.css` の `.body`)ので、`G` で移った末尾や、自動更新で保った
 * スクロール位置が、伸びたぶんずれる。
 */
import { computed, onUnmounted, ref, watch } from "vue";
import { type MermaidDrawing, drawMermaid, trackDrawing } from "./mermaid";
import { pagePalette, pageScheme } from "./page-scheme";

const props = defineProps<{ text: string }>();

const drawing = ref<MermaidDrawing | null>(null);
const failed = ref(false);

onUnmounted(() => {
  generation += 1;
});

/**
 * 描き直し契機は**原文と外観の2つだけ**。
 *
 * **走っている描画の結果が後から着地しない**ように世代で弾く ── 原文が差し替わったコンテナへ
 * 前の図が着くと、書かれていない図を出すことになる。
 */
let generation = 0;

watch(
  [() => props.text, pageScheme],
  ([text]) => {
    const mine = (generation += 1);
    failed.value = false;
    trackDrawing(
      drawMermaid(text, pagePalette())
        .then((result) => {
          if (mine === generation) drawing.value = result;
        })
        .catch(() => {
          if (mine !== generation) return;
          /* 描けなかったら**図を捨てて字へ戻す**。前の図を残すと、直した後も古い図が出続ける */
          drawing.value = null;
          failed.value = true;
        }),
    );
  },
  { immediate: true },
);

/**
 * 図の縦横。**`viewBox` から読めたときだけ**渡す ── `<img>` は中のSVGに固有の寸法が
 * 無いと既定の300×150で置かれるので、比率が分かるなら属性で言っておく。
 */
const size = computed(() =>
  drawing.value && drawing.value.width > 0 && drawing.value.height > 0
    ? { width: drawing.value.width, height: drawing.value.height }
    : null,
);
</script>

<template>
  <span v-if="drawing" class="msg-mermaid">
    <img :src="drawing.url" :width="size?.width" :height="size?.height" alt="" decoding="async" />
  </span>
  <pre v-else-if="failed" class="msg-code">{{ text }}</pre>
  <span v-else class="msg-mermaid is-pending" aria-busy="true">図を描画中</span>
</template>
