<script setup lang="ts">
// parliamentの `HistoryRefs.vue` を写している。TSUZURAで変えた所には `TSUZURA:` のコメントを付ける。
import { computed, ref, watch } from "vue";
import type { CommitGraph } from "./commit-graph";
import { filterGraphRefs, graphBranchList, shortGraphRef as shortRef } from "./commit-graph-refs";
import GraphRefIcon from "./GraphRefIcon.vue";
import GraphTrackingCounts from "./GraphTrackingCounts.vue";

const props = defineProps<{
  graph: CommitGraph; selected: string | null;
  /** 名前の絞り込みの語。TSUZURA: 欄はページに置かず、Swiftのステータス行の上の欄(`f`)から届く */
  query: string;
}>();
const emit = defineEmits<{ select: [hash: string] }>();
const filtering = computed(() => !!props.query.trim());
const list = computed(() => {
  const all = graphBranchList(props.graph);
  return { local: filterGraphRefs(all.local, props.query), merged: filterGraphRefs(all.merged, props.query), remote: filterGraphRefs(all.remote, props.query) };
});
const tags = computed(() => filterGraphRefs(props.graph.tags, props.query));
const groups = computed(() => [{ title: "", rows: list.value.local }, { title: "取り込み済み", rows: list.value.merged }]);
const tabs = ["ブランチ", "タグ"] as const;
const active = ref<(typeof tabs)[number]>("ブランチ");
// TSUZURA: 「取り込み済み」の開閉は保存しない。ページを開いている間だけ保つ
const mergedOpen = ref(false);
const hits = computed(() => ({
  ブランチ: list.value.local.length + list.value.merged.length + list.value.remote.length,
  タグ: tags.value.length,
}));
// 絞り込むたびに一覧の先頭へ戻す。当たった行が上に出る
const panel = ref<HTMLElement>();
watch(() => props.query, () => panel.value?.scrollTo({ top: 0 }));
// 行ごとに聞き手を付けず、パネル1か所で拾う
function selectAt(target: EventTarget | null) {
  const hash = target instanceof Element ? target.closest<HTMLElement>(".ref-choice[data-hash]")?.dataset.hash : undefined;
  if (hash) emit("select", hash);
}
/** 欄のEnter。今のタブの先頭の行のhash。parliamentの「先頭の行を押す」と同じ行を選ぶ */
function first() {
  return panel.value?.querySelector<HTMLElement>(".ref-choice[data-hash]")?.dataset.hash ?? null;
}
defineExpose({ first });
</script>

<template>
  <header class="refs-head">
    <div role="tablist" aria-label="参照の種類">
      <button v-for="(tab, i) in tabs" :key="tab" :id="'ref-tab-' + i" :data-tab="tab" role="tab"
        :aria-selected="active === tab" aria-controls="ref-panel" @click="active = tab">{{ tab }}<span v-if="filtering" class="hits" :class="{ none: !hits[tab] }">{{ hits[tab] }}</span></button>
    </div>
  </header>
  <section id="ref-panel" ref="panel" role="tabpanel" :aria-labelledby="'ref-tab-' + tabs.indexOf(active)"
    @click="selectAt($event.target)">
    <template v-if="active === 'ブランチ'">
      <template v-for="group in groups" :key="group.title">
        <!-- 絞り込み中は畳まず、当たった行を出す。開閉の値には触らない -->
        <h3 v-if="group.title && group.rows.length && filtering">{{ group.title }} {{ group.rows.length }}</h3>
        <button v-else-if="group.title && group.rows.length" class="fold" :aria-expanded="mergedOpen" @click="mergedOpen = !mergedOpen">
          <span aria-hidden="true">{{ mergedOpen ? '⌄' : '›' }}</span> {{ group.title }} {{ group.rows.length }}
        </button>
        <button v-for="row in group.title && !mergedOpen && !filtering ? [] : group.rows" :key="row.ref"
          class="ref-choice branch-row" :class="{ merged: row.merged }" :data-hash="row.hash" :aria-current="selected === row.hash">
          <strong :title="row.ref"><GraphRefIcon kind="local" /><span>{{ shortRef(row.ref) }}</span></strong>
          <!-- TSUZURA: pushとpullのボタンは無い。先行と遅れも状態の欄に件数で出す -->
          <span v-if="row.status.label || row.status.ahead || row.status.behind" class="status"
            :class="{ count: row.status.ahead || row.status.behind, latest: row.status.label === '最新' }">
            {{ row.status.label }}{{ row.status.label && (row.status.ahead || row.status.behind) ? ' ' : '' }}<GraphTrackingCounts :ahead="row.status.ahead" :behind="row.status.behind" describe />
          </span>
          <span v-if="row.branch.upstream" class="meta" :title="row.branch.upstream">
            <GraphRefIcon :kind="row.branch.upstream.startsWith('refs/remotes/') ? 'remote' : 'local'" /> {{ shortRef(row.branch.upstream) }}
          </span>
        </button>
      </template>
      <!-- 絞り込み中は、元の一覧が空でも語に当たらない旨を先に言う。タブの件数と食い違わせない -->
      <p v-if="filtering && !hits['ブランチ']" class="no-hit">「{{ query.trim() }}」に当たるブランチはありません</p>
      <p v-else-if="!graph.refs.some(r => r.ref.startsWith('refs/heads/'))">ローカルブランチはありません</p>
      <h3 v-if="list.remote.length">リモートのみ{{ filtering ? ` ${list.remote.length}` : "" }}</h3>
      <button v-for="row in list.remote" :key="row.ref" class="ref-choice" :data-hash="row.hash" :aria-current="selected === row.hash">
        <span class="topline"><strong :title="row.ref"><GraphRefIcon kind="remote" /><span>{{ shortRef(row.ref) }}</span></strong></span>
      </button>
      <p v-if="graph.remoteRefsTruncated">リモートのみは新しい512件を表示</p>
    </template>
    <template v-else>
      <button v-for="tag in tags" :key="tag.ref" class="ref-choice" :data-hash="tag.hash" :aria-current="selected === tag.hash">
        <span class="topline"><strong :title="tag.ref"><GraphRefIcon kind="tag" /><span>{{ shortRef(tag.ref) }}</span></strong><code>{{ tag.hash.slice(0, 7) }}</code></span>
      </button>
      <p v-if="graph.tagsUnavailable" role="status">タグを取得できませんでした</p>
      <p v-else-if="filtering && !tags.length" class="no-hit">「{{ query.trim() }}」に当たるタグはありません</p>
      <p v-else-if="!graph.tags.length && !graph.tagsTruncated">コミットを指すタグはありません</p>
      <p v-if="graph.tagsTruncated">新しい512件のタグから、コミットを指すものを表示</p>
    </template>
  </section>
