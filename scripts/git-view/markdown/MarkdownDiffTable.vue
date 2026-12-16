<script setup lang="ts">
/**
 * 描画差分の**テーブル**。左右と1列が、同じ整列行・外側のガター列を使う。
 *
 * ## なぜ `<table>` を2枚並べないのか
 *
 * 左右を別々の表として描くと、**行の高さが表ごとに決まる** ── 片側だけセルが
 * 折り返した瞬間に、それより下の行が上下にずれる。行を増減させれば、ずれは
 * その表の最後まで残る。**同じ行が真横に並ぶ**ことが左右の値打ちなので、
 * ここだけはコンテナを作り替えて、**左右の同じ整列行を1つのグリッドの同じ行トラック**に置く。
 *
 * コンテナは `[旧ガター][旧の表][境][新ガター][新の表]` の5列。列の組は行のグリッドと
 * **同じ変数**(`--mdd-split-columns`)から取るので、境の縦線は表の行でも他の行でも同じ位置に立つ。
 *
 * ## 高さを揃えているのは `subgrid`
 *
 * 左右の表は行トラックを**親から借りる**(`grid-template-rows: subgrid`)。
 * 両側が同じトラックに乗るので、高さは自ずと揃う ── 高さを測るJSは1行も書かない
 * (`MarkdownDiffBody` がフェイスの高さを揃えているのと同じ手)。
 *
 * ## 空の行
 *
 * 片側にしか無い行は、反対側に**斜線の背景**を敷く(`pairTableRows` の `null`)。
 * 記号も文字も出さない ── 「この位置で反対側に行が増減した」以上のことを言う必要がなく、
 * 何が増えたのかは真横の緑 / 赤が既に語っている。**テキストの行とまったく同じ扱い**。
 *
 * ## 差分でない本文の表とはコンテナが別
 *
 * 罫線・見出しの地・余白は `markdown.css` の変数(`--table-*`)から取って
 * `.msg-table` と揃えるが、**コンテナそのものは共有しない** ── あちらは1枚の `<table>` で、
 * ここは左右2つの表が1つのグリッドを分け合う形。**見た目が同じでも、片側が欠けたときの
 * 振る舞いが違うものは別部品**にする。
 * 1列も同じコンテナを使う。外側のガターを行トラックへ置く必要があり、
 * 表の中に印を足す別経路を作らないため。差分でない本文の表示は `<table>` のまま。
 *
 * parliamentの `MarkdownDiffTable.vue` から写し、開く操作と画像の版の受け渡しを外した。
 */
import { computed } from "vue";
import type { DiffLayout } from "./diff-view";
import { rowsNeedBlockFallback } from "./diff-view";
import type { DiffSide, DiffTableBlock, DiffTablePair, MarkedRun } from "./markdown-diff";
import { cellMark, pairTableRows, tableColumns } from "./markdown-diff";
import DiffGutter from "./DiffGutter.vue";
import DiffLineNo from "./DiffLineNo.vue";
import MarkedRuns from "./MarkedRuns.vue";

const props = defineProps<{
  block: DiffTableBlock;
  layout: DiffLayout;
  /**
   * 行番号の字(旧 / 新)。**コンテナが受け取って自分の列へ置く** ── 行のグリッドは
   * このコンテナへ1列しか渡していない(中で5列を組み直す)ので、外から番号の列だけを
   * 差し込むことができない。空文字なら何も出さない(その側に無い表)。
   */
  oldLine: string;
  newLine: string;
}>();

/** 左が変更前・右が変更後(並べる順そのもの) */
const sides = computed<readonly DiffSide[]>(() =>
  props.layout === "split" ? ["old", "new"] : ["new"],
);

/** 表の名乗り。**左右は別々の表**なので、どちらの版かを名前で言う(読み上げの手がかり) */
const SIDE_LABEL: Record<DiffSide, string> = { old: "変更前", new: "変更後" };

const pairs = computed(() => pairTableRows(props.block, props.layout === "unified"));
const blockFallback = computed(() => rowsNeedBlockFallback(props.block));
const absentSides = computed(() => ({
  old: pairs.value.every((pair) => pair.cells.old === null),
  new: pairs.value.every((pair) => pair.cells.new === null),
}));

