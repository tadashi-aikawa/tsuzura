<script setup lang="ts">
/**
 * ソース差分。`@git-diff-view/vue` に描かせる。parliamentの `DiffSourceView.vue` を写した。
 * 並べ方(1列・左右)は描画差分と共通の1つで、Swiftが持つ。
 * 変更のかたまりは描かれた行から数え、移動と栞の現在地は親(`diff.js`)が持つ。
 */
import { DiffFile, DiffModeEnum, DiffView, getLang, highlighter } from "@git-diff-view/vue";
import { createTwoFilesPatch } from "diff";
import { computed, ref, useTemplateRef, watchPostEffect } from "vue";
import { sourceRowElement } from "./diff-scroll";
import { consecutiveRuns, type DiffLayout, type SourceHunk } from "./markdown/diff-view";

const props = defineProps<{
  oldPath: string;
  newPath: string;
  oldText: string;
  newText: string;
  theme: "light" | "dark";
  fontSize: number;
  layout: DiffLayout;
  /** いま居るかたまり(`hunks` の添字)。範囲の外(-1・件数)は現在地なしで、栞を出さない */
  current: number;
  /** 栞のバッジに書く字(`2/3`)。親が数えた1つ */
  hunkLabel?: string;
}>();

/** 描かれているかたまりの並び。数えるのはここ、動かすのは親 */
const emit = defineEmits<{ hunks: [SourceHunk[]] }>();

// パッチの見出しは固定する。改行を含むパスが本文やハンクの区切りにならないようにする。
const diffFile = computed(() => {
  const detected = getLang(props.newPath);
  const lang = highlighter.hasRegisteredCurrentLang(detected) ? detected : "plaintext";
  const patch = createTwoFilesPatch("old", "new", props.oldText, props.newText, "", "");
  const file = new DiffFile(props.oldPath, props.oldText, props.newPath, props.newText, [patch], lang, lang);
  // DiffView は計算結果だけを複製する。テーマを含め、渡す前に組み立てる。
  file.initTheme(props.theme);
  file.initRaw();
  file.initSyntax({});
  file.buildSplitDiffLines();
  file.buildUnifiedDiffLines();
  return file;
});

const mode = computed(() => (props.layout === "unified" ? DiffModeEnum.Unified : DiffModeEnum.Split));

const rootEl = useTemplateRef<HTMLElement>("rootEl");
const hunks = ref<SourceHunk[]>([]);

/**
 * かたまりを描かれた行から数える。`DiffView` は渡した `DiffFile` の複製を描き、`@@` の展開は
 * 複製の側で起こるので、こちらの `DiffFile` を読むと画面と食い違う瞬間がある。
 * `@@` の見出し行は `data-state` で外し、番号が連続している範囲を1つのかたまりにする(`consecutiveRuns`)
 */
const measure = (): void => {
  const root = rootEl.value;
  if (!root) return;
  const lines = [...root.querySelectorAll<HTMLElement>("tr.diff-line[data-line]")]
    .filter((row) => row.dataset.state !== "hunk")
    .map((row) => Number(row.dataset.line))
    .filter((line) => Number.isInteger(line));
  hunks.value = consecutiveRuns(lines);
  emit("hunks", hunks.value);
};

/**
 * 栞。行を描いているのは `@git-diff-view` なので、クラスを手で付け外しする。
 * 向こうが描き直すと印は消えるので、数え直しと同じ流れで塗り直す。
 * バッジの字は先頭の行の1つ目のセルに置く(`attr()` はその擬似要素を持つ要素からしか読めない)
 */
let marked: HTMLElement[] = [];
const LABEL_ATTR = "data-bm-label";

const paint = (): void => {
  for (const row of marked) {
    row.classList.remove("is-current-hunk", "is-hunk-start", "is-hunk-end");
    row.firstElementChild?.removeAttribute(LABEL_ATTR);
  }
  marked = [];
  const hunk = hunks.value[props.current];
  if (!hunk) return;
  for (let line = hunk.at; line <= hunk.endAt; line++) {
    const row = sourceRowElement(rootEl.value, line);
    if (!row) continue;
    row.classList.add("is-current-hunk");
    if (line === hunk.at) {
      row.classList.add("is-hunk-start");
      if (props.hunkLabel) row.firstElementChild?.setAttribute(LABEL_ATTR, props.hunkLabel);
    }
    if (line === hunk.endAt) row.classList.add("is-hunk-end");
    marked.push(row);
  }
};

/* 描き直されたら数え直す(ファイル・並べ方・テーマが変わると `key` ごと作り替わる) */
watchPostEffect(() => {
  void diffFile.value;
  void mode.value;
  measure();
});

/* 栞は現在地とかたまりの並びのどちらが動いても塗り直す(バッジの字も) */
watchPostEffect(() => {
  void props.current;
  void props.hunkLabel;
  void hunks.value;
  paint();
});