</template>

<style scoped>
.refs-head { height: 30px; flex: none; display: flex; align-items: stretch; padding-inline: 8px; border-bottom: 1px solid var(--line); }
[role=tablist] { display: flex; gap: 8px; }
button { cursor: pointer; background: transparent; color: inherit; border: 0; font: inherit; }
[role=tab] { padding-inline: 5px; color: var(--fg-mid); font-size: 12px; border-bottom: 2px solid transparent; }
[role=tab][aria-selected=true] { color: var(--fg); font-weight: bold; border-color: currentColor; }
/* 絞り込み中の当たりの件数。主役はタブの名前なので、太字にせず沈める */
[role=tab] .hits { margin-left: 4px; font-size: 11px; font-weight: normal; color: var(--fg-mid); font-variant-numeric: tabular-nums; }
[role=tab] .hits.none { color: var(--fg-dim); }
.no-hit { overflow-wrap: anywhere; }
section { flex: 1; min-height: 0; overflow: auto; padding-block: 3px; }
.fold { display: block; text-align: left; margin: 6px 10px 2px; padding: 2px 0; color: var(--fg-mid); font-size: 11px; font-weight: 600; }
.ref-choice { display: block; width: 100%; min-width: 0; padding: 5px 10px; text-align: left; color: var(--fg); }
/* TSUZURA: 行の中にボタンが無いので、行そのものを1つのボタンにする */
.branch-row { display: grid; grid-template: 20px auto / minmax(0, 1fr) auto; align-items: center; padding-block: 4px; box-shadow: inset 0 -1px var(--line); }
.branch-row strong { grid-area: 1 / 1; }
.branch-row .status { grid-area: 1 / 2; margin-left: 8px; }
.ref-choice:hover { background: var(--card-2); }
.topline { display: flex; align-items: baseline; gap: 8px; }
strong > span, .meta { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
strong { min-width: 0; display: flex; align-items: center; gap: 4px; font: 12px ui-monospace, SFMono-Regular, Menlo, monospace; }
.graph-ref-icon { color: var(--fg-mid); }
.meta .graph-ref-icon { vertical-align: -0.125em; }
.status, code { margin-left: auto; flex: none; font-size: 11px; }
.status, code, .meta, h3, p, .merged { color: var(--fg-mid); }
.status.count { color: var(--fg); font-weight: 600; font-variant-numeric: tabular-nums; }
.status.latest { color: var(--fg-dim); }
.meta { grid-area: 2 / 1 / 3 / -1; font-size: 11px; line-height: 14px; }
.ref-choice[aria-current=true] { background: var(--card-2); }
.ref-choice[aria-current=true] strong { font-weight: bold; text-decoration: underline; text-underline-offset: 3px; }
h3, p { margin: 8px 10px 4px; font-size: 11px; }
</style>
