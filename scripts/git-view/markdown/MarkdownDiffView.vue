<script setup lang="ts">
/**
 * Markdownの**描画差分**の入口。新旧の本文からブロックを整列し、frontmatterのバーと
 * 本文(`MarkdownDiffBody`)を描く。parliamentの `CommitDiffView.vue` の描画タブの部分を写した。
 *
 * 描画とソースのどちらを出すかはCoreの `GitViewState` が決め、この部品は渡された本文を描くだけ。
 *
 * - 左が変更前、右が変更後。整列(`alignMarkdownBlocks`)は類似度でブロックを対応付け、
 *   同じ見た目になる書き方の違いは差分にしない
 * - その版に無い側(追加・削除されたファイル)は `null` で受ける。`""` に潰すと
 *   `messageBlockEntries("")` が空行1つを返し、存在しない1行目が生える
 * - 削除は畳まず、変更の無い区間を畳む(parliamentの既定と同じ)
 * - 変更のかたまりを数えて親へ渡す。どこに居るか(栞)と移動は親(`diff.js`)が持つ
 * - 畳んだ区間はクリックで開く。開いた区間はCoreの `GitViewState` が持ち(`expanded`)、
 *   この部品はクリックを親へ知らせるだけ。開くと描く要素の数が上限を超える区間は開かず、
 *   `refuse` で親に理由を出させる。判定に使った開いた区間の数を添えて送る。親は文書の番号を添え、
 *   本文が替わったあとか、Coreが先に別の区間を開いていれば、Coreに断らせる
 * - 埋め込み画像は変更ファイル一覧へ結び、画像が変わった行にも変更の印を付けてから畳む(`diff-embed.ts`)
 * - 計算量と表のセルの数に上限を置く(`diff-budget.ts`)。描く要素の数にも置く(`drawn-elements.ts`)。
 *   超えたら本文を描かず、理由を出してソース差分へ案内する
 * - 長すぎる行や行数の本文はCoreが先に断る(`blocked`)。そのときは本文を解析しない
 */
import { computed, provide, watch } from "vue";
import { changedHunks, type DiffLayout, type MarkdownDiffHunk, type MarkdownDiffRow } from "./diff-view";
import { type ImageBases, type ImageContext, imageContextKey, imagePlan, imageResolver } from "./image-source";
import { alignMarkdownDiff, type EmbedContext, viewMarkdownDiff } from "./render-diff";
import MarkdownDiffBody from "./MarkdownDiffBody.vue";

const props = defineProps<{
  oldText: string | null;
  newText: string | null;
  /**
   * 本文が同じとき(改名だけ・空ファイルの追加と削除)の一言。parliamentと同じく、
   * 描画差分では一言に続けて本文も描く。ソース差分は一言だけを出す
   */
  unchanged?: string;
  /**
   * Coreが描画差分を計算しないと決めた理由(`GitDiffContent.markdownRenderBlock`)。
   * 渡されたら本文を解析せず、理由だけを出す
   */
  blocked?: "line" | "lines";
  /** 開いた区間のキー(`fold-code.ts`)。Coreが持ち、本文が替わると空になる */
  expanded: readonly string[];
  /** 画像を読む基準のURL(`image-source.ts`)。無ければ画像を代替テキストで描く */
  imageBases?: ImageBases;
  /** 変更ファイル一覧と新旧のMarkdownのパス。埋め込み画像を一覧へ結ぶ(`diff-embed.ts`) */
  embeds?: EmbedContext | null;
  /** 1列か左右か。ソース差分と共通の1つ */
  layout: DiffLayout;
  /** いま居るかたまり(栞)と、バッジの字。持つのは親(`diff.js`) */
  currentHunk?: MarkdownDiffHunk | null;
  hunkLabel?: string;
}>();

