import { computed, createApp, h, nextTick, ref, shallowRef, vShow, withDirectives } from "vue";
import CommitHistory from "./CommitHistory.vue";
import HistoryRefs from "./HistoryRefs.vue";

const graph = shallowRef();
// グラフを読んだあとに替わった、worktreeのルートごとの未コミット変更の件数。graph を差し替えると、
// 件数だけの更新でも2,000行のレーンを組み直すので分けて持つ。
const dirtyCounts = shallowRef(new Map());
// 絞り込みで当たったコミットのhash。絞り込んでいなければ null。照合はCoreが行い、ここでは描くだけ。
const filter = shallowRef(null);
// 選んだ行のコミット。ブランチとタグの一覧で、そのコミットを指す行を示す。
const selectedHash = shallowRef(null);
// ブランチとタグの一覧の名前の絞り込みの語と、`b` で隠したか。固定したブランチかコミット(`GraphFocus`)。
// どれもSwiftが持ち、ここは描くだけ。
const refsQuery = shallowRef("");
const refsHidden = shallowRef(false);
const pin = shallowRef(null);
// 作者の画像。読めた画像はSwiftが `tsuzura-avatar:` のURLで渡す。設定が無ければ列ごと出さない。
const faces = shallowRef({ enabled: false, urls: {} });
// parliamentの `HistoryRefSplit` と同じく、幅が足りないときは一覧を出さない。
const REFS_MIN_PAGE = 1080;
const pageWidth = shallowRef(window.innerWidth);
window.addEventListener("resize", () => { pageWidth.value = window.innerWidth; });
const refsList = ref();
const running = ref(null);
const feedback = shallowRef(null);
const pullBranch = ref(null);
let clearFeedback;
let version;
let rootName;

const refsShown = computed(() => !refsHidden.value && pageWidth.value >= REFS_MIN_PAGE);
// 聞き手は描くたびに作らない。選んだ行が替わって外枠を描き直すとき、関数が新しいと2,000行の履歴まで描き直す。
// 固定はSwiftが付け外しを決めて送り返す。押したものだけを知らせる。
const selectRow = (index, extend, focus) =>
  window.webkit.messageHandlers.selectCommit.postMessage({ version, index, extend, pin: focus });
const selectRef = (hash, ref, extend) => window.webkit.messageHandlers.selectCommit.postMessage(
  extend ? { version, hash, extend } : { version, hash, pin: { kind: "branch", ref } });
const pickRefsTab = () => window.webkit.messageHandlers.selectCommit.postMessage({ version, refsTab: true });
const sync = action => window.webkit.messageHandlers.selectCommit.postMessage({ version, sync: action });
const switchTo = ref => window.webkit.messageHandlers.selectCommit.postMessage({ version, switchTo: ref });

createApp({
  render: () => graph.value && h("div", { class: ["history-columns", { divided: refsShown.value }] }, [
    h(CommitHistory, { graph: graph.value, dirtyCounts: dirtyCounts.value, rootName, filter: filter.value, focus: pin.value, faces: faces.value, onSelect: selectRow }),
    // 隠しても部品は残す。タブの選択と「取り込み済み」の開閉を、出し直したときに保つ(parliamentの `HistoryRefSplit` と同じ)。
    withDirectives(h("aside", { id: "history-refs", "aria-label": "ブランチとタグ" }, [
      h(HistoryRefs, {
        ref: refsList, graph: graph.value, dirtyCounts: dirtyCounts.value, selected: selectedHash.value, query: refsQuery.value,
        running: running.value, feedback: feedback.value, pullBranch: pullBranch.value, onSync: sync, onSwitch: switchTo,
        pinned: pin.value?.kind === "branch" ? pin.value.ref : null, onSelect: selectRef, onTab: pickRefsTab,
      }),
    ]), [[vShow, refsShown.value]]),
  ]),
}).mount(document.body);

// 範囲の印を付けた行。次の select で外す。
let marked = [];

function unmark() {
  for (const row of marked) {
    row.classList.remove("range-row", "range-base");
    if (row.dataset.title !== undefined) {
      row.title = row.dataset.title;
      delete row.dataset.title;
    }
  }
  marked = [];
}

// 行のツールチップの先頭に、範囲での役目を足す(parliamentの rangeLabel と同じ字)。
function label(row, text) {
  row.dataset.title ??= row.title;
  row.title = text + "\n" + row.dataset.title;
}

