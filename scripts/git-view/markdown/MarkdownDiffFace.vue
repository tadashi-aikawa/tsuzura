<script setup lang="ts">
/**
 * 描画差分の**1つのフェイス**(ガター列 + 本文)。
 *
 * ## なぜフェイスが単位なのか
 *
 * 1列(重ね書き)は1行にフェイスが1つ、左右(side-by-side)は1行にフェイスが2つ並ぶ
 * ── **描き方はどちらも同じ**なので、コンテナをここへ1本にまとめて `MarkdownDiffBody` は
 * 「行をどう並べるか」だけを持つ。左右のために本文のレンダラーをもう1本書かない。
 *
 * ## 根が2つある
 *
 * ガターと本文を**包む箱を作らない**(`<div>` を1枚挟まない)。行のグリッド
 * (`.mdd-row` の 2列 / 4列)へ**直接**並ぶ必要があるため ── 包むと、
 * 左右で同じ整列行の高さが揃わなくなる(揃えているのは行のグリッドの行トラック)。
 *
 * ## 空のフェイス
 *
 * `block` が `null` = **反対側にしか無いブロック**(左右のときだけ起こる)。
 * 記号も色バーも出さず、地をごく薄く沈めるだけにする ── 何が起きたかは
 * 反対側のフェイス(緑 / 赤)が既に語っているので、こちらで二度言わない。
 *
 * parliamentの `MarkdownDiffFace.vue` から写し、開く操作・画像の版・投稿のコンテナを外した。
 */
import { computed, inject, provide } from "vue";
import { footnoteSideKey } from "./footnote-side";
import { bulletHang } from "./bullet-hang";
import { type BulletRunsLabel, bulletRunsLabel } from "./bullet-label";
import { calloutFace } from "./callout";
import type { MarkdownDiffBlock, MarkedRun } from "./markdown-diff";
import { cellMark, formattingMark } from "./markdown-diff";
import { MAX_CONTAINER_DEPTH } from "./message-tokens";
import CalloutIcon from "./CalloutIcon.vue";
import DiffGutter from "./DiffGutter.vue";
import InlineSvgFigure from "./InlineSvgFigure.vue";
import MermaidFigure from "./MermaidFigure.vue";
import MarkedRuns from "./MarkedRuns.vue";
import TaskCheckbox from "./TaskCheckbox.vue";

const props = defineProps<{
  /** このフェイスに立つブロック。`null` なら空のフェイス(反対側にしか無い) */
  block: MarkdownDiffBlock | null;
  /**
   * **calloutの中身として描かれているか**。中では**ガター列を出さない**
   * ── 行番号も記号もガターの列は本文の外の1本で、コンテナの中にその列は無い
   * (中の1行に番号を振ると、ソースの行番号と数が合わない)。
   *
   * 背景の色(`is-added` / `is-removed`)は中でもそのまま持つ。中身のブロックは
   * 自分の `status` を持っているので、**塗る規則をコンテナの内外で変えない**。
   */
  nested?: boolean;
  containerDepth?: number;
  side?: "old" | "new";
}>();

const inheritedSide = inject(footnoteSideKey, computed(() => "new" as const));
provide(footnoteSideKey, computed(() => props.side ?? inheritedSide.value));

/** フェイスの状態クラス。空のフェイスは `is-absent`(状態の色を1つも持たない) */
const faceClass = (): string => (props.block ? `is-${props.block.status}` : "is-absent");

// TSUZURA: 複数行の引用やコールアウトは、変更のある行や題だけに背景を付ける。
const formatClass = (runs: MarkedRun[]): string | undefined => {
  const mark = formattingMark(runs);
  return mark && `format-${mark}`;
};

/**
 * コンテナの中の行。`MarkdownBody.blockLines` と同じ形で、**引用だけが複数行を抱える**。
 * コードとテーブルは自前のコンテナを持つのでここへは来ない。
 */
const blockRuns = (block: MarkdownDiffBlock): MarkedRun[][] => {
  if (block.kind === "quote") return (block.lines ?? []).map((line) => line.runs);
  return block.kind === "code" ||
    block.kind === "table" ||
    block.kind === "svg" ||
    block.kind === "mermaid" ||
    block.kind === "footnote" ||
    block.kind === "callout"
    ? []
    : [block.runs];
};

