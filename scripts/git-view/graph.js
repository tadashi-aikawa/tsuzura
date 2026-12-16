import { createApp, h, nextTick, shallowRef } from "vue";
import CommitHistory from "./CommitHistory.vue";

const graph = shallowRef();
// 絞り込みで当たったコミットのhash。絞り込んでいなければ null。照合はCoreが行い、ここでは描くだけ。
const filter = shallowRef(null);
let version;
let rootName;

createApp({
  render: () => graph.value && h(CommitHistory, {
    graph: graph.value, rootName, filter: filter.value,
    onSelect: (index, extend) => window.webkit.messageHandlers.selectCommit.postMessage({ version, index, extend }),
  }),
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
  if (!row?.classList.contains("history-row")) return null;
  row.setAttribute("aria-current", "true");
  row.scrollIntoView({ block: "nearest", inline: "nearest" });
  return row.getBoundingClientRect().top;
}

function setFilter(hits) {
  filter.value = hits ? new Set(hits) : null;
}

globalThis.gitGraph = {
  async load(json, name, generation, index, range = null, hits = null) {
    rootName = name;
    version = generation;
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
};
