<script setup lang="ts">
/**
 * 行の中に書かれたHTMLのリスト(`<ul><li>…</li></ul>`)の1項目。
 *
 * 見た目は**Markdownの箇条書き(`MarkdownBody` の `.msg-bullet`)にそろえる**。記号は行の頭のインラインに置き、
 * 同じ幅の左の余白と負のマージンでぶら下げる(`bullet-hang.ts`)── 折り返しが記号の下へ回り込まず、
 * 選んでコピーしても `• 本文` が1行で写る。字下げは1段1.15em(`.msg-block` の `margin-inline-start` と同じ)。
 *
 * 中身はスロットで受ける。積むのは呼び出し側(`MessageTokens` / `MarkedRuns`)で、
 * ここはコンテナと記号だけを持つ。`mark` は記号が乗っていた差分の印で、足した・消した項目の記号も
 * 中身と同じ色の背景で塗る。
 */
import { computed } from "vue";
import { bulletHang } from "./bullet-hang";
import type { ListMark } from "./html-list";

const props = defineProps<{ depth: number; marker: string; ordered: boolean; mark: ListMark }>();

const style = computed(() => ({
  "--bullet-hang": bulletHang({
    marker: props.marker,
    ...(props.ordered ? { ordered: true as const } : {}),
  }).width,
  marginInlineStart: props.depth > 0 ? `${props.depth * 1.15}em` : undefined,
}));
</script>

<!-- タグの間に空白を入れない。記号と本文の間の空白は記号の側が1つだけ持つ -->
<template>
  <span class="html-li" :style="style"><span
    class="html-li-mark"
    :class="{ 'is-ins': mark === 'ins', 'is-del': mark === 'del' }"
  >{{ marker }}{{ " " }}</span><slot /></span>
</template>

<style scoped>
.html-li {
  display: block;
  padding-left: var(--bullet-hang, 0);
}

/* `.bullet-mark`(`styles/markdown.css`)と同じ置き方。CSSを共有しないのは、検索のスニペットなど
   `markdown.css` を読まないコンテナにも行内のトークンは置かれるから */
.html-li-mark {
  display: inline-block;
  width: var(--bullet-hang, 0);
  margin-left: calc(-1 * var(--bullet-hang, 0));
  color: var(--fg-dim);
  white-space: pre;
}

/* 足した・消した項目の記号。行内の印(`MarkedRuns` の `.mark-ins` / `.mark-del`)と同じ背景 */
.html-li-mark.is-ins,
.html-li-mark.is-del {
  border-radius: 2px;
  color: var(--fg);
}

.html-li-mark.is-ins {
  background: var(--diff-add-strong);
}

.html-li-mark.is-del {
  background: var(--diff-del-strong);
}
</style>
