import { createApp, h, nextTick, shallowRef } from "vue";
import DiffFileTree from "./DiffFileTree.vue";
import DiffSourceView from "./DiffSourceView.vue";
import { tree } from "./diff-tree";

const nodes = shallowRef([]);
const selected = shallowRef(-1);
const content = shallowRef({});
const dark = matchMedia("(prefers-color-scheme: dark)");
const theme = shallowRef(dark.matches ? "dark" : "light");
dark.addEventListener("change", () => { theme.value = dark.matches ? "dark" : "light"; });
let files = [];
let version = 0;
let request = 0;
let renderID = 0;
const post = body => {
  if (!document.body.inert) window.webkit.messageHandlers.diffAction.postMessage({ version, ...body });
};
const body = () => document.querySelector(".body");
const select = index => post({ index });

function render() {
  const file = files[selected.value];
  const path = file?.path ?? "";
  const leaf = path.lastIndexOf("/") + 1;
  const title = file?.oldPath ? file.oldPath + " → " + path : path;
  const data = content.value;
  return h("div", { class: "main" }, [
    h("nav", { class: "side" }, [
      h("div", { class: "side-scroll" }, [
        h(DiffFileTree, { key: version, nodes: nodes.value, selected: selected.value, onSelect: select }),
      ]),
    ]),
    h("div", { class: "grip" }),
    h("section", { class: "pane" }, [
      file && h("div", { class: "bar" }, [
        h("p", { class: "path", title }, [
          file.oldPath ? file.oldPath + " → " : "", path.slice(0, leaf), h("span", { class: "leaf" }, path.slice(leaf)),
        ]),
      ]),
      h("div", { class: "body" }, [
        file && data.newText !== undefined
          ? h(DiffSourceView, { key: renderID, oldPath: file.oldPath ?? path, newPath: path,
              ...data, theme: theme.value })
          : h("div", { class: "state" }, [
              data.message,
              data.deferred && h("button", { class: "body-open", onClick: () => post({ explicit: request }) }, "表示する"),
            ]),
      ]),
    ]),
  ]);
}

const app = createApp({ render });
app.component("DiffFileTree", DiffFileTree);
app.config.errorHandler = () => {
  content.value = { message: "差分を表示できません" };
};
app.mount(document.body);

// 開閉は details が管理し、キーで移動できる添字だけを Core へ返す。
document.addEventListener("toggle", event => {
  if (!event.target.matches("details") || (event.target.open && !event.target.dataset.closed)) return;
  event.target.dataset.closed = event.target.open ? "" : "1";
  const visible = [...document.querySelectorAll(".file")]
    .filter(row => !row.closest("details:not([open])"))
    .map(row => Number(row.dataset.index));
  post({ visible });
}, true);

globalThis.gitDiff = {
  pending(revision) {
    if (revision < request) return;
    request = revision;
    document.body.inert = true;
  },
  async select(json, generation, index, revision, data = {}) {
    if (revision < request || (json === null && generation !== version)) return;
    if (json !== null) {
      files = JSON.parse(json);
      version = generation;
      nodes.value = tree(files);
      document.body.inert = false;
    }
    selected.value = index;
    request = revision;
    renderID++;
    content.value = data;
    await nextTick();
    if (request !== revision) return;
    body().scrollTop = 0;
    document.querySelector(".file.on")?.scrollIntoView({ block: "nearest", inline: "nearest" });
  },
  async show(revision, data) {
    if (document.body.inert || request !== revision) return;
    renderID++;
    content.value = data;
    await nextTick();
    if (request !== revision) return;
    body().scrollTop = 0;
  },
  scroll(pages) {
    const panel = body();
    if (pages === "top") panel.scrollTop = 0;
    else if (pages === "bottom") panel.scrollTop = panel.scrollHeight;
    else panel.scrollTop += panel.clientHeight * pages / 2;
  },
};