/** 箇条書きの行頭の「ラベル: 」。**`MarkdownBody` と同じ判定**(`bullet-label.ts`) */
const labelOf = (block: MarkdownDiffBlock, runs: MarkedRun[]): BulletRunsLabel | null =>
  block.kind === "bullet" ? bulletRunsLabel(runs, block.status) : null;

/** 見出しのレベル。**`MarkdownBody` と同じ畳み方**(h5以降は1つ) */
const headingClass = (block: MarkdownDiffBlock): string | null =>
  block.kind === "heading" ? `msg-h${Math.min(block.level, 5)}` : null;

</script>

<template>
  <DiffGutter v-if="!nested" :status="block ? block.status : 'absent'" />
  <div class="mdd-body" :class="[faceClass(), { 'is-nested': nested }, block && 'runs' in block && formatClass(block.runs)]">
    <template v-if="block">
      <section v-if="block.kind === 'footnote'" class="msg-footnote" :aria-label="`${block.status === 'removed' ? '削除された旧版の' : ''}脚注 ${block.number}`">
        <span class="msg-footnote-number" :title="`脚注ID: ${block.id}`"><span v-if="block.status === 'removed'">旧 </span>{{ block.number }}.</span>
        <div class="msg-footnote-content">
          <span v-if="block.rawChanged" class="msg-footnote-source">原文変更・ソースで確認</span>
          <MarkdownDiffFace v-for="(inner, at) in block.blocks" :key="at" :block="inner" nested />
        </div>
      </section>
      <!--
        コードフェンス。**中は行単位**で塗る ── コード行はトークン化していないので
        行内を割る境界が無く、変わった行は削除行+追加行の並びで出る(gitと同じ読み方)。
        `pre` の中なのでタグの間に空白を1文字も置かない。
      -->
      <pre
        v-else-if="block.kind === 'code'"
        class="msg-code"
      ><span v-for="(codeLine, at) in block.lines" :key="at" class="mdd-code-line" :class="`is-${codeLine.status}`">{{ codeLine.text }}</span></pre>
      <!-- TSUZURA: 原文が替わったら、読めなかった図も新しい画像として読み直す。 -->
      <InlineSvgFigure v-else-if="block.kind === 'svg'" :key="block.text" :text="block.text" />
      <!--
        mermaidの図。**そのフェイスの版の図**(左=変更前 / 右=変更後。側は `projectBlock` が選ぶ)。
        背景の色はコンテナ(`.mdd-body`)が語るので、図そのものは本文側と同じ描き方。
      -->
      <MermaidFigure v-else-if="block.kind === 'mermaid'" :text="block.text" />
      <!--
        callout・脚注内のテーブル。中にガター列を作らない既存の契約を保つ。
        本文直下のテーブルは両レイアウトとも MarkdownDiffTable が描く。
        **行で整列し、セルで塗る**(表を2枚出さない)。
        列が増えたぶんのセルは片側の印だけを持って現れる。
      -->
      <div v-else-if="block.kind === 'table'" class="msg-table-wrap">
        <table class="msg-table">
          <thead v-if="block.header.length">
            <tr v-for="(headRow, at) in block.header" :key="at" :class="`is-${headRow.status}`">
              <th
                v-for="(cell, col) in headRow.cells"
                :key="col"
                :class="cellMark(cell) ? `is-cell-${cellMark(cell)}` : undefined"
              >
                <MarkedRuns :runs="cell" />
              </th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="(bodyRow, at) in block.rows" :key="at" :class="`is-${bodyRow.status}`">
              <td
                v-for="(cell, col) in bodyRow.cells"
                :key="col"
                :class="cellMark(cell) ? `is-cell-${cellMark(cell)}` : undefined"
              >
                <MarkedRuns :runs="cell" />
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <!--
        callout。**コンテナも塗りも `MarkdownBody` と同じ**で、違うのは中身の運び方だけ
        ── 題は `MarkedRuns`、中身はパーサと共有する上限まで `nested` で再帰する
        (ガター列は本文の外の1本なので、中では出さない)。

        コンテナの色は種別が決める(`calloutFace`)。左のフェイスでは `projectBlock` が
        `before` の種別へ戻しているので、**存在しなかった版の色**は出ない。
      -->
      <div
        v-else-if="block.kind === 'callout' && (containerDepth ?? 0) < MAX_CONTAINER_DEPTH"
        class="msg-callout"
        :class="`is-${calloutFace(block.type)}`"
      >
        <div class="msg-callout-title" :class="formatClass(block.title)">
          <CalloutIcon :face="calloutFace(block.type)" />
          <span v-if="block.titled" class="msg-line-body">
            <MarkedRuns :runs="block.title" />
          </span>
          <span v-else class="msg-callout-kind">{{ block.type }}</span>
        </div>
        <div v-if="block.blocks.length" class="msg-callout-body">
          <MarkdownDiffFace
            v-for="(inner, at) in block.blocks"
            :key="at"
            nested
            :container-depth="(containerDepth ?? 0) + 1"
            :block="inner"
          />
        </div>
      </div>
      <div
        v-else-if="block.kind === 'quote' && block.blocks && (containerDepth ?? 0) < MAX_CONTAINER_DEPTH"
        class="msg-block msg-quote msg-quote-composite"
      >
        <template v-for="(inner, at) in block.blocks" :key="at">
          <div v-if="inner.kind === 'line'" class="msg-line" :class="[`is-${inner.status}`, formatClass(inner.runs)]">
            <span class="msg-line-body">
              <MarkedRuns :runs="inner.runs" />
            </span>
          </div>
          <MarkdownDiffFace v-else
            v-bind="{ ...props, block: inner, nested: true, containerDepth: (containerDepth ?? 0) + 1 }"
          />
        </template>
      </div>
      <!-- 行のコンテナ。**`MarkdownBody` とまったく同じ2段**(コンテナ > 行) -->
      <div
        v-else
        class="msg-block"
        :class="{
          'msg-quote': block.kind === 'quote',
          'msg-head-block': block.kind === 'heading',
          'msg-blank': block.kind === 'line' && !block.runs.length,
        }"
        :style="
          block.kind === 'bullet' && block.depth > 0
            ? { marginInlineStart: `${block.depth * 1.15}em` }
            : undefined
        "
      >
        <div
          v-for="(runs, at) in blockRuns(block)"
          :key="at"
          class="msg-line"
          :class="[
            {
              'msg-heading': block.kind === 'heading',
              'msg-bullet': block.kind === 'bullet',
            },
            headingClass(block),
            block.kind === 'quote' && formatClass(runs),
            block.kind === 'quote' && block.lines ? `is-${block.lines[at].status}` : null,
          ]"
          :style="block.kind === 'bullet' ? { '--bullet-hang': bulletHang(block).width } : undefined"
        >
          <!-- 記号の置き方は `MarkdownBody.vue` と同じ(コピーで記号の後ろに改行を入れない)。タグの間に空白を入れない -->
          <span v-if="block.kind === 'bullet'" class="bullet-mark"><template v-if="bulletHang(block).showMarker">{{ block.marker }}</template><TaskCheckbox
            v-if="block.checked !== undefined"
            :class="{ 'after-marker': bulletHang(block).showMarker }"
            :checked="block.checked"
          />{{ " " }}</span><span class="msg-line-body">
            <!-- 行頭の「ラベル: 」は `MarkdownBody` と同じ塗りで描く。一部だけ変わった行でラベルに差分の印が付いたものは塗らない -->
            <span v-if="labelOf(block, runs)" class="bullet-label" :class="{ 'is-nested': block.kind === 'bullet' && block.depth > 0, 'is-long': labelOf(block, runs)!.long }">{{ labelOf(block, runs)!.label }}<span class="bullet-label-colon">:</span></span>
            <MarkedRuns :runs="labelOf(block, runs)?.runs ?? runs" />
          </span>
        </div>
      </div>
    </template>
  </div>
