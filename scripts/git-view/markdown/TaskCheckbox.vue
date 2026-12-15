<script setup lang="ts">
/**
 * Markdownタスクリストの読み取り専用チェック状態。
 *
 * native checkboxは見た目だけに使い、読み上げは隣の不可視テキストへ一本化する。
 * checkbox自身にも状態語のaria-labelを付けると、ブラウザが読むchecked状態と二重になるため。
 */
defineProps<{ checked: boolean }>();
</script>

<template>
  <span class="task-check">
    <input
      class="task-checkbox"
      type="checkbox"
      :checked="checked"
      disabled
      aria-hidden="true"
      tabindex="-1"
    />
    <span class="sr-only">{{ checked ? "チェック済み" : "未チェック" }}</span>
  </span>
</template>

<style scoped>
.task-check {
  position: relative;
  display: inline-flex;
  flex: none;
}

/*
 * **丸い輪郭 + 済みは塗って白い鉤**。
 * nativeの角ばった箱をやめ、`appearance: none` で自前の図形にする ──
 * OS既定の箱は本文の書体・線幅と無関係に描かれるので、字の並びの中で
 * そこだけ「フォームの部品」に見える。丸は字の流れに馴染む。
 *
 * **寸法はすべて em**。本文のフォントサイズは置かれる場所で変わるので、
 * px固定にすると字と印の大きさの比が場所ごとにずれる。
 *
 * **`font-size: inherit` が em の前提**。`input` はフォントを継承しない要素で、
 * 指定しないと em の基準がブラウザ既定(13.33px)に据え置かれ、
 * 18pxの本文でも12pxの本文でも同じ大きさの丸が出る。
 *
 * disabledの既定opacityでは輪郭が背景へ溶けるため濃度だけ戻す。
 */
.task-checkbox {
  appearance: none;
  position: relative;
  width: 0.95em;
  height: 0.95em;
  margin: 0.28em 0 0;
  border: 0.12em solid var(--fg-dim);
  border-radius: 50%;
  background: var(--card);
  font-size: inherit;
  opacity: 1;
}

.task-checkbox:checked {
  border-color: var(--task-check);
  background: var(--task-check);
}

/*
 * 鉤は擬似要素の2辺を回して描く。**寸法の比**は内寸に対して 幅0.57 / 高さ0.29 / 線0.14
 * ── 小さい印は鉤の太さと丸の内寸の比で見え方が決まる。
 */
.task-checkbox:checked::after {
  content: "";
  position: absolute;
  top: 0.2em;
  left: 0.15em;
  width: 0.39em;
  height: 0.2em;
  border-bottom: 0.1em solid #fff;
  border-left: 0.1em solid #fff;
  transform: rotate(-45deg);
}

/* 見た目は増やさず、スクリーンリーダーへ状態を1度だけ伝える */
.sr-only {
  position: absolute;
  width: 1px;
  height: 1px;
  padding: 0;
  margin: -1px;
  overflow: hidden;
  clip-path: inset(50%);
  white-space: nowrap;
  border: 0;
  user-select: none;
}
</style>
