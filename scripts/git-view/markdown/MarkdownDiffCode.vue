<script setup lang="ts">
/**
 * 描画差分の**コードブロック**(本文直下のもの)。左右と1列が、同じ整列行・外側のガター列を使う。
 * コードブロックは中の行まで左右で揃える。
 *
 * ## なぜフェイスで描かないのか
 *
 * フェイス(`MarkdownDiffFace`)はブロック1つにガターを1つしか持たない。長いコードブロックの
 * 1行だけが変わると、ブロックの先頭に `~` が1つ出るだけで、移動もその先頭へ飛ぶ
 * ── 変わった行がスクロールの先に隠れる。テーブルと同じく、
 * **中の行ごとにガター・移動先・栞を持たせる**ためにコンテナを作り替える。
 *
 * ## 形はテーブルと同じ
 *
 * コンテナは `[旧ガター][旧のコード][境][新ガター][新のコード]` の1枚のグリッド。
 * 列の組は行のグリッドと**同じ変数**(`--mdd-split-columns` / `--mdd-unified-columns`)から取る。
 * 左右のコードは行トラックを**親から借りる**(`grid-template-rows: subgrid`)ので、
 * 片側だけ折り返しても同じ整列行は同じ高さに揃う(高さを測るJSは書かない)。
 *
 * - 片側にしか無い行は、反対側に空の行を敷く(空のフェイスと同じ無彩色のオーバーレイ)
 * - 行は削除行と追加行を対にしない。コード行は行内の差分を持たないので、
 *   1列と左右で行の数が同じになり、移動先のキー(`innerRowKey`)を数え直さずに済む
 *
 * ## 箱の上下の余白は空の行トラック
 *
 * `subgrid` の項目の `padding` / `border` は端の行トラックの丈へ足されるので、
 * 先頭の行のガターの記号が箱の余白のぶん上へずれる。上下の余白は**空の行トラック**
 * (`PAD`)で取り、枠は丈を持たない `box-shadow` で描く。
 */
import { computed } from "vue";
import type { DiffLayout } from "./diff-view";
import { rowsNeedBlockFallback } from "./diff-view";
import type { DiffCodeBlock, DiffSide, PlainStatus } from "./markdown-diff";
import DiffGutter from "./DiffGutter.vue";
import DiffLineNo from "./DiffLineNo.vue";

const props = defineProps<{
  block: DiffCodeBlock;
  layout: DiffLayout;
  /** 行番号の字(旧 / 新)。空文字なら何も出さない(その側に無いブロック) */
  oldLine: string;
  newLine: string;
}>();

/** TSUZURA: 畳んだ行のバー(`fold-code.ts`)のクリック。開くかはCoreが決める */
const emit = defineEmits<{ expand: [key: string] }>();

/** 箱の上下の余白(Markdownプレビューの `pre` の上下の余白と同じ8px)。行トラックとして積む */
const PAD = "8px";

/** 左が変更前・右が変更後(並べる順そのもの) */
const sides = computed<readonly DiffSide[]>(() =>
  props.layout === "split" ? ["old", "new"] : ["new"],
);

const blockFallback = computed(() => rowsNeedBlockFallback(props.block));

/** その側にその行が在るか。1列は全行を1つの箱へ重ねる */
const present = (status: PlainStatus, side: DiffSide): boolean =>
  props.layout === "unified" || (side === "old" ? status !== "added" : status !== "removed");

/**
 * 全行がその側に無いか(片側にしか無いコードブロック)。箱を出さず、空の領域だけを敷く
 * ── 揃える相手の行が1つも無いので、空の行を並べる意味が無い。
 */
const absentSides = computed(() => ({
  old: props.block.lines.every((line) => !present(line.status, "old")),
  new: props.block.lines.every((line) => !present(line.status, "new")),
}));

/**
 * 行トラック。上下の余白の2本と、整列行の数だけ積む ── 左右のコードはこのトラックを
 * `subgrid` で借りる。**行を0本にしない**(`repeat(0, …)` は不正で、宣言ごと無効になる)。
 */