</template>

<!-- コンテナのCSSは写した元の本文と同じ `markdown.css`(段2でプレビューの見た目へそろえる) -->
<style src="./markdown.css"></style>

<style scoped>
/* 本文。ガターとの間の空きは、本文の左端が動かない範囲で最小に */
.mdd-body {
  min-width: 0;
  padding-left: 9px;
}

/*
 * calloutの中のフェイス。**ガター列の外に居ないので左の余白を持たない**
 * ── コンテナ(`.msg-callout-body`)が既に自分の余白を持っている。
 */
.mdd-body.is-nested {
  padding-left: 0;
}

/* 中身の最初と最後はコンテナの余白と二重に空かない(素の本文では `.msg-callout-body` の規則が担う) */
.mdd-body.is-nested:first-child > :first-child {
  margin-top: 0;
}

.mdd-body.is-nested:last-child > :last-child {
  margin-bottom: 0;
}

/*
 * TSUZURA: 装飾を変更した行には追加・削除と同じ薄い背景を敷く。変更した語は MarkedRuns が濃く塗る。
 */
.mdd-body.is-added,
.mdd-body.is-removed,
.mdd-body.format-ins,
.mdd-body.format-del {
  border-radius: 4px;
}

.mdd-body.is-added,
.format-ins {
  background: var(--diff-add-soft);
}

