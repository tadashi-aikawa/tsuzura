<script setup lang="ts">
/**
 * 描画差分の**ガター**。本文の外に立つ22pxの列で、
 * 記号(`+ − ~`)と3pxの色バーを持つ。
 *
 * **記号とバーは2つで1つの印**。記号だけだと小さすぎて流し読みで拾えず、
 * バーだけだと色を落としたときに何も残らない。
 *
 * 使う側は3通り ── フェイス(`MarkdownDiffFace`)・畳んだ削除の行(`MarkdownDiffBody`)・
 * 中の行ごとに印を持つテーブルとコードブロック(`MarkdownDiffTable` / `MarkdownDiffCode`)。**同じ印を3通りに書かない**ために
 * 1本へ出してある(それぞれの scoped CSS に書き写すと、バーの太さや色の判断が
 * コンテナごとに食い違う)。
 */
import type { BlockStatus } from "./markdown-diff";

/** 記号。**色を消しても読める**ことがこの1文字の役目(色だけに意味を載せない) */
const GUTTER: Record<BlockStatus | "absent", string> = {
  equal: "",
  added: "+",
  removed: "−",
  modified: "~",
  absent: "",
};

defineProps<{
  /**
   * `absent` = **並べる相手が居ない側**(左右のときだけ起こる)。
   * 記号も色バーも出さず、幅だけ残す ── 何が起きたかは反対側の緑 / 赤が既に語っている。
   */
  status: BlockStatus | "absent";
}>();
</script>

<template>
  <!-- 記号は読み上げに要らない(状態は `ins` / `del` と背景が語る) -->
  <span class="mdd-gutter" :class="`is-${status}`" aria-hidden="true">{{ GUTTER[status] }}</span>
</template>

<style scoped>
/*
 * バーは右端の border。**`equal` でも幅を持つ**(透明)── 持たせないと、
 * 変わった行だけ本文が3px右へずれる。
 *
 * 太さは変数(`--mdd-band`)で**常に同じ**。同じ太さを `padding-left` にも置くのは、
 * 記号を**22pxの列の真ん中**に固定するため ── バーだけを太くすると内側の箱が右から削れて、
 * 太くなった瞬間に記号が1px左へ動く(栞で太さを変えていた頃に踏んだ)。
 */
.mdd-gutter {
  --mdd-band: 3px;
  padding-top: 0.1em;
  padding-left: var(--mdd-band);
  border-right: var(--mdd-band) solid transparent;
  color: var(--fg-dim);
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
  font-size: 11px;
  line-height: 1.55;
  text-align: center;
  user-select: none;
}

.mdd-gutter.is-added {
  border-right-color: var(--diff-add);
  color: var(--diff-add);
}

.mdd-gutter.is-removed {
  border-right-color: var(--diff-del);
  color: var(--diff-del);
}

/*
 * 書き換えは**無彩色**。1つのブロックの中に足したものと消したものが同居するので、
 * バーを緑か赤のどちらかに寄せると、その行の中身より先に片側の印象が来る。
 */
.mdd-gutter.is-modified {
  border-right-color: var(--fg-dim);
}

/*
 * **この列は栞に関与しない**。いま居るかたまりでもバーの色は変わらない。
 *
 * ガターの外側にもう1本の線を立てると列が増えて差分が見にくくなる。
 * **この列が言うのは「何が変わったか」だけ**(緑=足した /
 * 赤=消した / 無彩色=書き換えた)で、「いまどこに居るか」は本文の上の印(`MarkdownDiffBody`)
 * が1つで言う。
 *
 * 役を位置で分けたので、**現在地のかたまりでも状態の色が1pxも欠けない**。
 * 22pxの細い列に2つ目の意味を入れると、列そのものが読み物になる。
 */
</style>