const emit = defineEmits<{
  /** 上限で本文を描かなかったか。親(`diff.js`)が「描画」「ソース」のツールチップの案内をそろえる */
  limit: [limited: boolean];
  /**
   * 畳んだ区間を開く。開いても描く要素の数が上限に収まるときだけ。判定に使った開いた区間の数を添える
   * (1つの文書の中では開いた区間は増えるだけなので、数がその文書の中の版になる)
   */
  expand: [key: string, expanded: number, heading: boolean];
  /** 開くと上限を超えるので開かなかった */
  refuse: [heading: boolean];
  /**
   * 変更のかたまりの並び(`changedHunks`)。本文を描かないときは空。
   * 数えるのは畳む前の行なので、区間を開いても数は変わらない。移動と栞は親が持つ
   */
  hunks: [hunks: MarkdownDiffHunk[]];
  /**
   * 描いている本文の行。目次(`markdown-outline.ts`)は畳む前の `rows` から組み、
   * 畳んだ節へ飛ぶときは `viewRows` で覆っている区間を探して `expand` で開く。本文を描かないときは `null`
   */
  view: [view: { rows: MarkdownDiffRow[]; viewRows: MarkdownDiffRow[]; expand: (key: string, heading: boolean) => boolean } | null];
}>();

/* 解析と整列。本文が替わったときだけ計算し直す(区間を開いても計算し直さない) */
const aligned = computed(() =>
  props.blocked
    ? { limit: props.blocked }
    : alignMarkdownDiff(props.oldText, props.newText, undefined, props.embeds ?? null),
);

/*
 * 画像を読む文脈。読んでよいURLは描く前に本文全体で数える(`imagePlan`)。
 * 区間を開いても数え直さない(畳んだ区間の画像も数えてある)
 */
provide(
  imageContextKey,
  computed((): ImageContext | null => {
    const value = aligned.value;
    if (!props.imageBases || value.limit !== undefined) return null;
    /* 行き先は記法・側ごとに1回だけ解き、数えるときと描くときで使い回す */
    const resolve = imageResolver(props.imageBases, value.bindings, {
      repoRoot: props.embeds?.repoRoot ?? null,
      homeDir: props.embeds?.homeDir ?? null,
    });
    return { resolve, allowed: imagePlan(value.blocks, resolve) };
  }),
);

const expandedSet = computed(() => new Set(props.expanded));

/*
 * 畳みと見積もり。Coreから受けた開いた区間が上限を超える形は、開く前に断るので来ないが、
 * 来ても理由を出す(`elements`)
 */
const result = computed(() => {
  const value = aligned.value;
  if (value.limit !== undefined) return { limit: value.limit };
  const view = viewMarkdownDiff(value, { expanded: expandedSet.value });
  return view ? { ...value, ...view } : { limit: "elements" as const };
});

/**
 * 開くかを決める。開いたあとの行を数え、上限に収まるときだけCoreへ知らせる。
 * Coreへ知らせたら true(目次から飛ぶときは、開いた区間が戻ってから寄せる)
 */
const expand = (key: string, heading = false): boolean => {
  const value = aligned.value;
  if (value.limit !== undefined || expandedSet.value.has(key)) return false;
  const next = new Set(expandedSet.value);
  next.add(key);
  if (viewMarkdownDiff(value, { expanded: next })) {
    emit("expand", key, props.expanded.length, heading);
    return true;
  }
  emit("refuse", heading);
  return false;
};

watch(result, (value) => emit("limit", value.limit !== undefined), { immediate: true });

/* かたまりは畳む前の行で数える。本文を描かないとき(上限)は移動先が無い */
const hunks = computed(() => {
  const value = aligned.value;
  return value.limit === undefined && result.value.limit === undefined ? changedHunks(value.rows) : [];
});
watch(hunks, (value) => emit("hunks", value), { immediate: true });
watch(
  result,
  (value) => {
    const rows = aligned.value.limit === undefined ? aligned.value.rows : null;
    emit("view", rows && value.limit === undefined ? { rows, viewRows: value.rows, expand } : null);
  },
  { immediate: true },
);

/**
 * 上限を超えたときの理由。どちらもソース差分なら描けることを添える。
 * 行の長さはUTF-16の数で判定する(絵文字は2つ。改行の直前の `\r` は数えない)ので、
 * 利用者が数える字数と食い違わないよう、数は出さない
 */
const LIMIT_MESSAGES = {
  work: "長い段落や書き換えの多い本文で、描画差分の計算が上限を超えるため表示しません",
  cells: "表のセルが多すぎるため、描画差分を表示しません",
  /* 描く要素の数(`drawn-elements.ts`)。利用者が数えられるのは行と記法なので、要素の数とは言わない */
  elements: "本文が長いため、描画差分を表示しません",
  line: "長い行があるため、描画差分を表示しません",
  lines: "行が多すぎるため、描画差分を表示しません",
} as const;
</script>

