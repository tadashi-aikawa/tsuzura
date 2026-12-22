<script setup lang="ts">
import { computed } from "vue";
import {
  commitGraphLanes, graphDefaultWorktreeIndex, graphDevelopBranch, graphTrunkCommits, graphWorktreeName, graphWorktreeRows,
  type CommitGraph, type GraphFaces,
} from "./commit-graph";
import { graphRefLabels, shortGraphRef as shortRef } from "./commit-graph-refs";
import { graphFocusView, type GraphFocus } from "./commit-graph-focus";
import CommitRefLabels from "./CommitRefLabels.vue";
import GraphRefIcon from "./GraphRefIcon.vue";
import HistoryLane from "./HistoryLane.vue";
import PinMark from "./PinMark.vue";

const props = defineProps<{
  graph: CommitGraph; rootName: string;
  /** グラフを読んだあとに替わった未コミット変更の件数。worktreeのルートで引く */
  dirtyCounts: ReadonlyMap<string, number>;
  /** 絞り込みで当たったコミットのhash。絞り込んでいなければ null。照合はCoreの `GitCommitFilter` が行う */
  filter?: ReadonlySet<string> | null;
  /** 固定しているブランチかコミット。関わる行と線を濃く残し、ほかを薄くする。値はSwiftが持つ */
  focus?: GraphFocus | null;
  /** 作者の画像。値はSwiftが持ち、読めるたびに送り直す */
  faces: GraphFaces;
}>();
const dirtyLabel = (tree: { root: string; dirtyCount?: number }) => {
  const count = props.dirtyCounts.get(tree.root) ?? tree.dirtyCount;
  return count == null ? "未計測" : count + "件";
};
// 画像の無い作者は名前の1文字目を丸で囲む(parliamentと同じ)。
const faceURL = (face?: number) => (face == null ? undefined : props.faces.urls[face]);
const initial = (author: string) => Array.from(author)[0] ?? "";
const PINNED_TITLE = "固定中: もう一度押すかEscで外す";
// 絞り込み中は当たらない行を隠し、当たった行の丸だけを元のレーンに残す(parliamentの `dotOnly`)。
// 行の添字はSwiftの選択と1対1なので、隠す行も要素は残し、v-show で隠す。
// 手で足した aria-current と範囲の class を、Vueの class の差し替えで消さないためでもある
const filtering = computed(() => !!props.filter);
const shownCount = computed(() => props.filter ? props.graph.commits.filter(c => props.filter!.has(c.hash)).length : 0);
const unsearched = computed(() => (props.graph.hasMore ? `${props.graph.commits.length.toLocaleString()}件より古いコミットは未検索` : null));
/* `extend` はShift+クリック。範囲の端を動かすかはCoreが決める。
   `pin` はラベルか丸を押したときの固定の対象。選択と固定を1つの知らせで送る */
const emit = defineEmits<{ select: [index: number, extend: boolean, pin: GraphFocus | null] }>();
const commits = computed(() => props.graph.commits);
// 未コミット変更の行。worktreeごとに1行で、並びはCoreが決める(parliamentの `graphWorktreeRows`)。
const trees = computed(() => graphWorktreeRows(props.graph));
const heads = computed(() => trees.value.map(tree => tree.head ?? null));
const tipOf = (ref?: string | null) => props.graph.refs.find(r => r.ref === ref)?.hash ?? null;
const treeIndex = (ref?: string | null) => graphDefaultWorktreeIndex(trees.value, ref);
const developBranch = computed(() => graphDevelopBranch(props.graph));
const lanes = computed(() => commitGraphLanes(commits.value, heads.value,
  tipOf(props.graph.defaultBranch), treeIndex(props.graph.defaultBranch),
  tipOf(developBranch.value), treeIndex(developBranch.value)));
