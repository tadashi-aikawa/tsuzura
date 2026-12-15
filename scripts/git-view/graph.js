import { createApp, h, nextTick, shallowRef } from "vue";
import CommitHistory from "./CommitHistory.vue";

const graph = shallowRef();
let version;
let rootName;

createApp({
  render: () => graph.value && h(CommitHistory, {
    graph: graph.value, rootName,
    onSelect: index => window.webkit.messageHandlers.selectCommit.postMessage({ version, index }),
  }),
}).mount(document.body);

// 選択はCoreが確定する。長押しで毎回2,000行の仮想DOMを比べず、該当する2行の属性だけを変える。
function select(index) {
  const list = document.querySelector(".history-list");
  list.querySelector("[aria-current]")?.removeAttribute("aria-current");
  const row = list.children[index];
  if (!row?.classList.contains("history-row")) return null;
  row.setAttribute("aria-current", "true");
  row.scrollIntoView({ block: "nearest", inline: "nearest" });
  return row.getBoundingClientRect().top;
}

globalThis.gitGraph = {
  async load(json, name, generation, index) {
    rootName = name;
    version = generation;
    graph.value = JSON.parse(json);
    await nextTick();
    return select(index);
  },
  select,
};
