<script setup lang="ts">
/**
 * TSUZURA: 行内の画像1つ。写した元には無い。
 *
 * その版の画像をSwiftのスキームのハンドラーから読む(`image-source.ts`)。リモートの画像、
 * 文書で読む数を超えた画像(`imagePlan`)、読めなかった画像は、代替テキスト(無ければパス)を
 * 画像の印と一緒に字で出す。
 *
 * 読めなかったことは**この画像だけが持つ**。行のトークン列(`MessageTokens`)に持たせると、
 * 1枚失敗するたびに行の全部の画像を描き直し、失敗が重なると画像の数の二乗になる。
 */
import { computed, inject, ref, watch } from "vue";
import { imageContextKey } from "./image-source";
import type { DiffSide } from "./markdown-diff";
import type { InlineToken } from "./message-tokens";

const props = defineProps<{
  token: Extract<InlineToken, { kind: "imageEmbed" | "imageLink" }>;
  side: DiffSide;
}>();

/* 画像を読む文脈。無ければ(テストや単独の描画)画像を字で出す */
const context = inject(imageContextKey, computed(() => null));

const label = computed(() =>
  props.token.text || (props.token.source === "path" ? props.token.path : props.token.href),
);

/** 埋め込みの画像を読むURL。リンクの画像(`[![…](…)](…)` の外側など)と、読む数を超えた画像は読まない */
const url = computed(() => {
  const value = context.value;
  if (!value || props.token.kind !== "imageEmbed") return null;
  const href = value.resolve(props.token, props.side);
  return href && value.allowed.has(href) ? href : null;
});

const failed = ref(false);
/* 別のURLになったら読み直す(行や世代が替わった) */
watch(url, () => {
  failed.value = false;
});
</script>

<template>
  <img
    v-if="url && !failed"
    class="tok-img"
    :src="url"
    :alt="token.kind === 'imageEmbed' ? label : ''"
    :width="token.kind === 'imageEmbed' ? token.width : undefined"
    :height="token.kind === 'imageEmbed' ? token.height : undefined"
    @error="failed = true"
  />
  <span v-else class="tok-image"><span class="tok-image-mark" aria-hidden="true">画像</span>{{ label }}</span>
</template>

<style scoped>
/* TSUZURA: 画像の大きさの扱いはMarkdownプレビューの `img` と同じ */
.tok-img {
  max-width: 100%;
  -webkit-user-drag: none;
}

.tok-img:not([height]) {
  height: auto;
}

/* 画像の代わりの字。画像を読まないことを、字の前の印で言う */
.tok-image {
  color: var(--fg-dim);
}

.tok-image-mark {
  margin-right: 0.3em;
  padding: 0 4px;
  border: 1px solid var(--line-soft);
  border-radius: 4px;
  font-size: 0.8em;
}
</style>