<template>
  <!--
    本文が同じとき(改名だけ)は、ソース差分も一言だけで本文を出さない。t の案内は出さず、一言を残す
  -->
  <div v-if="result.limit" class="mdd-view">
    <p v-if="unchanged" class="mdd-quiet">{{ unchanged }}</p>
    <p class="mdd-limit">
      {{ LIMIT_MESSAGES[result.limit] }}<template v-if="!unchanged"><br />t でソース差分を表示できます</template>
    </p>
  </div>
  <!-- `data-elements` は描く要素の数の見積もり。AppKitのテストが実際の要素の数と突き合わせる -->
  <div v-else class="mdd-view" :data-elements="result.elements">
    <p v-if="unchanged" class="mdd-quiet">{{ unchanged }}</p>
    <!--
      **描画の上では何も変わっていない**とき。`- ` と `* ` のように同じ見た目になる
      書き方の違いは差分にしないので、ソースには差があるのに印が1つも出ないことが起こる。
      黙って印の無い本文を見せず、ソース差分で確かめられることを言う。
    -->
    <p v-else-if="!result.changed && !result.metaHasChanges" class="mdd-quiet">
      描画の上では変わっていません(書き方だけの差は t でソース差分に切り替えて確かめてください)
    </p>
    <dl v-if="result.metaFields.length" class="mdd-meta">
      <template v-for="field in result.metaFields" :key="field.key">
        <dt :class="{ 'meta-equal': field.status === 'equal' }">{{ field.key }}</dt>
        <dd>
          <span
            v-for="(row, index) in field.rows"
            :key="index"
            class="meta-value"
            :class="{
              'meta-equal': row.status === 'equal',
              'meta-old': row.status === 'removed',
              'meta-new': row.status === 'added',
            }"
          >
            <span class="meta-sign">{{ row.status === 'removed' ? '−' : row.status === 'added' ? '+' : '' }}</span>
            <span v-if="!row.text" class="meta-empty">(空)</span>
            <span
              v-for="(run, runIndex) in row.runs"
              v-else
              :key="runIndex"
              :class="{ 'meta-emphasis': run.changed }"
            >{{ run.text }}</span>
          </span>
        </dd>
      </template>
    </dl>
    <MarkdownDiffBody
      :rows="result.rows"
      :layout="layout"
      :current-hunk="currentHunk"
      :hunk-label="hunkLabel"
      @expand="expand"
    />
  </div>
</template>

<style scoped>
/* 外側の余白はソース差分と同じく `.body` が持つ */
.mdd-view {
  color: var(--fg);
  /* 本文はMarkdownプレビューと同じフォント設定を使う。 */
  font-family: var(--markdown-family, inherit);
  font-size: var(--markdown-size, var(--md-font-size));
  line-height: var(--md-line-height);
}

.mdd-quiet {
  margin: 0 0 14px 10px;
  color: var(--fg-dim);
  font-size: 11.5px;
}

/* ソース差分の `.state` と同じ置き方。本文の代わりに理由だけを出す */
.mdd-limit {
  margin: 24px 10px;
  color: var(--fg-dim);
  text-align: center;
}

.mdd-meta {
  display: grid;
  grid-template-columns: auto minmax(0, 1fr);
  gap: 2px 10px;
  margin: 0 0 14px 10px;
  padding: 8px 10px;
  border: 1px solid var(--line-soft);
  border-radius: 8px;
  background: var(--card-2);
  font-size: 11.5px;
}

.mdd-meta dt {
  color: var(--fg-dim);
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
}

.mdd-meta dd {
  margin: 0;
  color: var(--fg-mid);
  overflow-wrap: anywhere;
}

.meta-equal {
  color: var(--fg-dim);
  white-space: pre-wrap;
}

.meta-value {
  display: block;
  padding: 2px 6px;
  border-radius: 3px;
  white-space: pre-wrap;
}

.meta-sign {
  display: inline-block;
  width: 1.4em;
  font-weight: 700;
}

.meta-old {
  background: var(--diff-del-soft);
  color: var(--fg);
}

.meta-new {
  background: var(--diff-add-soft);
  color: var(--fg);
}

.meta-old .meta-emphasis {
  background: var(--diff-del-strong);
}

.meta-new .meta-emphasis {
  background: var(--diff-add-strong);
}

.meta-empty {
  color: var(--fg-dim);
}
</style>