/**
 * 空の行が抱えるセル。**反対側の中身をそのまま持つ**(見せはしない)。
 *
 * 列の幅は**その列の中身の最大**で決まるので、空の行を本当に空にすると、
 * 増減した行のぶんだけ左右で列の幅が食い違う ── 同じ表なのに罫線が真横で合わなくなる。
 * 抱えておけば、**行の増減が理由の食い違いは消える**。
 *
 * 消えないのは**書き換えの行**。あちらは左右で中身そのものが違うので、
 * 一方だけ長いセルがあれば列の幅もそのぶん違う ── そこまで揃えるには
 * 全部のセルで新旧の和集合を測ることになり、代償(DOMが倍)が釣り合わない。
 */
const shadowCells = (pair: DiffTablePair, side: DiffSide): MarkedRun[][] =>
  absentSides.value[side]
    ? []
    : pair.cells[side] ?? pair.cells[side === "old" ? "new" : "old"] ?? [];

/**
 * 行トラックを整列行の数だけ積む ── 左右の表はこのトラックを `subgrid` で借りる。
 * **0本にしない**(`repeat(0, …)` は不正で、宣言ごと無効になる)。
 */
const rowTracks = computed(() => `repeat(${Math.max(1, pairs.value.length)}, auto)`);

/**
 * 列トラック。**下限を置かない**(`minmax(0, auto)`)── 左右に分かれたぶん幅は半分で、
 * 下限を置くと長いセルを持つ表がコンテナからはみ出す。溢れる代わりに折り返させる。
 * 1列ではmin-contentを下限にし、表だけを横スクロールさせてガターを固定する。
 */
const columnTracks = computed(() => {
  const minimum = props.layout === "unified" ? "min-content" : "0";
  return `repeat(${Math.max(1, tableColumns(props.block))}, minmax(${minimum}, auto))`;
});

const cellClasses = (pair: DiffTablePair, cell: MarkedRun[], side: DiffSide): string[] => {
  if (pair.cells[side] === null) return ["is-absent"];
  const mark = cellMark(cell);
  return [
    ...(pair.head ? ["is-head"] : []),
    // 行まるごとの追加・削除は行を塗り、書き換えはセルを塗る
    ...(pair.status === "added" || pair.status === "removed" ? [`is-${pair.status}`] : []),
    ...(mark ? [`is-cell-${mark}`] : []),
  ];
};
</script>

<template>
  <div class="mdd-table" :class="`is-${layout}`" :style="{ gridTemplateRows: rowTracks }">
    <!-- 全行の状態を見る判定はcomputedで1回だけ。各行スロット内では繰り返さない。 -->
    <template v-if="!blockFallback">
      <slot
        v-for="(pair, index) in pairs"
        :key="index"
        name="row"
        :index="index"
        :status="pair.status"
      ></slot>
    </template>
    <DiffLineNo v-if="layout === 'unified'" :text="oldLine" class="is-unified-old" />
    <template v-for="(side, index) in sides" :key="side">
      <!-- 旧と新の境。**線1本だけ**(背景や色は足さない) -->
      <span v-if="index" class="mdd-divide" aria-hidden="true"></span>
      <DiffLineNo :text="side === 'old' ? oldLine : newLine" :class="`is-side-${side}`" />
      <DiffGutter
        v-if="blockFallback"
        :status="layout === 'split' && ((side === 'old' && block.status === 'added') ||
          (side === 'new' && block.status === 'removed')) ? 'absent' : block.status"
        class="mdd-table-gutter"
        :class="`is-side-${side}`"
        style="grid-row: 1 / -1"
      />
      <template v-else>
        <DiffGutter
          v-for="(pair, at) in pairs"
          :key="at"
          :status="pair.cells[side] === null ? 'absent' : pair.status"
          class="mdd-table-gutter"
          :class="`is-side-${side}`"
          :style="{ gridRow: at + 1 }"
        />
      </template>
      <!--
        **表として名乗るのは片側ずつ**(コンテナの1枚のグリッドは並べ方の都合)。
        旧と新は別々の表なので、まとめて1つの表として読み上げさせない。
      -->
      <div
        class="mdd-side"
        :class="`is-side-${side}`"
        :style="{ gridTemplateColumns: columnTracks }"
        role="table"
        :aria-label="layout === 'unified' ? '変更の重ね書き' : SIDE_LABEL[side]"
      >
        <!-- 行も列トラックを親から借りる(`subgrid`)── 列は表で1本、行は箱を持つ -->
        <div v-for="(pair, at) in pairs" :key="at" class="mdd-tr" role="row">
          <div
            v-for="(cell, col) in shadowCells(pair, side)"
            :key="col"
            class="mdd-cell"
            :class="cellClasses(pair, cell, side)"
            :role="pair.head ? 'columnheader' : 'cell'"
          >
            <span class="mdd-cell-body"><MarkedRuns
              :runs="cell"
              :footnote-side="layout === 'split' ? side : undefined"
            /></span>
          </div>
        </div>
      </div>
    </template>
  </div>