const rowTracks = computed(
  () => `${PAD} repeat(${Math.max(1, props.block.lines.length)}, auto) ${PAD}`,
);
</script>

<template>
  <div class="mdd-code" :class="`is-${layout}`" :style="{ gridTemplateRows: rowTracks }">
    <!--
      栞・移動の測定箱は本文側の row スロット。**変わった行にだけ置く**
      ── かたまりは変わった行だけで組まれるので、変わっていない行を名指すことは無い。
      長いコードブロックで行の数だけ空の箱を作らない。
    -->
    <template v-if="!blockFallback">
      <template v-for="(line, index) in block.lines" :key="index">
        <!-- TSUZURA: 畳んだ行の並びでも、畳む前の行で名指す(`DiffCodeLine.origin`) -->
        <slot
          v-if="line.status !== 'equal'"
          name="row"
          :index="line.origin ?? index"
          :track="index + 2"
        ></slot>
      </template>
    </template>
    <!--
      TSUZURA: 畳んだ行のバー。左右の箱にまたがる1本で、節の畳みのバー(`.mdd-gap`)と同じ言い方をする。
      左右の箱には同じ行トラックに空の行を置き、バーはその上へ重ねる
    -->
    <template v-for="(line, index) in block.lines" :key="`fold-${index}`">
      <button
        v-if="line.fold"
        type="button"
        class="mdd-gap mdd-code-fold"
        :style="{ gridRow: index + 2 }"
        :title="`変更のない ${line.fold.count}行をここに開きます`"
        @click="emit('expand', line.fold.key)"
      >
        変更のない {{ line.fold.count }}行を表示
      </button>
    </template>
    <DiffLineNo v-if="layout === 'unified'" :text="oldLine" class="is-unified-old" />
    <template v-for="(side, at) in sides" :key="side">
      <span v-if="at" class="mdd-divide" aria-hidden="true"></span>
      <DiffLineNo :text="side === 'old' ? oldLine : newLine" :class="`is-side-${side}`" />
      <DiffGutter
        v-if="blockFallback"
        :status="absentSides[side] ? 'absent' : block.status"
        class="mdd-code-gutter"
        :class="`is-side-${side}`"
        style="grid-row: 2 / -2"
      />
      <!-- ガターも変わった行だけ。`equal` と `absent` は印も色も持たないので、置かなくても見え方は同じ -->
      <template v-for="(line, index) in block.lines" v-else :key="index">
        <DiffGutter
          v-if="line.status !== 'equal' && present(line.status, side)"
          :status="line.status"
          class="mdd-code-gutter"
          :class="`is-side-${side}`"
          :style="{ gridRow: index + 2 }"
        />
      </template>
      <div v-if="absentSides[side]" class="mdd-code-absent" :class="`is-side-${side}`"></div>
      <!-- `pre` の中なのでタグの間に空白を1文字も置かない -->
      <pre
        v-else
        class="msg-code mdd-code-side"
        :class="`is-side-${side}`"
      ><span
        v-for="(line, index) in block.lines"
        :key="index"
        class="mdd-code-line"
        :class="line.fold ? 'is-fold' : present(line.status, side) ? `is-${line.status}` : 'is-absent'"
        :style="{ gridRow: index + 2 }"
        :aria-hidden="present(line.status, side) ? undefined : 'true'"
      >{{ present(line.status, side) ? line.text : "" }}</span></pre>
    </template>
  </div>
</template>

<style scoped>
/*
 * 1つのコードブロック = 1枚のグリッド。列の組は行のグリッドと同じ変数から取る
 * (`MarkdownDiffTable` と同じ並び)。外側の上下の余白は `.msg-code` の `margin` と同じ。
 */
.mdd-code {
  display: grid;
  grid-template-columns: var(--mdd-split-columns);
  margin: 5px 0;
}

.mdd-code.is-unified {
  grid-template-columns: var(--mdd-unified-columns);
}

/*
 * 列の割り当て。左右は 1=旧の行番号 / 2=旧のガター / 3=旧のコード / 4=境 /
 * 5=新の行番号 / 6=新のガター / 7=新のコード。1列は 1=旧の行番号 / 2=新の行番号 / 3=ガター / 4=コード。
 */
