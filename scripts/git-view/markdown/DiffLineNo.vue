<script setup lang="ts">
/**
 * 描画差分の**行番号**。常に薄く出す。
 * ガター(`+ − ~`)の**さらに外**に立つ、24pxの細い列。
 *
 * 使う側は3通り ── 行(`MarkdownDiffBody`)・畳んだ削除の行・テーブルとコードブロック
 * (`MarkdownDiffTable` / `MarkdownDiffCode`)。**同じ目盛りを3通りに書かない**ために1本へ出してある
 * (`DiffGutter` と同じ判断。それぞれの scoped CSS に書き写すと、薄さや桁揃えの判断が
 * コンテナごとに食い違う)。
 *
 * 出す数は**ファイルの行番号**(frontmatterの丈を足したあとの数)。ソースタブ・
 * エディタ・`nvim +N` と同じ数を指すので、突き合わせた人が別の行を探すことにならない。
 */
defineProps<{
  /** 番号の字。**その側に無い行は空文字**(0行目を作らない) */
  text: string;
}>();
</script>

<template>
  <!--
    読み上げからは外す。番号が要る場面は**ソースと突き合わせる目の走査**そのもので、
    行ごとに数字が挟まると読み上げでは本文が追えなくなる ── 行の状態は
    ガターと `ins` / `del` が既に語っている。
  -->
  <span class="mdd-num" aria-hidden="true">{{ text }}</span>
</template>

<style scoped>
/*
 * **薄く・小さく・等幅**。10px・`--fg-dim` の55%で、本文より確実に後ろへ沈む
 * ── 濃い列が増えると差分が見にくくなる。
 * 番号は本文でも差分の印でもなく、**文書の外側にある目盛り**なので、
 * 濃さで本文と競ってはいけない。
 *
 * TSUZURA: 色は `--fg-mid`(macOSの secondaryLabelColor)にした。TSUZURAの `--fg-dim` は一覧のGitの
 * 薄い印の色で、その55%では白地で約1.6:1、ダークで約1.9:1しかなく読めない。`--fg-mid` は白地で約4:1、
 * ダークで約6:1。本文より小さい10pxの等幅なので、この濃さでも本文の後ろへ沈む。
 *
 * 等幅と `tabular-nums`・右寄せは**桁を縦に揃える**ため。揃っていない数の列は
 * 読むたびに目が頭を拾い直す。
 *
 * 丈は本文の1行目に合わせる(`padding-top`・`line-height`)。複数行のブロック
 * (引用・コード塊・テーブル)では**先頭の行の横**に1つだけ出る ── 中の行ごとの
 * 番号は出さない(そこまで出すと、細い列が本文と同じ密度の読み物になる)。
 */
.mdd-num {
  padding-top: 0.1em;
  padding-right: 4px;
  color: var(--fg-mid);
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
  font-size: 10px;
  font-variant-numeric: tabular-nums;
  line-height: 1.75;
  text-align: right;
  user-select: none;
}
</style>