// 選択と範囲はCoreが確定する。長押しで毎回2,000行の仮想DOMを比べず、該当する行の属性だけを変える。
// range は差分に含まれる行(反転する)・終点・下の行の添字と、下の行の変更を含むか。範囲でなければ null。
function select(index, range = null) {
  const list = document.querySelector(".history-list");
  list.querySelector("[aria-current]")?.removeAttribute("aria-current");
  unmark();
  if (range) {
    for (const i of range.rows) {
      const row = list.children[i];
      if (!row?.classList.contains("history-row")) continue;
      row.classList.add("range-row");
      marked.push(row);
    }
    const to = list.children[range.to];
    const start = list.children[range.start];
    if (to?.classList.contains("history-row")) {
      label(to, "終点");
      if (!marked.includes(to)) marked.push(to);
    }
    if (start?.classList.contains("history-row")) {
      // 下の行が祖先でないときは比較元。差分に含まれないので反転せず、枠を付ける。
      if (!range.inclusive) start.classList.add("range-base");
      label(start, range.inclusive ? "この変更から" : "比較元");
      if (!marked.includes(start)) marked.push(start);
    }
  }
  const row = list.children[index];
  selectedHash.value = row?.dataset.hash ?? null;
  if (!row?.classList.contains("history-row")) return null;
  row.setAttribute("aria-current", "true");
  row.scrollIntoView({ block: "nearest", inline: "nearest" });
  return row.getBoundingClientRect().top;
}

function setFilter(hits) {
  filter.value = hits ? new Set(hits) : null;
}

// 一覧の語・隠したか・固定。Swiftは送るたびに番号を進める。後から届いた古い番号の知らせでは戻さない。
// 固定は同じ値なら差し替えない。差し替えると2,000行の履歴を描き直す。
let viewSequence = -1;
function setView(view) {
  if (!view || view.sequence < viewSequence) return;
  viewSequence = view.sequence;
  refsQuery.value = view.query;
  refsHidden.value = view.hidden;
  const next = view.pin ?? null;
  const same = next === pin.value || (next && pin.value && next.kind === pin.value.kind &&
    (next.kind === "branch" ? next.ref === pin.value.ref : next.hash === pin.value.hash));
  if (!same) pin.value = next;
}

globalThis.gitGraph = {
  context(x, y) {
    const hit = document.elementFromPoint(x, y);
    const choice = hit?.closest(".ref-choice") ?? hit?.closest(".branch-line")?.querySelector(".ref-choice");
    const ref = choice?.dataset.ref ?? hit?.closest("[data-focus-ref]")?.dataset.focusRef;
    if (ref) return { version, ref };
    const row = hit?.closest(".history-row");
    if (!row) return null;
    return { version, index: Array.prototype.indexOf.call(row.parentElement.children, row) };
  },
  running(action, result) {
    clearTimeout(clearFeedback);
    const previous = running.value;
    running.value = action;
    feedback.value = null;
    if (action === "pull") pullBranch.value = graph.value?.branch;
    if (!action && result && (previous === "pull" || previous === "fetch")) {
      feedback.value = { action: previous, label: result };
      clearFeedback = setTimeout(() => { feedback.value = null; }, 2100);
    }
  },
  async load(json, name, generation, index, range = null, hits = null, view = null, faceValue = null) {
    rootName = name;
    version = generation;
    setView(view);
    if (faceValue) faces.value = faceValue;
    // Vueは同じhashの行の要素を使い回し、手で足した class と title を戻さない。描き直す前に外す。
    unmark();
    graph.value = JSON.parse(json);
    dirtyCounts.value = new Map();
    setFilter(hits);
    await nextTick();
    return select(index, range);
  },
  // 絞り込みの語が替わった。描き直してから選んだ行を出し直す。語を消したときは、選んだ行を元のグラフの中に出す。
  async filter(hits, index, range = null) {
    setFilter(hits);
    await nextTick();
    return select(index, range);
  },
  select,
  // ステージで未コミット変更の件数だけが替わった。行の数と並びは同じ。
  dirtyCount(generation, root, count) {
    if (generation !== version) return false;
    dirtyCounts.value = new Map(dirtyCounts.value).set(root, count);
    return true;
  },
  // 作者の画像が読めた。行の覚えのキーに画像のURLを入れてあるので、作者の列が替わる行だけを描き直す。
  faces(value) {
    faces.value = value;
  },
  // 一覧の語と表示、固定。選んだ行とグラフはそのまま。
  view(view) {
    setView(view);
  },
  // 一覧の絞り込みの欄のEnter。今のタブの先頭の行の「hash ref」で、無ければ空の文字列。refに空白は入らない。
  // Swiftが見ているグラフの世代と語の番号を、ここに描いたものと照らす。食い違えば null で、Swiftは結果を捨てる。
  // 一覧を出していなければ選ばせない。
  async firstRef(generation, sequence) {
    await nextTick();
    if (generation !== version || sequence !== viewSequence) return null;
    if (!refsShown.value) return "";
    const row = refsList.value?.first();
    return row ? `${row.hash} ${row.ref}` : "";
  },
};