</template>

<style scoped>
/*
 * 1つの表 = 1枚のグリッド。**列の組は行のグリッドと同じ変数**から取る
 * ── 別に書くと、境の縦線が表の行だけ横へずれて、ページの縦の線が途切れる。
 * 字の大きさ・行送りは `.msg-table` と同じ変数(差分でない本文の表と食い違わせない)。
 */
.mdd-table {
  display: grid;
  grid-template-columns: var(--mdd-split-columns);
  margin: 5px 0;
  font-size: var(--table-font-size);
  line-height: var(--table-line-height);
}

.mdd-table.is-unified {
  grid-template-columns: var(--mdd-unified-columns);
}

.is-unified > .mdd-num.is-unified-old { grid-column: 1; }
.is-unified > .mdd-num.is-side-new { grid-column: 2; }
.is-unified > .mdd-table-gutter.is-side-new { grid-column: 3; }
.is-unified > .mdd-side.is-side-new {
  grid-column: 4;
  overflow-x: auto;
}

/* anywhereはmin-contentも1文字まで縮めるため、1列では通常の改行機会に戻す。 */
.is-unified .mdd-cell { overflow-wrap: normal; }

/* 表と境だけは全行にまたがる。ガターは行ごと、番号は先頭だけ。 */
.mdd-side,
.mdd-divide {
  grid-row: 1 / -1;
}

.mdd-num { grid-row: 1; }

/*
 * 列の割り当ては**行のグリッドと同じ並び**(`--mdd-split-columns`)
 * ── 1=旧の行番号 / 2=旧のガター / 3=旧の表 / 4=境 / 5=新の行番号 / 6=新のガター / 7=新の表。
 */
.mdd-num.is-side-old {
  grid-column: 1;
}

.mdd-table-gutter.is-side-old {
  grid-column: 2;
}

.mdd-side.is-side-old {
  grid-column: 3;
}

.mdd-divide {
  grid-column: 4;
  margin: 0 9px;
  border-left: 1px solid var(--line);
}

.mdd-num.is-side-new {
  grid-column: 5;
}

.mdd-table-gutter.is-side-new {
  grid-column: 6;
}

.mdd-side.is-side-new {
  grid-column: 7;
}


/*
 * 片側の表。**行トラックは親から借りる**(`subgrid`)── これだけで左右の同じ整列行が
 * 同じ高さになる。左の空きはガターのバーからの9pxで、`MarkdownDiffFace` の本文と同じ。
 *
 * **余った幅は列へ配らない**(`justify-content: start`)── 既定の stretch だと
 * `auto` の列トラックが余白を吸って**短い表でも必ず片側いっぱいに広がる**。
 * 本文の `<table>`(`.msg-table` の `max-width: 100%`)と同じく、内容幅で左に寄せる。
 */
.mdd-side {
  display: grid;
  grid-template-rows: subgrid;
  justify-content: start;
  min-width: 0;
  margin-left: 9px;
}

/*
 * 行。**列トラックは表から借りる**(`subgrid`)ので、行が箱を持っていても
 * 列の幅は表で1本に決まる ── `display: contents` で箱ごと消す手もあるが、
 * あれは行として名乗る要素をアクセシビリティの木から落とすブラウザがある
 * (`role="row"` が消えるとセルが表の直下に並んで構造が壊れる)。
 *
 * TSUZURA: 行トラックも表から借りる。WebKitでは、行が自分で行トラックを持つと、
 * 折り返したセルの高さが表の行トラックに届かず、次の行と重なる。
 * 行もsubgridにして、セルを表の行の高さの計算に加える。
 */
