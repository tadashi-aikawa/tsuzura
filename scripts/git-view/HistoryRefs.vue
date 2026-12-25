<script setup lang="ts">
// parliamentの `HistoryRefs.vue` を写している。TSUZURAで変えた所には `TSUZURA:` のコメントを付ける。
import { computed, ref, watch } from "vue";
import type { CommitGraph } from "./commit-graph";
import { filterGraphRefs, graphBranchList, shortGraphRef as shortRef, type GraphBranchRow } from "./commit-graph-refs";
import GraphRefIcon from "./GraphRefIcon.vue";
import GraphTrackingCounts from "./GraphTrackingCounts.vue";
import PinMark from "./PinMark.vue";

const props = defineProps<{
  graph: CommitGraph; selected: string | null;
  /** TSUZURA: グラフを読んだあとに替わった未コミット変更の件数。worktreeのルートで引く */
  dirtyCounts: ReadonlyMap<string, number>;
  running: string | null;
  feedback: { action: string; label: string } | null;
  pullBranch: string | null;
  /** 名前の絞り込みの語。TSUZURA: タブ直下に重ねたAppKitの入力欄から届く */
  query: string;
  /** 履歴で固定しているブランチのref。その行にピンを出し、薄くなっている理由と外し方を一覧で示す */
  pinned?: string | null;
}>();
const PINNED_TITLE = "固定中: もう一度押すかEscで外す";
/**
 * 行を押したら、そのコミットを選び、そのrefを履歴で固定する。TSUZURA: 選択と固定を1つの知らせで送る。
 * `extend` はShift+クリック。履歴と同じく範囲の端を動かすだけで、固定を替えない
 */
const emit = defineEmits<{
  select: [hash: string, ref: string, extend: boolean]; tab: []; sync: [action: string]; switch: [ref: string];
}>();
function sync(event: MouseEvent, action: string) {
  if (event.isTrusted && !props.running) emit("sync", action);
}
/** TSUZURA: 行のブランチへ切り替える。確認はSwiftが出す */
function switchTo(event: MouseEvent, ref: string) {
  if (event.isTrusted && !props.running) emit("switch", ref);
}
// TSUZURA: 結果を表示している間も次の操作は始められる。
const fetchResult = computed(() => props.feedback?.action === "fetch" ? props.feedback.label : "");
const pullResult = computed(() => props.feedback?.action === "pull" ? props.feedback.label : "");
const pulling = computed(() => props.running === "pull" && props.pullBranch === props.graph.branch);
const mark = (label: string) => label === "変更なし" ? "–" : "✓";
function canSync(row: GraphBranchRow) {
  return row.ref === props.graph.branch && row.hash === props.graph.head &&
    row.branch.upstream?.startsWith("refs/remotes/") &&
    (row.status.label === "最新" || (!row.status.label && (row.status.ahead || row.status.behind)));
}
/** TSUZURA: タブを替えたらSwiftへ知らせる。待っている絞り込み欄のEnterの答えは前のタブの先頭なので、Swiftが捨てる */
function pickTab(tab: (typeof tabs)[number]) {
  if (active.value === tab) return;
  active.value = tab;
  emit("tab");
}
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
function selectAt(event: MouseEvent) {
  const row = event.target instanceof Element ? event.target.closest<HTMLElement>(".ref-choice[data-hash]") : null;
  if (row?.dataset.hash && row.dataset.ref) emit("select", row.dataset.hash, row.dataset.ref, event.shiftKey);
}
/** 欄のEnter。今のタブの先頭の行のhashとref。parliamentの「先頭の行を押す」と同じ行を選び、固定する */
function first() {
  const row = panel.value?.querySelector<HTMLElement>(".ref-choice[data-hash]");
  return row?.dataset.hash && row.dataset.ref ? { hash: row.dataset.hash, ref: row.dataset.ref } : null;
}
defineExpose({ first });
</script>