// 幹(既定ブランチ、無ければdevelop)の先端が取得範囲にあれば、左端のレーンは幹として予約される(`commitGraphLanes`)
const trunk = computed(() => lanes.value.some(row => row.trunk && row.lane === 0));
// 幹に載るコミット(範囲外の幹の親を含む)。親の丸が幹に載るマージの線を幹の色で描く
const trunkCommits = computed(() => graphTrunkCommits(commits.value, lanes.value, heads.value.length));
const lastLane = computed(() => lanes.value.at(-1));
const width = computed(() => {
  let last = 0;
  for (const row of lanes.value) {
    last = Math.max(last, row.lane);
    for (const edge of row.edges) last = Math.max(last, edge.from, edge.to);
  }
  return 25 + last * 15;
});
// 固定したブランチ・コミットに関わる行と線。ほかを薄くする。固定していなければnull
const focusView = computed(() => graphFocusView(commits.value, lanes.value, heads.value.length, props.focus ?? null,
  [...props.graph.refs, ...props.graph.tags], [props.graph.defaultBranch ?? null, developBranch.value]));
/** 行ごとの薄くするかの印。`v-memo` のキーにして、固定を替えたときに変わった行だけ描き直す(parliamentと同じ) */
function focusOf(index: number, hash: string | null) {
  const view = focusView.value;
  if (!view) return { key: "", faded: false, lit: undefined, aboveLit: undefined };
  const lit = view.edges[index];
  const aboveLit = view.edges[index - 1];
  const faded = hash === null || !view.commits.has(hash);
  return { key: `${+faded}|${lit?.map(Number).join("")}|${aboveLit?.map(Number).join("")}`, faded, lit, aboveLit };
}
const worktreeFocus = computed(() => trees.value.map((_, i) => focusOf(i, null)));
// 行の組み立て(`rows`)から分ける。固定を替えても `rows` を作り直さず、行の覚えを保つ。
const commitFocus = computed(() => commits.value.map((c, i) => focusOf(i + heads.value.length, c.hash)));
const lastFocus = computed(() => focusView.value?.edges.at(-1));
const pinnedRef = computed(() => props.focus?.kind === "branch" ? props.focus.ref : null);
const pinnedCommit = computed(() => props.focus?.kind === "commit" ? props.focus.hash : null);
function focusAt(target: EventTarget | null): GraphFocus | null {
  if (!(target instanceof Element)) return null;
  const ref = target.closest<HTMLElement>("[data-focus-ref]")?.dataset.focusRef;
  if (ref) return { kind: "branch", ref };
  const hash = target.closest(".hit") && target.closest<HTMLElement>("[data-hash]")?.dataset.hash;
  return hash ? { kind: "commit", hash } : null;
}
// ラベルと丸のクリックは、行の選択に加えて、押したブランチかコミットを固定する。
// Shift+クリックは範囲の選択なので固定しない
function clickRow(event: MouseEvent, index: number) {
  emit("select", index, event.shiftKey, event.shiftKey ? null : focusAt(event.target));
}
const refs = computed(() => graphRefLabels(props.graph));
const marks = computed(() => {
  const byCommit = new Map<number, CommitGraph["unpushed"]>();
  for (const mark of props.graph.unpushed) {
    for (const i of mark.commitIndices) {
      if (!byCommit.has(i)) byCommit.set(i, []);
      byCommit.get(i)!.push(mark);
    }
  }
  return byCommit;
});

function commitTime(at: string) {
  const time = new Date(at);
  const pad = (n: number) => String(n).padStart(2, "0");
  const year = time.getFullYear() === new Date().getFullYear() ? "" : time.getFullYear() + "-";
  return year + pad(time.getMonth() + 1) + "-" + pad(time.getDate()) + " " + pad(time.getHours()) + ":" + pad(time.getMinutes());
}
const commitRows = computed(() => commits.value.map((commit, i) => {
  const index = i + heads.value.length;
  return { commit, at: commitTime(commit.at), lane: lanes.value[index], above: lanes.value[index - 1]?.edges };
}));
const rows = computed(() => commitRows.value.map((base, i) => {
  const labels = refs.value.get(base.commit.hash) ?? [];
  const rowMarks = marks.value.get(i) ?? [];
  const tracked = rowMarks.filter(mark => mark.kind === "tracked").map(mark => mark.name);
  const inferred = rowMarks.filter(mark => mark.kind !== "tracked")
    .map(mark => `${mark.kind === "detached" ? "detached HEAD" : "追跡先なし"}: 手元の知るリモートに無いコミット(${mark.name})`);
  return {
    base,
    index: i + heads.value.length,
    order: i,
    refs: labels,
    mark: [tracked.length ? `未push: ${tracked.join(", ")}` : "", ...inferred].filter(Boolean).join("\n"),
    unpushed: rowMarks.length > 0,
    splitBelow: i === commitRows.value.length - 1 && props.graph.hasMore,
  };
}));
</script>

