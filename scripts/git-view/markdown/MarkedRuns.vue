<script setup lang="ts">
/**
 * 行内の差分(`MarkedRun[]`)を積む。**`ins` / `del` で包んで `MessageTokens` へ渡すだけ**。
 * parliamentの `MarkedRuns.vue` から写し、開く操作と画像の版の受け渡しを外した。
 *
 * `runs[].tokens` は素の `InlineToken[]` なので(`markdown-diff.ts` の契約)、
 * 差分用のレンダラーをもう1本書かない。
 *
 * 印は `<ins>` / `<del>` の実要素で出す。読み上げにも「挿入」「削除」として届くので、
 * 色を落としても意味が残る。
 */
import { computed, inject } from "vue";
import { footnoteSideKey } from "./footnote-side";
import { listLayout, segmentRuns } from "./html-list";
import { displayMark, type MarkedRun } from "./markdown-diff";
import HtmlListItem from "./HtmlListItem.vue";
import MessageTokens from "./MessageTokens.vue";

const props = defineProps<{
  runs: MarkedRun[];
  footnoteSide?: "old" | "new";
}>();

/**
 * HTMLのリストを含むときだけ、地の文と項目の区間へ割る(`html-list.ts`)。
 * 項目は印をまたいで1つのコンテナに入れる ── 印ごとに `ins` / `del` で包んでから
 * 項目を組むと、1つの項目が印の数だけ割れる。
 */
const inheritedSide = inject(footnoteSideKey, computed(() => "new" as const));
const layout = computed(() => {
  const entries = props.runs.flatMap((run) =>
    // TSUZURA: HTMLリストの区間へ分け直す前に、装飾の変更も表示用の印へ変える。
    run.tokens.map((token) => ({ token, mark: displayMark(run) })),
  );
  /* 番号は**このペインの版**で数える(左のペインの `equal` の項目は旧の番号) */
  return listLayout(entries, props.footnoteSide ?? inheritedSide.value)?.map((segment) => ({
    segment,
    runs: segmentRuns(entries.slice(segment.start, segment.end)),
  }));
});
</script>

<template>
  <template v-if="layout">
    <template v-for="({ segment, runs: inner }, index) in layout" :key="index">
      <HtmlListItem
        v-if="segment.kind === 'item'"
        :depth="segment.depth"
        :marker="segment.marker"
        :ordered="segment.ordered"
        :mark="segment.mark"
      ><MarkedRuns :runs="inner" :footnote-side="footnoteSide" /></HtmlListItem>
      <MarkedRuns v-else :runs="inner" :footnote-side="footnoteSide" />
    </template>
  </template>
  <template v-else><template v-for="(run, at) in runs" :key="at">
    <ins v-if="displayMark(run) === 'ins'" class="mark-ins"><MessageTokens footnote-side="new" :tokens="run.tokens" /></ins>
    <del v-else-if="run.mark === 'del'" class="mark-del"><MessageTokens footnote-side="old" :tokens="run.tokens" /></del>
    <MessageTokens v-else :footnote-side="footnoteSide" :tokens="run.tokens" />
  </template></template>
</template>

<style scoped>
/*
 * 行内の印。**背景は `--diff-*-strong`、文字は `--fg`**。
 * 背景の上へ `--diff-add` / `--diff-del` を乗せると、いちばん読ませたい箇所が読みにくくなる。
 *
 * **下線も取り消し線も引かない**。`<ins>` の既定の下線はリンクと、`<del>` の取り消し線は
 * 原文に書かれた `~~取り消し~~` と同じ形になるので、差分の印は背景だけで語る。
 */
.mark-ins,
.mark-del {
  border-radius: 2px;
  color: var(--fg);
  text-decoration: none;
}

.mark-ins {
  background: var(--diff-add-strong);
}

.mark-del {
  background: var(--diff-del-strong);
}

/* インラインコードは差分色を主にしてコードの背景を少し混ぜ、コードの箱と差分種別を同時に語る */
.mark-ins :deep(.tok-code) {
  border-color: color-mix(in srgb, var(--diff-add) 58%, var(--diff-add-strong));
  background: color-mix(in srgb, var(--diff-add-strong) 65%, var(--card));
}

.mark-del :deep(.tok-code) {
  border-color: color-mix(in srgb, var(--diff-del) 58%, var(--diff-del-strong));
  background: color-mix(in srgb, var(--diff-del-strong) 65%, var(--card));
}
</style>
