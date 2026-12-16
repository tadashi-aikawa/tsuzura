<script setup lang="ts">
import { computed } from "vue";
import { commitGraphLanes, graphDevelopBranch, graphTrunkCommits, type CommitGraph } from "./commit-graph";
import { graphRefLabels, shortGraphRef as shortRef } from "./commit-graph-refs";
import CommitRefLabels from "./CommitRefLabels.vue";
import GraphRefIcon from "./GraphRefIcon.vue";
import HistoryLane from "./HistoryLane.vue";

const props = defineProps<{
  graph: CommitGraph; rootName: string;
  /** 絞り込みで当たったコミットのhash。絞り込んでいなければ null。照合はCoreの `GitCommitFilter` が行う */
  filter?: ReadonlySet<string> | null;
}>();
// 絞り込み中は当たらない行を隠し、当たった行の丸だけを元のレーンに残す(parliamentの `dotOnly`)。
// 行の添字はSwiftの選択と1対1なので、隠す行も要素は残し、v-show で隠す。
// 手で足した aria-current と範囲の class を、Vueの class の差し替えで消さないためでもある
const filtering = computed(() => !!props.filter);
const shownCount = computed(() => props.filter ? props.graph.commits.filter(c => props.filter!.has(c.hash)).length : 0);
const unsearched = computed(() => (props.graph.hasMore ? `${props.graph.commits.length.toLocaleString()}件より古いコミットは未検索` : null));
/* `extend` はShift+クリック。範囲の端を動かすかはCoreが決める */
defineEmits<{ select: [index: number, extend: boolean] }>();
const commits = computed(() => props.graph.commits);
const heads = computed(() => props.graph.dirtyCount === 0 ? [] : [props.graph.head ?? null]);
const tipOf = (ref?: string | null) => props.graph.refs.find(r => r.ref === ref)?.hash ?? null;
const treeIndex = (ref?: string | null) => ref && ref === props.graph.branch && heads.value.length ? 0 : -1;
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
    refs: labels,
    mark: [tracked.length ? `未push: ${tracked.join(", ")}` : "", ...inferred].filter(Boolean).join("\n"),
    unpushed: rowMarks.length > 0,
    splitBelow: i === commitRows.value.length - 1 && props.graph.hasMore,
  };
}));
</script>

<template>
  <div class="history-list" :style="{ '--lane-width': width + 'px' }">
    <button v-if="heads.length" v-show="!filtering" class="history-row worktree" @click="$emit('select', 0, $event.shiftKey)">
      <HistoryLane worktree :row="lanes[0]" :trunk="trunk" :trunk-commits="trunkCommits" />
      <span class="summary">未コミット変更 {{ graph.dirtyCount == null ? '未計測' : graph.dirtyCount + '件' }}
        <span class="tree-name"><GraphRefIcon :kind="graph.branch ? 'local' : 'directory'" /><span>{{ graph.branch ? shortRef(graph.branch) : rootName }}</span></span>
      </span>
    </button>
    <button v-for="row in rows" :key="row.base.commit.hash" v-show="!filter || filter.has(row.base.commit.hash)"
      class="history-row" :data-hash="row.base.commit.hash"
        :title="[row.base.commit.subject, row.refs.flatMap(r => [r.name, r.upstream?.fullName]).filter(Boolean).join(', '), row.mark, row.base.commit.author, row.base.commit.at, row.base.commit.hash].filter(Boolean).join('\n')"
      @click="$emit('select', row.index, $event.shiftKey)">
        <code>{{ row.base.commit.hash.slice(0, 7) }}</code>
        <time :datetime="row.base.commit.at">{{ row.base.at }}</time>
        <span class="author-name" :title="row.base.commit.author">{{ row.base.commit.author }}</span>
        <HistoryLane :row="row.base.lane" :above="row.base.above" :unpushed="row.unpushed" :trunk="trunk"
        :trunk-commits="trunkCommits" :split-below="row.splitBelow && !filtering" :dot-only="filtering" />
      <span class="summary">
        <CommitRefLabels v-if="row.refs.length" :labels="row.refs" />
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
      <HistoryLane v-if="lastLane" continuation :row="lastLane" :trunk="trunk" :trunk-commits="trunkCommits" />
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
.history-row:is([aria-current=true]:not(.range-base), .range-row) :is(time, code, .author-name, .tree-name) { color: inherit; }
.author-name { overflow: hidden; text-overflow: ellipsis; }
.author-name { color: var(--fg-mid); font-size: 12px; }
.summary { overflow-x: auto; scrollbar-width: none; flex: 1; min-width: 0; display: flex; align-items: center; gap: 5px; }
.subject { min-width: 0; overflow: hidden; text-overflow: ellipsis; }
.summary :deep(.ref-list) { max-width: 62%; overflow-x: auto; scrollbar-width: none; }
time, code { color: var(--fg-mid); font-size: 11px; }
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