<template>
  <div class="history-list" :class="{ 'with-faces': faces.enabled }" :style="{ '--lane-width': width + 'px' }">
    <!-- 薄くするかは属性で示す。class を動かすと、Vueが graph.js の手で足した範囲の class まで消す -->
    <!-- worktreeごとの未コミット変更。名前はブランチ、detached HEADならworktreeのディレクトリ名(parliamentと同じ) -->
    <button v-for="(tree, i) in trees" :key="'worktree:' + tree.root" v-show="!filtering" class="history-row worktree"
      :data-faded="worktreeFocus[i].faded || undefined" :title="tree.root || undefined"
      @click="emit('select', i, $event.shiftKey, null)">
      <HistoryLane worktree :row="lanes[i]" :above="lanes[i - 1]?.edges" :trunk="trunk" :trunk-commits="trunkCommits"
        :lit="worktreeFocus[i].lit" :above-lit="worktreeFocus[i].aboveLit" :faded="worktreeFocus[i].faded" />
      <span class="summary">未コミット変更 {{ dirtyLabel(tree) }}
        <span class="tree-name"><GraphRefIcon :kind="tree.branch ? 'local' : 'directory'" /><span>{{ tree.branch ? shortRef(tree.branch) : graphWorktreeName(tree, rootName) }}</span></span>
      </span>
    </button>
    <!-- 行の覚え。テンプレートが行で読む値をすべてキーに入れる。範囲と選択の印は graph.js が手で付けるので入れない -->
    <button v-for="row in rows" :key="row.base.commit.hash" v-show="!filter || filter.has(row.base.commit.hash)"
      v-memo="[row, trunk, trunkCommits, filtering, !filter || filter.has(row.base.commit.hash), commitFocus[row.order].key,
        pinnedCommit === row.base.commit.hash, row.refs.length ? pinnedRef : null, faces.enabled, faceURL(row.base.commit.face)]"
      class="history-row" :data-hash="row.base.commit.hash" :data-faded="commitFocus[row.order].faded || undefined"
        :title="[row.base.commit.subject, row.refs.flatMap(r => [r.name, r.upstream?.fullName]).filter(Boolean).join(', '), row.mark, row.base.commit.author, row.base.commit.at, row.base.commit.hash].filter(Boolean).join('\n')"
      @click="clickRow($event, row.index)">
        <code>{{ row.base.commit.hash.slice(0, 7) }}</code>
        <time :datetime="row.base.commit.at">{{ row.base.at }}</time>
        <template v-if="faces.enabled">
          <img v-if="faceURL(row.base.commit.face)" class="face" :src="faceURL(row.base.commit.face)" alt="" />
          <span v-else class="face author" aria-hidden="true">{{ initial(row.base.commit.author) }}</span>
        </template>
        <span class="author-name" :title="row.base.commit.author">{{ row.base.commit.author }}</span>
        <HistoryLane :row="row.base.lane" :above="row.base.above" :unpushed="row.unpushed" :trunk="trunk"
        :trunk-commits="trunkCommits" :split-below="row.splitBelow && !filtering" :dot-only="filtering"
        :lit="commitFocus[row.order].lit" :above-lit="commitFocus[row.order].aboveLit" :faded="commitFocus[row.order].faded" />
      <span class="summary">
        <span v-if="pinnedCommit === row.base.commit.hash" class="pinned" :title="PINNED_TITLE"><PinMark /></span>
        <CommitRefLabels v-if="row.refs.length" :labels="row.refs" :pinned="pinnedRef" />
        <span class="subject">{{ row.base.commit.subject }}</span>
      </span>
    </button>
    <p v-if="!rows.length && !heads.length" class="empty">コミットはまだありません</p>
    <!-- 絞り込み中は「さらに履歴があります」の代わりに、探した範囲を言う。読み足しは無い(取得はいつも上限の2,000件) -->
    <div v-if="filtering && rows.length && !shownCount" class="filter-none" role="status">
      <p>{{ graph.hasMore ? `読み込んだ${graph.commits.length.toLocaleString()}件に一致なし` : '一致なし' }}</p>
    </div>
    <div v-else-if="filtering && unsearched" class="filter-end">{{ unsearched }}</div>
    <div v-if="graph.hasMore && !filtering" class="history-end">
      <HistoryLane v-if="lastLane" continuation :row="lastLane" :trunk="trunk" :trunk-commits="trunkCommits" :lit="lastFocus" />
      <span>さらに履歴があります（表示上限2,000件）</span>
    </div>
  </div>
