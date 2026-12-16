<script setup lang="ts">
/**
 * Markdown**描画**差分の本体。整列済みのブロック列(`markdown-diff.ts` の `MarkdownDiffBlock[]`)を
 * 左に変更前、右に変更後として並べるか、1列に重ねる。parliamentの `MarkdownDiffBody.vue` から写した。
 *
 * ここが持つのは**行の並べ方と栞**だけで、1つのフェイス(ガター+本文)の描き方は
 * `MarkdownDiffFace` にある。
 *
 * TSUZURAで外したもの:
 * - 畳んだ区間を開いたあとのフォーカスの受け渡し: ページのキー操作はCoreが受けるので、
 *   本文の中のフォーカスを持たない
 *
 * ## 高さは行のグリッドが揃える
 *
 * 左右のペインは**同じ `.mdd-row` の中のグリッド項目**なので、行トラックの高さが
 * 両方に効いて自然に揃う ── ペインごとに高さを測って合わせるJSを1行も書かない。
 *
 * ## 行は `data-row` で名指しできる
 *
 * 通常は `MarkdownDiffRow.at`、表・コードブロックの中は `innerRowKey(at, index)` で一意にする。
 * 変更箇所への移動(`diff-scroll.ts`)はこのキーで行を引く。
 */
import type { DiffLayout, MarkdownDiffHunk, MarkdownDiffRow, MarkdownRowKey } from "./diff-view";
import { inHunk, innerRowKey, rowsNeedBlockFallback } from "./diff-view";
import { projectBlock } from "./markdown-diff";
import DiffGutter from "./DiffGutter.vue";
import DiffLineNo from "./DiffLineNo.vue";
import MarkdownDiffCode from "./MarkdownDiffCode.vue";
import MarkdownDiffFace from "./MarkdownDiffFace.vue";
import MarkdownDiffTable from "./MarkdownDiffTable.vue";

const props = defineProps<{
  /**
   * 畳みを適用済みの行(`foldRemovedBlocks` → `foldDiffRows`)。削除は畳まず、
   * 変更の無い区間を畳む(parliamentの既定と同じ)
   */
  rows: MarkdownDiffRow[];
  /** `split` = 左右に並べる / `unified` = 1列に重ねる(ソース差分と共通の1つ) */
  layout: DiffLayout;
  /**
   * いま居るかたまり(**栞**を出す1つ)。`null` なら栞は1つも出ない。
   * 移動でしか変わらない。持つのは親(`diff.js`)で、ここは受け取った1つに印を付ける
   */
  currentHunk?: MarkdownDiffHunk | null;
  /** 栞のバッジに書く字(`2/3`)。親が数えた1つで、ここで数え直さない */
  hunkLabel?: string;
}>();

const isCurrentHunk = (at: MarkdownRowKey): boolean => inHunk(props.currentHunk ?? null, at);

/** 栞のクラス。囲いの上下の辺はかたまりの両端の行だけが持つ */
const hunkClass = (at: MarkdownRowKey) => ({
  "is-current-hunk": isCurrentHunk(at),
  "is-hunk-start": (props.currentHunk?.at ?? null) === at,
  "is-hunk-end": (props.currentHunk?.endAt ?? null) === at,
});

/** バッジの字はかたまりの先頭の行だけに置く */
const hunkLabelOf = (at: MarkdownRowKey): string | undefined =>
  (props.currentHunk?.at ?? null) === at ? props.hunkLabel : undefined;

/**
 * 畳んだ区間のバーのクリック。キーは `fold-code.ts` の約束。
 * parliamentはここで開いた区間を画面の状態に足すが、TSUZURAでは開いた区間をCoreが持つので、
 * キーを親へ渡すだけにする
 */
const emit = defineEmits<{ expand: [key: string] }>();

/**
 * 畳んだバーの字。**隠しているものの単位で名乗る** ── 節をまたいで畳んだバーは「n 節」、
 * 大きすぎる節の中で畳んだバーは節ではないので**行だけ**で言う(`sections: 0`)。
 * parliamentの `MarkdownDiffBody.vue` の `gapLabel` を写した。
 */
const gapLabel = (row: Extract<MarkdownDiffRow, { kind: "gap" }>): string => {
  const size = row.lines ? `${row.lines}行` : `${row.count} ブロック`;
  return row.sections ? `変更のない ${row.sections} 節(${size})` : `変更のない ${size}`;
};

/**
 * 行番号の字。**その側に無い行は空**(0行目を作らない)。
 *
 * 出すのは**ファイルの行番号**(frontmatterの丈を足したあとの数)なので、
 * ソース差分・エディターと**同じ数**を指す。
 */
const lineNo = (row: MarkdownDiffRow, side: "old" | "new"): string =>
  row.kind === "gap"
    ? ""
    : String((side === "old" ? row.span?.oldLine : row.span?.newLine) ?? "");