.mdd-body.is-removed,
.format-del {
  background: var(--diff-del-soft);
}

/*
 * 空のフェイス(左右のときだけ)。**状態の色を持たない** ── 何が起きたかは反対側の
 * 緑 / 赤が既に語っているので、ここは「並べる相手が居ない」ことだけを言う。
 *
 * 無彩色の薄いオーバーレイ(`--fg-dim` を8%)にするのは、**light と dark で同じ意味に見せる**ため
 * ── `--card-2` の背景を敷くと light では地(`--bg`)より明るくて何も見えず、
 * dark では逆に持ち上がって「そこに何かある」と読める。オーバーレイなら light では沈み、
 * dark では霞み、どちらも「使われていない場所」として届く。
 */
.mdd-body.is-absent {
  border-radius: 4px;
  background: color-mix(in srgb, var(--fg-dim) 8%, transparent);
}

/*
 * コードフェンスの中の行。**`display: block` で1行を占める**(`pre` の中なので
 * 改行文字は要らない)。空行が高さゼロに潰れないよう `min-height` を持たせるのは、
 * 本文の空行(`.msg-line`)と同じ理由。
 *
 * **幅は指定しない**。コードブロックはコンテナの幅で折り返す(`.msg-code`)ので、
 * blockの既定幅のまま背景がコンテナいっぱいに届き、長い行は折り返した高さごと塗られる。
 * `width: max-content` を置くと折り返さずにコンテナを突き破る。
 */
.mdd-code-line {
  display: block;
  min-height: 1lh;
}

.mdd-code-line.is-added {
  background: var(--diff-add-soft);
}

.mdd-code-line.is-removed {
  background: var(--diff-del-soft);
}

/* 引用の中の行。**縦線は切らない**ので、塗るのは行の背景だけ */
.msg-line.is-added {
  background: var(--diff-add-soft);
}

.msg-line.is-removed {
  background: var(--diff-del-soft);
}

/*
 * テーブルの行とセル。**行まるごとの追加・削除は行を塗り、書き換えはセルを塗る**
 * ── 表は列の位置に意味があるので、行を塗ってしまうと「どの列が変わったか」が消える。
 */
tr.is-added > th,
tr.is-added > td {
  background: var(--diff-add-soft);
}

tr.is-removed > th,
tr.is-removed > td {
  background: var(--diff-del-soft);
}

th.is-cell-ins,
td.is-cell-ins {
  background: var(--diff-add-soft);
}

th.is-cell-del,
td.is-cell-del {
  background: var(--diff-del-soft);
}

/*
 * **栞の規則はここに無い**。いま居るかたまりの印は、行の上に1枚重ねるオーバーレイ
 * (`MarkdownDiffBody`)とガターのバーの色(`DiffGutter`)で、**本文の背景は1つも塗り替えない**。
 *
 * 初版はこのフェイスが自前で敷いた不透明な地の上へ沈みを1枚重ねていた
 * ── フェイスを1つ足すたびに、その一覧へ足し忘れないという約束が要った。
 * 印を行の上のオーバーレイへ出した時点で、その約束ごと消えている。
 */
</style>