.mdd-tr {
  display: grid;
  grid-column: 1 / -1;
  grid-template-columns: subgrid;
  grid-template-rows: subgrid;
  min-width: 0;
}

/*
 * セル。罫線は**上と左だけ**を持ち、右端と下端は端の行・端の列が閉じる
 * (`border-collapse` の代わり。グリッドには罫線を畳む仕組みが無い)。
 *
 * **長い語も折り返す**。1枚の `<table>` なら横に流して見せられるが、
 * 左右に分けたここではコンテナからはみ出す先が反対側の表になる。
 */
.mdd-cell {
  min-width: 0;
  padding: var(--table-cell-padding);
  /*
   * **四辺すべてを宣言してから太さだけを足す**。`border-top` だけを書くと、
   * 残りの辺は太さが `medium` のまま `style: none` で消えているだけなので、
   * 空の行で `border-style` を破線へ変えた瞬間に**3pxの罫線が生えてくる**。
   */
  /* TSUZURA: 罫線の色はMarkdownプレビューの表と同じ `--border` */
  border: 0 solid var(--border);
  border-top-width: 1px;
  border-left-width: 1px;
  overflow-wrap: anywhere;
}

.mdd-cell:last-child {
  border-right-width: 1px;
}

.mdd-tr:last-child .mdd-cell {
  border-bottom-width: 1px;
}

/*
 * 見出しは塗りで言う(色相は足さない ── この画面の色は状態のために取ってある)。
 * TSUZURA: 背景はMarkdownプレビューの `th` と同じ `--inset`
 */
.mdd-cell.is-head {
  background: var(--inset);
  font-weight: 650;
}

/*
 * 行まるごとの追加・削除は**行を塗り**、書き換えは**セルを塗る**
 * ── 表は列の位置に意味があるので、行を塗ると「どの列が変わったか」が消える。
 */
.mdd-cell.is-added,
.mdd-cell.is-cell-ins {
  background: var(--diff-add-soft);
}

.mdd-cell.is-removed,
.mdd-cell.is-cell-del {
  background: var(--diff-del-soft);
}

/*
 * 空の行。**状態の色を持たない** ── 何が起きたかは真横の緑 / 赤が既に語っている。
 * 無彩色の斜線にするのは、地を塗るだけだと**中身が空のセル**と見分けが付かないため。
 * 罫線を破線に変えて、**表の枠は続いているが、この行はこちら側に無い**と読ませる。
 */
.mdd-cell.is-absent {
  border-style: dashed;
  background: repeating-linear-gradient(
    135deg,
    transparent 0 5px,
    color-mix(in srgb, var(--fg-dim) 28%, transparent) 5px 6px
  );
}

/*
 * 空の行が抱えている中身は**列の幅を決めるためだけ**のもの。
 *
 * - `display: none` にしない ── 消すと列の幅への効き目まで一緒に消える
 * - `visibility: hidden` で見せない(選択・コピー・タブ移動・読み上げのどれにも入らない)
 * - **丈は持たせない**(`block-size: 0`)。持たせると、抱えた中身の折り返しが
 *   行の高さを決めることがあり、**反対側の実物より高い行**ができる
 *
 * ここで消せないのは**要素そのもの**(画像やリンクのDOMは作られる)。同じ中身は
 * 反対側にも立っているので取得は増えないが、**幅を測るためだけに1組ぶん増える**
 * ── 空の行は片側にしか無い行の数だけなので、この代償で列の幅を揃える。
 * ただし表全体が片側に無ければ揃える列も無いため、中身を複製せず空の行だけ残す。
 */
.mdd-cell.is-absent > .mdd-cell-body {
  display: block;
  visibility: hidden;
  block-size: 0;
  overflow: hidden;
}

/*
 * 栞の規則はここに無い。行トラックへ本文側の row スロットを置き、
 * 通常行と同じ囲いとバッジをセルの上へ重ねる。ガターのバーは栞に関与しない。
 */

/* 空の行の下端も破線で受ける(四辺が破線で閉じて、1行ぶんの空きとして読める) */
.mdd-tr:has(> .mdd-cell.is-absent) + .mdd-tr .mdd-cell {
  border-top-style: dashed;
}
</style>
