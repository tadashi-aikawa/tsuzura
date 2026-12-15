<script setup lang="ts">
/**
 * Markdown**描画**差分の本体。整列済みのブロック列(`markdown-diff.ts` の `MarkdownDiffBlock[]`)を
 * 左に変更前、右に変更後として並べる。parliamentの `MarkdownDiffBody.vue` から写した。
 *
 * ここが持つのは**行の並べ方だけ**で、1つのフェイス(ガター+本文)の描き方は
 * `MarkdownDiffFace` にある。
 *
 * TSUZURAで外したもの:
 * - 1列(重ね書き): Gitビューのソース差分は左右だけなので、描画差分も左右だけにした
 * - 栞・変更のかたまりへの移動: フェーズ3で入れる。`d u gg G` のスクロールで読む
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
 * フェーズ3の変更箇所への移動はこのキーで行を引く。
 */
import type { MarkdownDiffRow } from "./diff-view";
import { innerRowKey, rowsNeedBlockFallback } from "./diff-view";
import { projectBlock } from "./markdown-diff";
import DiffGutter from "./DiffGutter.vue";
import DiffLineNo from "./DiffLineNo.vue";
import MarkdownDiffCode from "./MarkdownDiffCode.vue";
import MarkdownDiffFace from "./MarkdownDiffFace.vue";
import MarkdownDiffTable from "./MarkdownDiffTable.vue";

defineProps<{
  /**
   * 畳みを適用済みの行(`foldRemovedBlocks` → `foldDiffRows`)。削除は畳まず、
   * 変更の無い区間を畳む(parliamentの既定と同じ)
   */
  rows: MarkdownDiffRow[];
}>();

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
  <div class="mdd is-split">
    <template v-for="row in rows" :key="row.at">
      <!-- 畳んだ削除。段1では畳まないので来ないが、行の種別としては描けるようにしておく -->
      <div v-if="row.kind === 'folded'" class="mdd-row is-changed" :data-row="row.at">
        <DiffLineNo :text="lineNo(row, 'old')" />
        <DiffGutter status="removed" />
        <p class="mdd-fold">削除 {{ row.count }} ブロックを畳んでいます</p>
        <span class="mdd-divide" aria-hidden="true"></span>
        <DiffLineNo :text="lineNo(row, 'new')" />
        <DiffGutter status="absent" />
        <div class="mdd-fold-empty"></div>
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
        :class="{ 'is-changed': rowsNeedBlockFallback(row.block) && row.block.status !== 'equal' }"
        :data-row="row.at"
      >
        <MarkdownDiffTable
          :block="row.block"
          layout="split"
          :old-line="lineNo(row, 'old')"
          :new-line="lineNo(row, 'new')"
        >
          <template #row="{ index, status }">
            <div
              class="mdd-row mdd-inner-marker"
              :class="{ 'is-changed': status !== 'equal' }"
              :data-row="innerRowKey(row.at, index)"
              :style="{ gridRow: index + 1 }"
            ></div>
          </template>
        </MarkdownDiffTable>
      </div>
      <!--
        本文直下のコードブロック。テーブルと同じく中の行ごとにガターを持たせ、
        左右では同じ整列行を同じ行トラックに置く(`MarkdownDiffCode`)。
      -->
      <div
        v-else-if="row.block.kind === 'code'"
        class="mdd-row is-inner"
        :class="{ 'is-changed': rowsNeedBlockFallback(row.block) && row.block.status !== 'equal' }"
        :data-row="row.at"
      >
        <MarkdownDiffCode
          :block="row.block"
          layout="split"
          :old-line="lineNo(row, 'old')"
          :new-line="lineNo(row, 'new')"
          @expand="emit('expand', $event)"
        >
          <template #row="{ index, track }">
            <div
              class="mdd-row mdd-inner-marker is-changed"
              :data-row="innerRowKey(row.at, index)"
              :style="{ gridRow: track }"
            ></div>
          </template>
        </MarkdownDiffCode>
      </div>
      <div
        v-else
        class="mdd-row"
        :class="{ 'is-changed': row.block.status !== 'equal' }"
        :data-row="row.at"
      >
        <DiffLineNo :text="lineNo(row, 'old')" />
        <MarkdownDiffFace :block="projectBlock(row.block, 'old')" side="old" />
        <span class="mdd-divide" aria-hidden="true"></span>
        <DiffLineNo :text="lineNo(row, 'new')" />
        <MarkdownDiffFace :block="projectBlock(row.block, 'new')" side="new" />
      </div>
    </template>
  </div>
</template>

<style scoped>
/*
 * 1行 = 1つのグリッド。**ガターは本文の外**(22px の独立した列)で、
 * 本文側の左端は1pxも動かさない ── 本文の行頭は既に箇条書きの記号と引用の縦線で埋まっている。
 *
 * 左右の組を2つ並べ、**間に境の列を1つ挟む**。旧と新に `1fr` ずつ配るので
 * 半分ずつになり、**同じ整列行の高さは行トラックが揃える**(JSで測らない)。
 */
.mdd-row {
  display: grid;
  grid-template-columns: var(--mdd-split-columns);
  align-items: stretch;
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