</script>

<template>
  <div class="mdd" :class="`is-${layout}`">
    <template v-for="row in rows" :key="row.at">
      <!--
        畳んだ削除。段1では畳まないので来ないが、行の種別としては描けるようにしておく。
        左右のときは左だけに置く(消えた側は変更前にしか無い)
      -->
      <div
        v-if="row.kind === 'folded'"
        class="mdd-row is-changed"
        :class="hunkClass(row.at)"
        :data-row="row.at"
        :data-bm-label="hunkLabelOf(row.at)"
      >
        <DiffLineNo :text="lineNo(row, 'old')" />
        <DiffLineNo v-if="layout === 'unified'" :text="lineNo(row, 'new')" />
        <DiffGutter status="removed" />
        <p class="mdd-fold">削除 {{ row.count }} ブロックを畳んでいます</p>
        <template v-if="layout === 'split'">
          <span class="mdd-divide" aria-hidden="true"></span>
          <DiffLineNo :text="lineNo(row, 'new')" />
          <DiffGutter status="absent" />
          <div class="mdd-fold-empty"></div>
        </template>
      </div>
      <!--
        畳んだ変更なしの区間(`foldUnchangedRows`)。**押すと展開する**ので `<button>` で出す。
        左右のときも1本のバー ── 畳んでいるのは旧新のどちらでもない「変わらなかった本文」。
        parliamentの `MarkdownDiffBody.vue` を写した
      -->
      <button
        v-else-if="row.kind === 'gap'"
        type="button"
        class="mdd-gap"
        :data-row="row.at"
        :title="`${gapLabel(row)}をここに開きます`"
        @click="emit('expand', String(row.at))"
      >
        {{ gapLabel(row) }}を表示
      </button>
      <!--
        テーブル。**コンテナを1つにまとめて行を揃える**(`MarkdownDiffTable`)──
        左右を別々の表として描くと、行が増減したぶんだけ下の行がずれる。
      -->
      <div
        v-else-if="row.block.kind === 'table'"
        class="mdd-row is-inner"
        :class="{
          'is-changed': rowsNeedBlockFallback(row.block) && row.block.status !== 'equal',
          ...(rowsNeedBlockFallback(row.block) ? hunkClass(row.at) : {}),
        }"
        :data-row="row.at"
        :data-bm-label="rowsNeedBlockFallback(row.block) ? hunkLabelOf(row.at) : undefined"
      >
        <MarkdownDiffTable
          :block="row.block"
          :layout="layout"
          :old-line="lineNo(row, 'old')"
          :new-line="lineNo(row, 'new')"
        >
          <!-- 表はトラックだけを貸し、栞の条件と描き方は他の行とここで共有する -->
          <template #row="{ index, status }">
            <div
              class="mdd-row mdd-inner-marker"
              :class="{ 'is-changed': status !== 'equal', ...hunkClass(innerRowKey(row.at, index)) }"
              :data-row="innerRowKey(row.at, index)"
              :data-bm-label="hunkLabelOf(innerRowKey(row.at, index))"
              :style="{ gridRow: index + 1 }"
            ></div>
          </template>
        </MarkdownDiffTable>
      </div>
      <!--
        本文直下のコードブロック。テーブルと同じく中の行ごとにガター・移動先・栞を持たせ、
        左右では同じ整列行を同じ行トラックに置く(`MarkdownDiffCode`)。
      -->
      <div
        v-else-if="row.block.kind === 'code'"
        class="mdd-row is-inner"
        :class="{
          'is-changed': rowsNeedBlockFallback(row.block) && row.block.status !== 'equal',
          ...(rowsNeedBlockFallback(row.block) ? hunkClass(row.at) : {}),
        }"
        :data-row="row.at"
        :data-bm-label="rowsNeedBlockFallback(row.block) ? hunkLabelOf(row.at) : undefined"
      >
        <MarkdownDiffCode
          :block="row.block"
          :layout="layout"
          :old-line="lineNo(row, 'old')"
          :new-line="lineNo(row, 'new')"
          @expand="emit('expand', $event)"
        >
          <!-- コードブロックは変わった行にだけ箱を貸すので、ここに来る行は常に変更 -->
          <template #row="{ index, track }">
            <div
              class="mdd-row mdd-inner-marker is-changed"
              :class="hunkClass(innerRowKey(row.at, index))"
              :data-row="innerRowKey(row.at, index)"
              :data-bm-label="hunkLabelOf(innerRowKey(row.at, index))"
              :style="{ gridRow: track }"
            ></div>
          </template>
        </MarkdownDiffCode>
      </div>
      <!-- 1列は新しい側のコンテナに変更の印を重ねて描く。左右は片側へ投影する(`projectBlock`) -->
      <div
        v-else
        class="mdd-row"
        :class="{ 'is-changed': row.block.status !== 'equal', ...hunkClass(row.at) }"
        :data-row="row.at"
        :data-bm-label="hunkLabelOf(row.at)"
      >
        <DiffLineNo :text="lineNo(row, 'old')" />
        <DiffLineNo v-if="layout === 'unified'" :text="lineNo(row, 'new')" />
        <MarkdownDiffFace
          :block="layout === 'split' ? projectBlock(row.block, 'old') : row.block"
          :side="layout === 'split' ? 'old' : 'new'"
        />
        <template v-if="layout === 'split'">
          <span class="mdd-divide" aria-hidden="true"></span>
          <DiffLineNo :text="lineNo(row, 'new')" />
          <MarkdownDiffFace :block="projectBlock(row.block, 'new')" side="new" />
        </template>
      </div>
    </template>
  </div>