<template>
  <header class="refs-head">
    <div role="tablist" aria-label="参照の種類">
      <button v-for="(tab, i) in tabs" :key="tab" :id="'ref-tab-' + i" :data-tab="tab" role="tab"
        :aria-selected="active === tab" aria-controls="ref-panel" @click="pickTab(tab)">{{ tab }}<span v-if="filtering" class="hits" :class="{ none: !hits[tab] }">{{ hits[tab] }}</span></button>
    </div>
    <button v-if="graph.hasRemote" class="sync fetch" :disabled="!!running" :aria-busy="running === 'fetch'"
      :aria-label="fetchResult === '変更なし' ? 'fetch 変更なし' : undefined"
      aria-live="polite" @click.stop="sync($event, 'fetch')">
      {{ running === 'fetch' ? 'fetch中…' : fetchResult ? mark(fetchResult) + ' ' + fetchResult : 'fetch' }}
    </button>
  </header>
  <section id="ref-panel" ref="panel" role="tabpanel" :aria-labelledby="'ref-tab-' + tabs.indexOf(active)"
    @click="selectAt($event)">
    <template v-if="active === 'ブランチ'">
      <template v-for="group in groups" :key="group.title">
        <!-- 絞り込み中は畳まず、当たった行を出す。開閉の値には触らない -->
        <h3 v-if="group.title && group.rows.length && filtering">{{ group.title }} {{ group.rows.length }}</h3>
        <button v-else-if="group.title && group.rows.length" class="fold" :aria-expanded="mergedOpen" @click="mergedOpen = !mergedOpen">
          <span aria-hidden="true">{{ mergedOpen ? '⌄' : '›' }}</span> {{ group.title }} {{ group.rows.length }}
        </button>
        <div v-for="row in group.title && !mergedOpen && !filtering ? [] : group.rows" :key="row.ref"
          class="branch-line">
        <button
          class="ref-choice branch-row" :class="{ merged: row.merged, pinned: pinned === row.ref }" :data-hash="row.hash" :data-ref="row.ref"
          :aria-current="selected === row.hash" :aria-pressed="pinned === row.ref">
          <strong :title="pinned === row.ref ? `${row.ref}\n${PINNED_TITLE}` : row.ref"><GraphRefIcon kind="local" /><span>{{ shortRef(row.ref) }}</span><PinMark v-if="pinned === row.ref" /></strong>
          <span v-if="!canSync(row) && (row.status.label || row.status.ahead || row.status.behind)" class="status"
            :class="{ count: row.status.ahead || row.status.behind, latest: row.status.label === '最新' }">
            {{ row.status.label }}{{ row.status.label && (row.status.ahead || row.status.behind) ? ' ' : '' }}<GraphTrackingCounts :ahead="row.status.ahead" :behind="row.status.behind" describe />
          </span>
          <!-- 2行目は追跡先と、このブランチを使っているworktree(ディレクトリ名と変更の件数) -->
          <span v-if="row.branch.upstream || row.worktrees.some(tree => tree.root)" class="meta">
            <span v-if="row.branch.upstream" :title="row.branch.upstream"><GraphRefIcon :kind="row.branch.upstream.startsWith('refs/remotes/') ? 'remote' : 'local'" /> {{ shortRef(row.branch.upstream) }}</span>
            <span v-for="tree in row.worktrees.filter(tree => tree.root)" :key="tree.root" :title="(tree.primary ? '主のworktree · ' : '') + tree.root">{{ tree.root.replace(/\/+$/, '').split('/').pop() }}<template v-if="dirtyCounts.get(tree.root) ?? tree.dirtyCount"> · 変更{{ dirtyCounts.get(tree.root) ?? tree.dirtyCount }}件</template></span>
          </span>
        </button>
        <button v-if="row.ref !== graph.branch" class="sync switch" :disabled="!!running"
          :aria-label="`${shortRef(row.ref)} へ切り替える`" @click.stop="switchTo($event, row.ref)">切り替え</button>
        <div v-if="canSync(row)" class="actions">
          <button v-if="row.status.ahead" class="sync push" :disabled="!!running" :aria-busy="running === 'push'"
            @click.stop="sync($event, 'push')">↑{{ row.status.ahead }} push</button>
          <button class="sync pull" :disabled="!!running" :aria-busy="pulling"
            :aria-label="pullResult === '変更なし' ? 'pull 変更なし' : undefined"
            aria-live="polite" @click.stop="sync($event, 'pull')">
            <span v-if="row.ref === pullBranch && (pulling || pullResult)" class="compact">{{ pullResult || 'pull中…' }}</span>
            <span>{{ row.status.behind ? '↓' + row.status.behind + ' ' : '' }}pull</span>
          </button>
        </div>
        <div v-if="row.ref === pullBranch && (pulling || pullResult)" class="pull-progress"
          role="status" :class="{ complete: pullResult }">
          <div class="art" aria-hidden="true">
            <img src="tsuzura-avatar://loading/0" alt="">
            <i v-if="pulling"></i>
            <img class="sparrow" src="tsuzura-avatar://loading/1" alt="">
            <img src="tsuzura-avatar://loading/2" alt="">
            <i v-if="pullResult">{{ mark(pullResult) }}</i>
          </div>
          <div class="summary">
            <b>{{ pullResult || 'pull中…' }}</b>
            <div v-if="row.branch.upstream && pullResult !== '変更なし'">{{ shortRef(row.branch.upstream) }} → {{ shortRef(row.ref) }}</div>
          </div>
        </div>
        </div>
      </template>
      <!-- 絞り込み中は、元の一覧が空でも語に当たらない旨を先に言う。タブの件数と食い違わせない -->
      <p v-if="filtering && !hits['ブランチ']" class="no-hit">「{{ query.trim() }}」に当たるブランチはありません</p>
      <p v-else-if="!graph.refs.some(r => r.ref.startsWith('refs/heads/'))">ローカルブランチはありません</p>
      <h3 v-if="list.remote.length">リモートのみ{{ filtering ? ` ${list.remote.length}` : "" }}</h3>
      <div v-for="row in list.remote" :key="row.ref" class="branch-line">
        <button class="ref-choice" :class="{ pinned: pinned === row.ref }" :data-hash="row.hash" :data-ref="row.ref"
          :aria-current="selected === row.hash" :aria-pressed="pinned === row.ref">
          <span class="topline"><strong :title="pinned === row.ref ? `${row.ref}\n${PINNED_TITLE}` : row.ref"><GraphRefIcon kind="remote" /><span>{{ shortRef(row.ref) }}</span><PinMark v-if="pinned === row.ref" /></strong></span>
        </button>
        <button class="sync switch" :disabled="!!running"
          :aria-label="`${shortRef(row.ref)} へ切り替える`" @click.stop="switchTo($event, row.ref)">切り替え</button>
      </div>
      <p v-if="graph.remoteRefsTruncated">リモートのみは新しい512件を表示</p>
    </template>
    <template v-else>
      <button v-for="tag in tags" :key="tag.ref" class="ref-choice" :class="{ pinned: pinned === tag.ref }" :data-hash="tag.hash" :data-ref="tag.ref"
        :aria-current="selected === tag.hash" :aria-pressed="pinned === tag.ref">
        <span class="topline"><strong :title="pinned === tag.ref ? `${tag.ref}\n${PINNED_TITLE}` : tag.ref"><GraphRefIcon kind="tag" /><span>{{ shortRef(tag.ref) }}</span><PinMark v-if="pinned === tag.ref" /></strong><code>{{ tag.hash.slice(0, 7) }}</code></span>
      </button>
      <p v-if="graph.tagsUnavailable" role="status">タグを取得できませんでした</p>
      <p v-else-if="filtering && !tags.length" class="no-hit">「{{ query.trim() }}」に当たるタグはありません</p>
      <p v-else-if="!graph.tags.length && !graph.tagsTruncated">コミットを指すタグはありません</p>
      <p v-if="graph.tagsTruncated">新しい512件のタグから、コミットを指すものを表示</p>
    </template>
  </section>