.mdd-num.is-side-old { grid-column: 1; }
.mdd-code-gutter.is-side-old { grid-column: 2; }
.mdd-code-side.is-side-old,
.mdd-code-absent.is-side-old { grid-column: 3; }
.mdd-divide { grid-column: 4; }
.mdd-num.is-side-new { grid-column: 5; }
.mdd-code-gutter.is-side-new { grid-column: 6; }
.mdd-code-side.is-side-new,
.mdd-code-absent.is-side-new { grid-column: 7; }

.is-unified > .mdd-num.is-unified-old { grid-column: 1; }
.is-unified > .mdd-num.is-side-new { grid-column: 2; }
.is-unified > .mdd-code-gutter.is-side-new { grid-column: 3; }
.is-unified > .mdd-code-side.is-side-new { grid-column: 4; }

/* 行番号は箱の先頭(余白 + 1行目)に1つだけ。中の行ごとには出さない */
.mdd-num { grid-row: 1 / span 2; }

/* 箱と境は全行にまたがる。ガターは行ごと */
.mdd-code-side,
.mdd-code-absent,
.mdd-divide {
  grid-row: 1 / -1;
}

.mdd-divide {
  margin: 0 9px;
  border-left: 1px solid var(--line);
}

/*
 * 片側のコード。**行トラックは親から借りる**(`subgrid`)── これだけで左右の同じ整列行が
 * 同じ高さになる。字・地・角丸は `.msg-code` のまま、上下の余白と枠だけを置き換える
 * (上下の余白は空の行トラック、枠は丈を持たない `box-shadow`。理由は冒頭)。
 */
.msg-code.mdd-code-side {
  display: grid;
  grid-template-rows: subgrid;
  grid-template-columns: minmax(0, 1fr);
  min-width: 0;
  margin: 0 0 0 9px;
  /* TSUZURA: 枠を持たず、横の余白はMarkdownプレビューの `pre` と同じ。上下は空の行トラック(`PAD`) */
  padding: 0 10px;
  border: 0;
}

/*
 * コードの1行。空行が高さゼロに潰れないよう `min-height` を持たせる(本文の空行と同じ理由)。
 * 幅は列いっぱい。長い行は折り返した高さごと塗られる。
 */
.mdd-code-line {
  display: block;
  min-width: 0;
  min-height: 1lh;
}

.mdd-code-line.is-added {
  background: var(--diff-add-soft);
}

.mdd-code-line.is-removed {
  background: var(--diff-del-soft);
}

/*
 * 反対側にしか無い行。**状態の色を持たない**(空のフェイスと同じ無彩色のオーバーレイ)
 * ── 何が起きたかは真横の緑 / 赤が既に語っている。丈は反対側の行が決める。
 * 選択・コピーに入れない(空行として写ると、コピーしたコードに無い行が混ざる)。
 */
.mdd-code-line.is-absent {
  background: color-mix(in srgb, var(--fg-dim) 8%, transparent);
  user-select: none;
}

/*
 * TSUZURA: 畳んだ行のバー。左右の箱にまたがって重ね、箱の中の同じ行トラックの空の行が丈を取る。
 * 見た目は節の畳みのバー(`MarkdownDiffBody` の `.mdd-gap`)を使い、ここは置き場所だけを決める
 */
.mdd-code-fold {
  grid-column: 1 / -1;
  z-index: 1;
  margin: 2px 0;
}

.mdd-code-line.is-fold {
  min-height: calc(1lh + 10px);
  user-select: none;
}

/* 片側にしか無いコードブロックの反対側。`MarkdownDiffFace` の `is-absent` と同じオーバーレイ */
.mdd-code-absent {
  margin-left: 9px;
  border-radius: 4px;
  background: color-mix(in srgb, var(--fg-dim) 8%, transparent);
}

/*
 * 栞の規則はここに無い。行トラックへ本文側の row スロットを置き、
 * 通常行と同じ囲いとバッジをコードの上へ重ねる。ガターのバーは栞に関与しない。
 */
</style>
