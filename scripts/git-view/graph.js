import { computed, createApp, h, nextTick, ref, shallowRef, vShow, withDirectives } from "vue";
import CommitHistory from "./CommitHistory.vue";
import HistoryRefs from "./HistoryRefs.vue";

const graph = shallowRef();
// 絞り込みで当たったコミットのhash。絞り込んでいなければ null。照合はCoreが行い、ここでは描くだけ。
const filter = shallowRef(null);
// 選んだ行のコミット。ブランチとタグの一覧で、そのコミットを指す行を示す。
const selectedHash = shallowRef(null);
// ブランチとタグの一覧の名前の絞り込みの語と、`b` で隠したか。どちらもSwiftが持ち、ここは描くだけ。
const refsQuery = shallowRef("");
const refsHidden = shallowRef(false);
// parliamentの `HistoryRefSplit` と同じく、幅が足りないときは一覧を出さない。
const REFS_MIN_PAGE = 1080;
const pageWidth = shallowRef(window.innerWidth);
window.addEventListener("resize", () => { pageWidth.value = window.innerWidth; });
const refsList = ref();
let version;
let rootName;

const refsShown = computed(() => !refsHidden.value && pageWidth.value >= REFS_MIN_PAGE);
// 聞き手は描くたびに作らない。選んだ行が替わって外枠を描き直すとき、関数が新しいと2,000行の履歴まで描き直す。
const selectRow = (index, extend) => window.webkit.messageHandlers.selectCommit.postMessage({ version, index, extend });
const selectRef = hash => window.webkit.messageHandlers.selectCommit.postMessage({ version, hash });

createApp({
  render: () => graph.value && h("div", { class: ["history-columns", { divided: refsShown.value }] }, [
    h(CommitHistory, { graph: graph.value, rootName, filter: filter.value, onSelect: selectRow }),
    // 隠しても部品は残す。タブの選択と「取り込み済み」の開閉を、出し直したときに保つ(parliamentの `HistoryRefSplit` と同じ)。
    withDirectives(h("aside", { id: "history-refs", "aria-label": "ブランチとタグ" }, [
      h(HistoryRefs, {
        ref: refsList, graph: graph.value, selected: selectedHash.value, query: refsQuery.value, onSelect: selectRef,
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

// Swiftは送るたびに番号を進める。後から届いた古い番号の知らせでは戻さない。
let refsSequence = -1;
function setRefs(refs) {
  if (!refs || refs.sequence < refsSequence) return;
  refsSequence = refs.sequence;
  refsQuery.value = refs.query;
  refsHidden.value = refs.hidden;
}

globalThis.gitGraph = {
  async load(json, name, generation, index, range = null, hits = null, refs = null) {
    rootName = name;
    version = generation;
    setRefs(refs);
    // Vueは同じhashの行の要素を使い回し、手で足した class と title を戻さない。描き直す前に外す。
    unmark();
    graph.value = JSON.parse(json);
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
  // ブランチとタグの一覧の語と表示。選んだ行とグラフはそのまま。
  refs(refs) {
    setRefs(refs);
  },
  // 一覧の絞り込みの欄のEnter。今のタブの先頭の行のコミットで、無ければ空の文字列。
  // Swiftが見ているグラフの世代と語の番号を、ここに描いたものと照らす。食い違えば null で、Swiftは結果を捨てる。
  // 一覧を出していなければ選ばせない。
  async firstRef(generation, sequence) {
    await nextTick();
    if (generation !== version || sequence !== refsSequence) return null;
    if (!refsShown.value) return "";
    return refsList.value?.first() ?? "";
  },
};