</template>

<style scoped>
/* タブの直下に GitView.refsField を重ねる。スクロールする行には含めない。 */
.refs-head { height: 30px; margin-bottom: 30px; flex: none; display: flex; align-items: stretch; padding-inline: 8px; border-bottom: 1px solid var(--line); }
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
.branch-line { position: relative; }
.branch-line:has(.actions) strong { padding-right: 108px; }
.branch-line:has(.push) strong { padding-right: 150px; }
.actions { position: absolute; top: 4px; right: 10px; display: flex; gap: 5px; }
.sync { font-size: 11px; font-weight: 600; line-height: 18px; padding: 0 7px; border: 1px solid; border-radius: 5px; }
.fetch { margin-left: auto; align-self: center; }
.push, .fetch { color: var(--ahead); }
.pull { color: var(--behind); }
/* TSUZURA: 切り替えは、指した行と固定した行だけに出す。件数は左へ寄せて残す。 */
.switch { position: absolute; top: 4px; right: 10px; color: var(--fg-mid); opacity: 0; }
.branch-line:is(:hover, :focus-within, :has(.pinned)) .switch { opacity: 1; }
.branch-line:is(:hover, :focus-within, :has(.pinned)) .switch:disabled { opacity: .4; }
.branch-line:has(.switch):is(:hover, :focus-within, :has(.pinned)) :is(.branch-row, .topline) { padding-right: 78px; }
.sync:enabled:hover { background: var(--fg); border-color: var(--fg); color: var(--bg); }
.sync:disabled { opacity: .4; cursor: wait; }
.sync[aria-busy=true] { opacity: 1; border-style: dashed; }
.fetch[aria-busy=true] { background: var(--ahead); color: var(--bg); border: 1px solid var(--ahead); }
.fetch[aria-busy=true]::before {
  content: ""; display: inline-block; width: 8px; height: 8px; margin-right: 5px; vertical-align: -1px;
  border: 1.5px solid; border-right-color: transparent; border-radius: 50%; animation: spin .75s linear infinite;
}
@keyframes spin { to { transform: rotate(360deg); } }
/* TSUZURA: 今のブランチ直下に重ねる。他の行の位置と一覧のスクロール位置を保つ。 */
.pull-progress {
  position: absolute; z-index: 1; inset: 100% 0 auto; background: var(--bg);
  /* 見出し・絞り込み欄と現在のブランチの行を除いた高さに収める。 */
  height: clamp(90px, 100vh - 108px, 120px);
  display: flex; align-items: center; justify-content: center; gap: 16px; border-bottom: 1px solid var(--line);
}
.summary { max-width: 210px; color: var(--fg-mid); font-size: 12px; }
.summary div { margin-top: 4px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.summary b { color: var(--fg); font-size: 14px; }
.complete b { color: var(--ahead); }
/* 22pxのマークと雀の間に10px空け、受け取った瞬間も雀の位置を保つ。 */
.art { position: relative; width: 49px; height: 58px; margin-top: 32px; }
.art img { position: absolute; inset: 0; width: 100%; height: 100%; }
.art i { position: absolute; left: 20px; top: -17px; width: 10px; height: 10px; border-radius: 50%; background: var(--behind); }
.complete i {
  top: -32px; left: 14px; width: 22px; height: 22px; color: var(--bg); background: var(--ahead);
  text-align: center; font: 700 16px/22px system-ui; animation: pop .4s ease-out;
}
.pull-progress:not(.complete) i { animation: drop 1.12s infinite; }
.pull-progress:not(.complete) .sparrow { transform-origin: 50% 59%; animation: catch-ball 1.12s infinite; }
@keyframes drop {
  0% { transform: translateY(-4px); opacity: 0; }
  15% { opacity: 1; }
  55%, 100% { transform: translateY(32px); }
}
@keyframes catch-ball {
  0%, 43%, 100% { transform: none; }
  57% { transform: translateY(7px) scaleY(.9); }
  75% { transform: translateY(-2px); }
}
@keyframes pop { from { opacity: 0; transform: scale(.35); } }
@media (prefers-reduced-motion: reduce) {
  .art i, .art .sparrow, .fetch[aria-busy=true]::before { animation: none !important; }
}
.compact { display: none; }
@media (max-height: 215px) {
  .art { transform-origin: center 13px; transform: scale(.8); }
}
/* グラフを低くしたときは、ブランチ名を隠さずボタンの中で知らせる。 */
@media (max-height: 196px) {
  .pull-progress, .compact + span { display: none; }
  .compact { display: inline; }
  .pull[aria-busy=true] { background: var(--behind); color: var(--bg); border: 1px solid var(--behind); }
  .pull:enabled:has(.compact):not(:hover) { color: var(--ahead); }
}
.branch-row { display: grid; grid-template: 20px auto / minmax(0, 1fr) auto; align-items: center; padding-block: 4px; box-shadow: inset 0 -1px var(--line); }
.branch-row strong { grid-area: 1 / 1; }
.branch-row .status { grid-area: 1 / 2; margin-left: 8px; }
.ref-choice:hover { background: var(--card-2); }
.topline { display: flex; align-items: baseline; gap: 8px; }
strong > span, .meta { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
strong { min-width: 0; display: flex; align-items: center; gap: 4px; font: 12px ui-monospace, SFMono-Regular, Menlo, monospace; }
.graph-ref-icon { color: var(--fg-mid); }
.meta .graph-ref-icon { vertical-align: -0.125em; }
.meta span + span::before { content: " · "; }
.status, code { margin-left: auto; flex: none; font-size: 11px; }
.status, code, .meta, h3, p, .merged { color: var(--fg-mid); }
.status.count { color: var(--fg); font-weight: 600; font-variant-numeric: tabular-nums; }
.status.latest { color: var(--fg-dim); }
.meta { grid-area: 2 / 1 / 3 / -1; font-size: 11px; line-height: 14px; }
.ref-choice[aria-current=true] { background: var(--card-2); }
/* 固定中の行。選択の塗りとは別に、内側の枠とピンで示す。履歴が薄くなっている理由をここで言う */
.ref-choice.pinned { outline: 1px solid var(--fg-mid); outline-offset: -1px; border-radius: 6px; }
.pin-mark { flex: none; color: var(--fg); }
.ref-choice[aria-current=true] strong { font-weight: bold; text-decoration: underline; text-underline-offset: 3px; }
h3, p { margin: 8px 10px 4px; font-size: 11px; }
</style>