</template>

<style scoped>
/*
 * 1行 = 1つのグリッド。**ガターは本文の外**(22px の独立した列)で、
 * 本文側の左端は1pxも動かさない ── 本文の行頭は既に箇条書きの記号と引用の縦線で埋まっている。
 *
 * 1列は旧と新の行番号・ガター・本文の4列。左右は組を2つ並べ、**間に境の列を1つ挟む**。
 * 旧と新に `1fr` ずつ配るので半分ずつになり、**同じ整列行の高さは行トラックが揃える**(JSで測らない)。
 */
.mdd-row {
  display: grid;
  grid-template-columns: var(--mdd-unified-columns);
  align-items: stretch;
}

.is-split .mdd-row {
  grid-template-columns: var(--mdd-split-columns);
}

/*
 * 行番号の列の幅。**4桁 + 右の空きが収まる最小**。
 * 行ごとにグリッドが別なので、`auto` にすると行ごとに列の幅が変わって番号が縦に揃わない。
 */
.mdd {
  --mdd-num: 28px;
  --mdd-unified-columns: var(--mdd-num) var(--mdd-num) 22px minmax(0, 1fr);
  --mdd-split-columns: var(--mdd-num) 22px minmax(0, 1fr) 18px var(--mdd-num) 22px minmax(0, 1fr);
}

/* テーブル・コードブロックの行。列の組を持つのは中のコンテナのほうなので、ここは1列だけ渡す */
.mdd .mdd-row.is-inner {
  grid-template-columns: minmax(0, 1fr);
}

.mdd-inner-marker {
  grid-column: 1 / -1;
  pointer-events: none;
  min-width: 0;
}

/*
 * **栞**(いま居るかたまり)。parliamentと同じ姿で、藍の破線の囲いと左上のバッジ。
 * 行の上にオーバーレイを1枚重ねて描き、本文の位置は1pxも動かさない。
 * コンテナの背景(追加・削除や表の見出し)を塗り替えないので、下に何色があっても同じ姿で出る。
 * バッジは行の箱の外(上)へ出るので、現在地の行は他の行より上の層に置く。
 * 長いかたまりでは囲いの上下の辺が画面の外へ出るので、丈に依らないバッジを添える
 */
.mdd-row.is-current-hunk {
  position: relative;
  z-index: 1;
}

.mdd-row.is-current-hunk::before {
  content: "";
  position: absolute;
  inset: 0;
  z-index: 1;
  border-left: 2px dashed var(--diff-bookmark);
  border-right: 2px dashed var(--diff-bookmark);
  pointer-events: none;
}

.mdd-row.is-current-hunk.is-hunk-start::before {
  border-top: 2px dashed var(--diff-bookmark);
}

.mdd-row.is-current-hunk.is-hunk-end::before {
  border-bottom: 2px dashed var(--diff-bookmark);
}

/*
 * バッジ(`2/5`)。行の外(上)へ丸ごと出し、底を囲いの上辺に接させる。破線にもガターの記号にも重ねない。
 * 背景は不透明な `--card` で、緑・赤のどの行の上にも出る。字が無ければバッジも出さない
 */
.mdd-row.is-current-hunk.is-hunk-start[data-bm-label]::after {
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

/* 旧と新の境。**線1本だけ** ── 左右に分かれていることは2つの本文が並んでいる時点で見えている */
.mdd-divide {
  margin: 0 9px;
  border-left: 1px solid var(--line);
}

.mdd-fold {
  padding: 2px 8px;
  margin-left: 9px;
  border-radius: 4px;
  background: var(--diff-del-soft);
  color: var(--fg-dim);
  font-size: 11.5px;
}

.mdd-fold-empty {
  margin-left: 9px;
  border-radius: 4px;
  background: color-mix(in srgb, var(--fg-dim) 8%, transparent);
}
</style>