</template>

<style scoped>
.history-list { container-type: inline-size; min-height: 0; overflow: auto; padding-block: 6px; flex: 1; }
.history-row, .history-end {
  --visible-lanes: min(var(--lane-width), 30cqw);
  display: grid; align-items: center; gap: 7px; white-space: nowrap;
  grid-template-columns: 52px 108px 18px 100px var(--visible-lanes) minmax(120px, 1fr) auto;
  width: calc(100% - 6px); min-width: calc(470px + var(--visible-lanes)); box-sizing: border-box; padding-inline: 10px 6px;
  text-align: left; color: var(--fg);
}
.history-row {
  height: 28px; background-color: transparent; border: 0;
  border-radius: 0 5px 5px 0; font: inherit; font-size: 13px; cursor: pointer;
}
.history-row:hover { background-color: var(--card-2); --lane-background: var(--card-2); }
/* 範囲の比較元。差分に含まれないので反転せず、枠だけで示す(parliamentの `.range-base`) */
.history-row.range-base { box-shadow: inset 0 0 0 1px var(--fg-mid); }
/* 範囲の差分に含まれる行は1件の選択と同じ反転色。比較元は今いる行でも反転しない */
.history-row:is([aria-current=true]:not(.range-base), .range-row) {
  --tracking-ahead: var(--ahead-ink); --tracking-behind: var(--behind-ink);
  --ref-fill-ahead: var(--ahead); --ref-fill-behind: var(--behind);
}
.history-row:is([aria-current=true]:not(.range-base), .range-row) :is(time, code, .author, .author-name, .tree-name) { color: inherit; }
/* 固定したブランチ・コミットに関わらない行。文字を薄くし、線と丸は HistoryLane が薄くする */
.history-row[data-faded] > :not(.lane-cell) { opacity: .35; }
.pinned { flex: none; display: inline-flex; }
.author-name { overflow: hidden; text-overflow: ellipsis; }
.author-name { color: var(--fg-mid); font-size: 12px; }
.summary { overflow-x: auto; scrollbar-width: none; flex: 1; min-width: 0; display: flex; align-items: center; gap: 5px; }
.subject { min-width: 0; overflow: hidden; text-overflow: ellipsis; }
.summary :deep(.ref-list) { max-width: 62%; overflow-x: auto; scrollbar-width: none; }
.face { flex: none; width: 18px; height: 18px; object-fit: cover; border-radius: 50%; }
.author { display: grid; place-items: center; border: 1px solid currentColor; line-height: 1; overflow: hidden; }
time, code, .author { color: var(--fg-mid); font-size: 11px; }
time, code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; }
/* 何の名前かをアイコンで言う。ブランチ一覧と同じ記号で、ブランチならgit-branch、detached HEADならディレクトリ */
.tree-name { display: inline-flex; align-items: center; gap: 3px; min-width: 0; color: var(--fg-mid); }
.tree-name > span { overflow: hidden; text-overflow: ellipsis; }
.history-end { font-size: 12px; }
.history-end > :last-child { grid-column: 6; justify-self: start; }
.empty { margin: 8px 12px; font-size: 12px; }
.filter-end { height: 28px; display: flex; align-items: center; justify-content: center; font-size: 12px; color: var(--fg-mid); }
.filter-none { margin: 18px 12px; display: flex; justify-content: center; font-size: 12px; color: var(--fg-mid); }
.filter-none p { margin: 0; }
</style>