/** `@@` の見出しの展開をクリックすると、かたまりが繋がる。複製の側の変化は通知されないので、クリックを契機に数え直す */
const onClick = (event: MouseEvent): void => {
  if (!(event.target instanceof Element) || !event.target.closest(".diff-line-hunk")) return;
  requestAnimationFrame(() => {
    measure();
    paint();
  });
};
</script>

<template>
  <div ref="rootEl" class="src" @click="onClick">
    <DiffView
      :key="`${newPath}:${layout}:${theme}`"
      :diff-file="diffFile"
      :diff-view-mode="mode"
      :diff-view-theme="theme"
      :diff-view-wrap="true"
      :diff-view-highlight="true"
      :diff-view-font-size="fontSize"
      :diff-view-add-widget="false"
    />
  </div>
</template>

<style scoped>
.src {
  min-width: 0;
}

.src :deep(.diff-tailwindcss-wrapper[data-theme] .diff-style-root) {
  --diff-border--: var(--line);
  --diff-plain-content--: var(--card);
  --diff-empty-content--: var(--card-2);
  --diff-expand-content--: var(--card-2);
  --diff-hunk-content--: var(--card-2);
  --diff-hunk-content-color--: var(--fg-dim);
  --diff-add-content--: var(--diff-add-soft);
  --diff-del-content--: var(--diff-del-soft);

  --diff-add-content-highlight--: var(--diff-add-strong);
  --diff-del-content-highlight--: var(--diff-del-strong);
}

/*
 * 栞。描画差分と同じ姿(藍の破線の囲いと左上のバッジ)を、表の行で描く。
 * セルは不透明な背景を持つので、`tr` ではなくセルの `background-image` に重ねる。
 * 辺は4方向の層をCSS変数で持ち、`background-image` の宣言は1つに保つ(組み合わせごとに書くと前の層を捨てる)。
 * 番号の列には何も引かない
 */
.src {
  --bm-dash-v: repeating-linear-gradient(to bottom, var(--diff-bookmark) 0 4px, transparent 4px 8px);
  --bm-dash-h: repeating-linear-gradient(to right, var(--diff-bookmark) 0 4px, transparent 4px 8px);
}

.src :deep(tr.diff-line.is-current-hunk) > td {
  --bm-edge: 2px;
  --bm-left: none;
  --bm-right: none;
  --bm-top: none;
  --bm-bottom: none;
  background-image: var(--bm-left), var(--bm-right), var(--bm-top), var(--bm-bottom);
  background-size: var(--bm-edge) 100%, var(--bm-edge) 100%, 100% var(--bm-edge),
    100% var(--bm-edge);
  background-position: left top, right top, left top, left bottom;
  background-repeat: no-repeat;
}

.src :deep(tr.diff-line.is-current-hunk) > td:first-child {
  --bm-left: var(--bm-dash-v);
}

.src :deep(tr.diff-line.is-current-hunk) > td:last-child {
  --bm-right: var(--bm-dash-v);
}

.src :deep(tr.diff-line.is-current-hunk.is-hunk-start) > td {
  --bm-top: var(--bm-dash-h);
}

.src :deep(tr.diff-line.is-current-hunk.is-hunk-end) > td {
  --bm-bottom: var(--bm-dash-h);
}

/* バッジ。行の外(上)へ出し、囲いの上辺に重ねない。番号セルが狭くても折り返さない */
.src :deep(tr.diff-line.is-current-hunk.is-hunk-start) > td[data-bm-label] {
  position: relative;
}

.src :deep(tr.diff-line.is-current-hunk.is-hunk-start) > td[data-bm-label]::after {
  content: attr(data-bm-label);
  position: absolute;
  bottom: 100%;
  left: 0;
  z-index: 2;
  padding: 0 5px;
  border: 1px solid var(--diff-bookmark);
  border-bottom: 0;
  border-radius: 4px 4px 0 0;
  background: var(--card);
  color: var(--diff-bookmark-ink);
  font-size: 11px;
  font-variant-numeric: tabular-nums;
  font-weight: 600;
  line-height: 16px;
  white-space: nowrap;
  pointer-events: none;
}

/*
 * 1列の表はライブラリの箱(`.unified-diff-table-wrapper`)が `overflow-y: hidden` で包むので、
 * 先頭の行のかたまりでは行の上へ出したバッジが切れる。箱の上に同じ高さの余白を足して引き上げ、
 * 表の位置を変えずにバッジの居場所を箱の内側に作る(左右の表は箱が切らないので要らない)
 */
.src :deep(.unified-diff-table-wrapper) {
  margin-top: -18px;
  padding-top: 18px;
}

.src :deep(.diff-tailwindcss-wrapper) {
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
}
</style>
