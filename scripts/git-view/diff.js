import { computed, createApp, h, nextTick, shallowReactive, shallowRef, watch } from "vue";
import DiffFileTree from "./DiffFileTree.vue";
import DiffImagePair from "./DiffImagePair.vue";
import DiffSourceView from "./DiffSourceView.vue";
import MarkdownOutline from "./markdown/MarkdownOutline.vue";
import { offsetWithin, rowElement, scrollToHeading, scrollToRow, scrollToSourceRow } from "./diff-scroll";
import { folderStages, tree, treeMatches } from "./diff-tree";
import { gapCovering, rowBlockAt } from "./markdown/diff-view";
import { currentOutlineAt, outlineItems } from "./markdown/markdown-outline";
import MarkdownDiffView from "./markdown/MarkdownDiffView.vue";
import { drawingsSettled } from "./markdown/mermaid";
import { renderMarkdownDiff } from "./markdown/render-diff";
import { selectedDiffText } from "./diff-selection";

const nodes = shallowRef([]);
const sourceFontSize = shallowRef(12.5);
const matches = shallowRef(new Map());
const selected = shallowRef(-1);
const folder = shallowRef(null);
const copied = shallowRef(null);
// pending で request が進んでも、古いツリーの名前を光らせない。
const drawnSelection = shallowRef(null);
let copyTimer;
// j の直後にコピーすると、ファイルの選択より先にコピーの知らせが届くことがある。
// フォルダを選んでも右の差分の番号は変わらないので、ツリーの位置も照らす。
const highlight = computed(() => {
  const target = copied.value;
  return target && target.revision === drawnSelection.value && target.folder?.first === folder.value?.first &&
    target.folder?.depth === folder.value?.depth ? target : null;
});

watch(highlight, target => {
  clearTimeout(copyTimer);
  if (target) copyTimer = setTimeout(() => { copied.value = null; }, target.milliseconds);
});

const content = shallowRef({});
// Markdownを描画差分で見せるか。決めるのはCoreの GitViewState で、ここは受け取った値で描くだけ。
const rendered = shallowRef(true);
// 重い本文(Coreが slow と見積もったもの)の差分を計算する前に、待ちの表示を塗っている間か。
const waiting = shallowRef(false);
// 描画差分が上限で本文を描かなかったか。MarkdownDiffView が今の本文について知らせ、本文が替わると捨てる。
const limited = shallowRef(false);
// 描画差分で開いた区間のキー(markdown/fold-code.ts)。持つのはCoreの GitViewState で、select・show・expand が運ぶ。
const expanded = shallowRef([]);
// 表示している文書の番号(Coreの GitViewState.document)。本文・行とファイル・描画かソースかが替わるたびに
// Coreが進める。開く要求に添えて返し、画像の基準のURLにも入っている。expand・images は今の番号にだけ効く。
let shownDocument = 0;
// 埋め込み画像を結ぶ文脈(markdown/render-diff.ts の EmbedContext)。本文が替わるときに作る。
let embeds = null;
// 画像を読む基準のURL(markdown/image-source.ts)。本文と一緒に届き、画像の世代が進むと images で替わる。
const imageBases = shallowRef(null);
// 描画の番。新しい描画と pending が進め、待ちを抜けた古い描画はこれで止まる。
let drawing = 0;
// t で描き直す前のスクロール位置。待ちの表示の間に t が続いても、待ちの表示の位置で上書きしない。
// 描き直しが済むか、select・show・pending で本文が替わるときに捨てる。
let keptTop = null;
// 1列(unified)か左右(split)か。描画差分とソース差分で共通の1つで、Swiftが全Gitビューで共有して渡す。
const layout = shallowRef("split");
// 画像の見せ方。pair は並べる、highlight は差分の強調、flip は同じ位置で新旧を切り替える。
// 並べ方と同じくSwiftが全Gitビューで共有して渡す。flipped は flip で変更前を見せているかで、ページだけが持つ。
const imageMode = shallowRef("pair");
const flipped = shallowRef(false);
// 変更のかたまり。描画差分は MarkdownDiffView が整列した行から、ソース差分は DiffSourceView が描いた行から数える。
// 物差しが違うので2本持ち、共有するのは何個目か(cursor)だけ。parliamentの CommitDiffView.vue と同じ。
const markdownHunks = shallowRef([]);
const sourceHunks = shallowRef([]);
// いま何個目のかたまりに居るか。]・[ の移動でだけ動き、スクロールでは追わない。
// -1 は本文が替わった直後、Infinity はかたまりの再計算で現在地が末尾の外に出たとき。
const cursor = shallowRef(-1);
// 描画差分が描いている行(MarkdownDiffView の view)。目次はこの畳む前の行から組む。
const markdownView = shallowRef(null);
// 目次から飛んだ見出しの行。目次の現在地は、これがあればその節、無ければ栞の居る節。
// 変更のかたまりへ移ったときと本文が替わったときに捨てる。
const outlineAt = shallowRef(null);
// 畳んだ節へ飛ぶとき、開いた区間がCoreから戻ってから寄せる見出しの行(at)と、開くよう求めた区間(key)。
// 応答を待つ間に別の見出しや変更へ移ったら捨てる。
let pendingHeading = null;
// 展開の要求の番号。Swiftが応答に添えて返し、保留した見出しはその要求への応答でだけ寄せるかを決める。
// 応答が届かない要求(タブを移った間に捨てられた等)があっても、ほかの応答の照合はずれない。
let expandSerial = 0;
const dark = matchMedia("(prefers-color-scheme: dark)");
const theme = shallowRef(dark.matches ? "dark" : "light");
dark.addEventListener("change", () => { theme.value = dark.matches ? "dark" : "light"; });
let files = [];
const stagedCount = shallowRef(null);
const controls = shallowRef({});
const allStage = computed(() => {
  if (!stagedCount.value) return "unstaged";
  return nodes.value.length && files.every(file => file.stage === "staged") ? "staged" : "partial";
});
const stages = computed(() => stagedCount.value === null ? new Map() : folderStages(nodes.value));
let version = 0;
let request = 0;
let renderID = 0;
const post = body => {
  if (!document.body.inert) window.webkit.messageHandlers.diffAction.postMessage({ version, ...body });
};
const body = () => document.querySelector(".body");
const select = index => post({ index });
function stageButton(action, label, key, children = label) {
  const title = action === "toggleAll" && allStage.value === "staged" ? "すべてアンステージ" : label;
  return h("button", { class: action, type: "button", title: title + " (" + key + ")",
    disabled: !controls.value[action],
    onClick(event) {
      if (!event.isTrusted) return;
      post({ treeAction: action, detail: event.detail, index: selected.value, ...folder.value });
    },
  }, children);
}
// バーの切り替えの片側。今の側は押せない姿にし、もう片側だけをクリックで切り替える。
const modeButton = (on, label, onClick) =>
  h("button", { type: "button", class: on ? "on" : "", "aria-pressed": String(on), onClick: on ? undefined : onClick }, label);

// ファイルツリーとソース差分の境目のドラッグ(parliamentの split-drag.ts と同じ流儀)。
// 掴んだ位置とそのときの幅だけを覚え、動かした分だけ幅を変える。掴んだ瞬間に幅を飛ばさないため。
// 幅は Swift が持ち(GitViewSplit.treeWidth)、ここは離したときに知らせるだけ。ボタンを失った操作は元の幅へ戻す。
// 幅はVueの外(ルート要素の --tree-width)に置き、描き直しで消さない。
const rootStyle = document.documentElement.style;
let grip = null;
const cssPixels = name => parseFloat(getComputedStyle(document.documentElement).getPropertyValue(name));
// diff.css の .main と同じ範囲。狭すぎて両方の最小が収まらないときはツリーの最小を守る。
const treeWidthIn = width => {
  const min = cssPixels("--tree-min");
  return Math.round(Math.max(min, Math.min(innerWidth - 7 - cssPixels("--diff-min"), width)));
};
const setTreeWidth = width => {
  if (width === null) rootStyle.removeProperty("--tree-width");
  else rootStyle.setProperty("--tree-width", width + "px");
};
// 離したときとダブルクリック(null で既定の幅)を Swift へ知らせる。ページの描画の世代によらず送る。
const postTreeWidth = width => window.webkit.messageHandlers.diffAction.postMessage({ treeWidth: width });
function endGrip(cancelled) {
  if (!grip) return;
  const { target, id, previous } = grip;
  grip = null;
  document.documentElement.classList.remove("dragging");
  if (target.hasPointerCapture(id)) target.releasePointerCapture(id);
  if (cancelled) setTreeWidth(previous);
}
const gripHandlers = {
  onPointerdown(event) {
    if (event.button !== 0 || event.ctrlKey || !event.isPrimary) return;
    // 前のドラッグが終わりの知らせなしに残っていても、新しく掴んだら捨てる。
    endGrip(true);
    const target = event.currentTarget;
    target.setPointerCapture(event.pointerId);
    const previous = parseFloat(rootStyle.getPropertyValue("--tree-width"));
    grip = { target, id: event.pointerId, x: event.clientX, value: null,
      width: document.querySelector(".side").getBoundingClientRect().width,
      previous: Number.isFinite(previous) ? previous : null };
    document.documentElement.classList.add("dragging");
    event.preventDefault();
  },
  onPointermove(event) {
    if (grip?.id !== event.pointerId) return;
    if (!(event.buttons & 1)) return endGrip(true);
    grip.value = treeWidthIn(grip.width + event.clientX - grip.x);
    setTreeWidth(grip.value);
  },
  onPointerup(event) {
    if (grip?.id !== event.pointerId) return;
    const { value, width } = grip;
    // 幅が変わらずに離したときは、元の値へ戻して知らせない。
    // 狭いウィンドウで最小に収めて表示している幅を、広げたときの値として残さないため。
    const changed = value !== null && value !== Math.round(width);
    endGrip(!changed);
    if (changed) postTreeWidth(value);
  },
  // 掴んだままつまみが外れると lostpointercapture だけが起きる。
  onPointercancel(event) { if (grip?.id === event.pointerId) endGrip(true); },
  onLostpointercapture(event) { if (grip?.id === event.pointerId) endGrip(true); },
  onDblclick() {
    endGrip(true);
    setTreeWidth(null);
    postTreeWidth(null);
  },
};
window.addEventListener("blur", () => endGrip(true));

// 画像の新旧を並べるか。SVGは t でソース差分へ切り替えている間は並べない(SwiftのCoreの fileShowsImage と同じ)。
// ソース差分を出せないSVG(大きすぎる・バイナリ・読めない)は、切り替えにかかわらず並べる。
const showsImage = data => !!data.image && (!data.svg || data.sourceless === true || rendered.value);
// 差分の強調と交互に切り替えは、新旧が両方とも読める画像のときだけ。片側が無いか断ったときは並べる。
const comparable = data => data.image?.old?.state === "ready" && data.image?.new?.state === "ready";
const shownImageMode = data => comparable(data) ? imageMode.value : "pair";

// 本文に何を描いているか。"render" は描画差分、"source" はソース差分、"image" は画像の並置、
// null は本文の代わりの一言か待ちの表示。
// 移動の道具(件数・栞・キー)は本文を描いているときだけ効かせる。画像の並置には変更のかたまりが無い。
function bodyKind() {
  const data = content.value;
  if (!files[selected.value]) return null;
  if (showsImage(data)) return "image";
  if (data.newText === undefined || waiting.value) return null;
  if (data.markdown === true && rendered.value) return "render";
  return data.unchanged ? null : "source";
}

// 今の本文で動かせるかたまりの数。件数の表示・栞・キーが同じこれを見る。
const jumpTotal = computed(() => {
  const kind = bodyKind();
  return kind === "render" ? markdownHunks.value.length : kind === "source" ? sourceHunks.value.length : 0;
});

// 何個目に居るかの字。バーの件数と栞のバッジが同じ1つを見る。現在地が無いときは「–」(0個目と書かない)。
const hunkLabel = computed(() => {
  const at = cursor.value;
  const total = jumpTotal.value;
  return `${at >= 0 && at < total ? at + 1 : "–"}/${total}`;
});

const currentMarkdownHunk = computed(() =>
  bodyKind() === "render" ? markdownHunks.value[cursor.value] ?? null : null);

// かたまりの数が減ったら(@@ の展開でつながったとき)、現在地を末尾の外へ丸める。
// 居たかたまりが消えたのに、別のかたまりを現在地と言い直さない。本文を描いていない間の0件では丸めない。
watch(jumpTotal, total => {
  const at = cursor.value;
  if (bodyKind() !== null && Number.isFinite(at) && at >= total && at >= 0) cursor.value = Infinity;
});

// ソース差分のかたまりを数え直したとき、現在地を同じ場所へ付け直す。
// @@ の展開で手前とつながると後ろの添字が詰まるので、居たかたまりの先頭の表示行で探し直す。
function onSourceHunks(next) {
  const previous = sourceHunks.value;
  sourceHunks.value = next;
  const at = cursor.value;
  if (!previous.length || at < 0) return;
  if (at >= previous.length) {
    cursor.value = Infinity;
    return;
  }
  const line = previous[at].at;
  const found = next.findIndex(hunk => line >= hunk.at && line <= hunk.endAt);
  cursor.value = found === -1 ? Infinity : found;
}

// n個目のかたまりへ寄せる。範囲の外を指されたら何もしない(端で止まり、反対の端へ回らない)。
// 範囲の中なら、現在地と同じでも寄せ直す。
function gotoHunk(index) {
  const total = jumpTotal.value;
  if (index < 0 || index >= total) return;
  cursor.value = index;
  // 変更の移動が最後の移動になったので、目次は栞の居る節へ戻る。
  outlineAt.value = null;
  pendingHeading = null;
  if (bodyKind() === "source") {
    const hunk = sourceHunks.value[index];
    if (hunk) scrollToSourceRow(body(), hunk.at, hunk.endAt);
  } else {
    const hunk = markdownHunks.value[index];
    if (hunk) scrollToRow(body(), hunk.at, hunk.endAt);
  }
}

// 本文・並べ方・描画かソースかが替わったときは、現在地を先頭の外に戻す。
// かたまりの物差しが替わるので、前の何個目を持ち込まない。
function resetHunks() {
  cursor.value = -1;
  outlineAt.value = null;
  pendingHeading = null;
}

// 見出しのアウトライン。描画差分の本文を描いているときだけ出す(ソース差分は @@ の塊しか描かないので、
// 項目の大半が無い行を指す)。見出しが1つも無ければ出さない。
// TSUZURA: 本文の要素の見積もり(60,000)に目次は入らない。変わらない見出しが大量に並ぶ本文で
// 目次だけが数万の要素を作らないよう、項目が OUTLINE_LIMIT を超えたら目次を出さない。
const OUTLINE_LIMIT = 2_000;
const outline = computed(() => {
  if (bodyKind() !== "render" || !markdownView.value) return [];
  const items = outlineItems(markdownView.value.rows);
  return items.length <= OUTLINE_LIMIT ? items : [];
});

// ファイルツリーの選択行を表示範囲へ移す。
function revealSelectedFile() {
  document.querySelector(".file.on, .dir.on")?.scrollIntoView({ block: "nearest", inline: "nearest" });
}

// 見出しのある文書どうしの移動でも、Swiftは新しい文書について通知を待つ。
// 区間を開いて同じ文書を描き直しただけなら、選択中のタブは変えない。
const showingOutline = shallowRef(false);
const headingMatches = shallowRef({});
let searchOrigin = null;
watch(() => outline.value.length ? shownDocument : null, doc => {
  showingOutline.value = false;
  searchOrigin = null;
  headingMatches.value = {};
  post({ headings: outline.value.map(item => item.text), document: shownDocument });
});

function sidebarTab(id, label, active) {
  return h("button", {
    type: "button", role: "tab", id: "tab-" + id,
    "aria-selected": String(active), "aria-controls": "panel-" + id,
    title: outline.value.length ? "Tab でファイルと見出しを切り替えます" : undefined,
    onClick: active ? undefined : () => post({ showOutline: id === "outline", document: shownDocument }),
  }, label);
}

// 目次で光らせる行。目次から飛んだ見出しが今もあればそれ、無ければ栞の居る行。どちらも無ければ光らせない。
const outlineCurrent = computed(() => {
  const at = outlineAt.value;
  if (at !== null && outline.value.some(item => item.at === at)) return at;
  const hunk = currentMarkdownHunk.value;
  return hunk ? rowBlockAt(hunk.at) : null;
});

function headingIndex() {
  const at = pendingHeading?.at ?? currentOutlineAt(outline.value, outlineCurrent.value);
  return at === null ? -1 : outline.value.findIndex(item => item.at === at);
}

// 検索で上の区間が開くと本文の高さが変わる。見えていた行と、その行の表示位置を覚える。
function readingPosition() {
  const panel = body();
  const origin = { top: panel.scrollTop };
  if (!origin.top) return origin;
  const bounds = panel.getBoundingClientRect();
  const visible = row => {
    const rect = row.getBoundingClientRect();
    return rect.bottom > bounds.top && rect.top < bounds.bottom;
  };
  const at = currentOutlineAt(outline.value, outlineCurrent.value);
  let row = at !== null && rowElement(panel, at);
  if (!row || !visible(row)) row = Array.from(panel.querySelectorAll("[data-row]:not(.mdd-gap)")).find(visible);
  if (row) origin.anchor = { row: row.dataset.row, offset: offsetWithin(row, panel) - origin.top };
  return origin;
}

function restorePosition(origin) {
  const panel = body();
  const row = origin.anchor && rowElement(panel, origin.anchor.row);
  panel.scrollTop = row ? offsetWithin(row, panel) - origin.anchor.offset : origin.top;
}

function restoreHeading(origin) {
  pendingHeading = null;
  if (origin.pending !== undefined) {
    gotoHeading(origin.pending, origin.step);
    return;
  }
  outlineAt.value = origin.at;
  restorePosition(origin);
}

function endSearchOnClick() {
  // 検索の取り消しがあとから届いても、クリック先を上書きしない。
  if (!searchOrigin) return;
  headingMatches.value = {};
  pendingHeading = null;
  searchOrigin = null;
}

function clickHeading(at) {
  endSearchOnClick();
  post({ headingClick: shownDocument });
  gotoHeading(at);
}

// 栞は動かさない。検索は一致する見出しだけを1周し、j・k は端で止まる。
function gotoHeading(at, step = 0, search = null) {
  if (document.body.inert) return;
  pendingHeading = null;
  const view = markdownView.value;
  if (!view) return;
  const items = outline.value;
  const first = items.findIndex(item => item.at === at);
  if (first < 0) return;
  let blocked = null;
  for (let n = 0; n < items.length; n++) {
    if (!search && !items[first + step * n]) break;
    const i = (first + step * n + items.length) % items.length;
    if (search && !search.offsets[i]) continue;
    at = items[i].at;
    if (blocked && at >= blocked.start && at < blocked.end) continue;
    const gap = gapCovering(view.rows, view.viewRows, at);
    if (gap === null) {
      outlineAt.value = at;
      scrollToHeading(body(), at);
      return;
    }
    const key = String(gap);
    // expand は要求を同期で送る。Coreで開けたときだけ現在地を移す。
    if (view.expand(key, true)) {
      pendingHeading = { at, key, request: expandSerial, step, search, count: expanded.value.length };
      return;
    }
    // クリックならその見出しで止める。キーでは描画上限を超える区間を丸ごと飛ばす。
    // 同じ区間の見出しごとに、展開後の要素数を数え直さない。
    if (!step) break;
    const next = view.viewRows.findIndex(row => row.at === gap) + 1;
    blocked = { start: gap, end: view.viewRows[next]?.at ?? Infinity };
  }
  if (search) restoreHeading(search.origin);
}

function render() {
  const file = files[selected.value];
  const path = file?.path ?? "";
  const leaf = path.lastIndexOf("/") + 1;
  const title = file?.oldPath ? file.oldPath + " → " + path : path;
  const data = content.value;
  const text = file && data.newText !== undefined;
  const markdown = text && data.markdown === true;
  let view;
  if (file && showsImage(data)) {
    const bases = imageBases.value;
    view = h(DiffImagePair, { old: data.image.old, new: data.image.new,
      oldSrc: bases?.old ?? null, newSrc: bases?.new ?? null, layout: layout.value,
      mode: shownImageMode(data), flipped: flipped.value, onFlip: () => { flipped.value = !flipped.value; },
      animated: /\.gif$/i.test(file.path) || /\.gif$/i.test(file.oldPath ?? "") });
  } else if (text && waiting.value) {
    view = h("div", { class: "state" }, "表示しています…");
  } else if (markdown && rendered.value) {
    view = h(MarkdownDiffView, { key: renderID, unchanged: data.unchanged, blocked: data.renderBlock,
      oldText: data.oldMissing ? null : data.oldText, newText: data.newMissing ? null : data.newText,
      expanded: expanded.value, imageBases: imageBases.value, embeds,
      layout: layout.value, currentHunk: currentMarkdownHunk.value, hunkLabel: hunkLabel.value,
      onHunks: value => { markdownHunks.value = value; },
      onView: value => { markdownView.value = value; },
      onLimit: value => { limited.value = value; },
      // 開くかはCoreが決め、開いた区間は expand で戻ってくる。文書の番号で替わる前の本文へのクリックを、
      // 開いた区間の数で、上限を数えたあとに別の区間が開いた要求を断らせる。
      onExpand: (key, count, heading) => {
        if (!heading) endSearchOnClick();
        post({ expand: key, document: shownDocument, expanded: count, request: ++expandSerial, heading });
      },
      onRefuse: heading => {
        if (!heading) endSearchOnClick();
        post({ refuse: shownDocument, heading });
      } });
  } else if (text && data.unchanged) {
    // 中身が同じMarkdownのソース差分はフェーズ1と同じ一言だけを出す。
    view = h("div", { class: "state" }, data.unchanged);
  } else if (text) {
    view = h(DiffSourceView, { key: renderID, oldPath: file.oldPath ?? path, newPath: path,
      fontSize: sourceFontSize.value,
      oldText: data.oldText, newText: data.newText, theme: theme.value,
      layout: layout.value, current: cursor.value, hunkLabel: hunkLabel.value, onHunks: onSourceHunks });
  } else {
    view = h("div", { class: "state" }, [
      data.message,
      data.deferred && h("button", { class: "body-open", onClick: () => post({ explicit: request }) }, "表示する"),
    ]);
  }
  const items = outline.value;
  const showStage = stagedCount.value !== null && !showingOutline.value;
  return h("div", { class: "main" }, [
    h("nav", { class: "side" }, [
      h("div", { class: "side-tabs", role: "tablist", "aria-label": "差分のサイドバー" }, [
        sidebarTab("files", "ファイル", !showingOutline.value),
        items.length > 0 && sidebarTab("outline", "見出し", showingOutline.value),
      ]),
      showStage && stageButton("toggleAll", "すべてステージ", "a", [
        h("span", { class: ["stage-mark", allStage.value] }), "すべてステージ",
        h("span", { class: "stage-count" }, "ステージ済み " + stagedCount.value + " / " + files.length + "件"),
      ]),
      // タブを戻したときにフォルダの開閉とスクロール位置を保つため、ツリーを作り直さない。
      h("div", { class: ["side-scroll", { copied: !!highlight.value }], role: "tabpanel",
        id: "panel-files", "aria-labelledby": "tab-files", hidden: showingOutline.value }, [
        h(DiffFileTree, {
          key: version, nodes: nodes.value, matches: matches.value, stages: stages.value,
          enabled: !!controls.value.toggleAll, onAction: post,
          selected: selected.value, folder: folder.value, onSelect: select,
          onFolder: (first, depth) => post({ first, depth }),
        }),
      ]),
      showStage && h("div", { class: "stage-actions" }, [
        stageButton("discard", "変更を戻す", "d"), stageButton("commit", "コミット", "c"),
      ]),
      items.length > 0 && h(MarkdownOutline, { items, matches: headingMatches.value, current: outlineCurrent.value, onGoto: clickHeading,
        role: "tabpanel", id: "panel-outline", "aria-labelledby": "tab-outline", hidden: !showingOutline.value }),
    ]),
    h("div", { class: "grip", ...gripHandlers }),
    h("section", { class: "pane" }, [
      file && h("div", { class: "bar" }, [
        typeof data.stagedSide === "boolean" && h("p", { class: "view-mode stage-side" }, [
          modeButton(!data.stagedSide, "未ステージ", () => post({ stagedSide: false, revision: request })),
          modeButton(data.stagedSide, "ステージ済み", () => post({ stagedSide: true, revision: request })),
        ]),
        h("p", { class: "path", title }, [
          file.oldPath ? file.oldPath + " → " : "", path.slice(0, leaf), h("span", { class: "leaf" }, path.slice(leaf)),
        ]),
        // 変更のかたまりの件数と現在地。] と [ で移る。かたまりが無い本文では出さない。
        jumpTotal.value > 0 && h("p", { class: "hunk-count", title: "] で次、[ で前の変更へ移ります" },
          "変更 " + hunkLabel.value),
        // 1列か左右か。描画差分とソース差分で共通。今どちらで見ているかと、切り替えるキーを示す。
        // クリックでも切り替える。値はSwiftが持つので、ここでは知らせるだけにし、Swiftが s と同じ経路で反映する。
        // 画像の見せ方。i で並べる・差分・切り替えを巡る。新旧が両方とも読める画像のときだけ出す。
        bodyKind() === "image" && comparable(data) && h("p", { class: "image-mode", title: "i で画像の見せ方を切り替えます" }, [
          modeButton(imageMode.value === "pair", "並べる", () => post({ imageMode: "pair" })),
          modeButton(imageMode.value === "highlight", "差分", () => post({ imageMode: "highlight" })),
          modeButton(imageMode.value === "flip", "切り替え", () => post({ imageMode: "flip" })),
        ]),
        // 画像を1枚で見せている間は、並べ方が効かないので出さない。
        bodyKind() && !(bodyKind() === "image" && shownImageMode(data) !== "pair")
          && h("p", { class: "layout-mode", title: "s で1列と左右を切り替えます" }, [
          modeButton(layout.value === "split", "左右", () => post({ layout: "split" })),
          modeButton(layout.value === "unified", "1列", () => post({ layout: "unified" })),
        ]),
        // 本文が同じで描画差分も上限で本文を描かないときは、どちらも一言だけなので t を案内しない
        // (MarkdownDiffView の本文の案内と同じ条件)。クリックは t と同じ経路で切り替える。
        markdown && h("p", {
          class: "view-mode",
          title: data.unchanged && (data.renderBlock || limited.value) ? undefined : "t で描画差分とソース差分を切り替えます",
        }, [
          modeButton(rendered.value, "描画", () => post({ render: true })),
          modeButton(!rendered.value, "ソース", () => post({ render: false })),
        ]),
        // SVGは画像の並置とソース差分を切り替える。切り替えは描画差分と同じ t の経路。
        // ソース差分を出せないSVGは並置だけなので出さない。
        data.image && data.svg && data.sourceless !== true && h("p", { class: "view-mode", title: "t で画像とソース差分を切り替えます" }, [
          modeButton(rendered.value, "画像", () => post({ render: true })),
          modeButton(!rendered.value, "ソース", () => post({ render: false })),
        ]),
      ]),
      h("div", { class: "body" }, [view]),
    ]),
  ]);
}

const app = createApp({ render });
app.component("DiffFileTree", DiffFileTree);
app.config.errorHandler = () => {
  content.value = { message: "差分を表示できません" };
};
app.mount(document.body);

// 1行にまとめたフォルダも表示順のまま渡す。閉じたフォルダは自身の行だけを残す。
function postVisibleRows() {
  const rows = [...document.querySelectorAll("#panel-files .dir, #panel-files .file")]
    .filter(row => !row.closest("details:not([open]) > .tree"))
    .map(({ dataset }) => [Number(dataset.first ?? dataset.index), Number(dataset.depth ?? 0)]);
  post({ rows });
}

document.addEventListener("toggle", event => {
  if (!event.target.matches(".side-scroll details")) return;
  if (event.target.open && !event.target.dataset.closed) return;
  event.target.dataset.closed = event.target.open ? "" : "1";
  postVisibleRows();
}, true);

// 塗った後に解決する。隠れたウィンドウでは requestAnimationFrame が来ないので時間でも拾う(parliamentと同じ)。
const afterNextPaint = () => new Promise(resolve => {
  requestAnimationFrame(() => setTimeout(resolve, 0));
  setTimeout(resolve, 200);
});

// 本文を描く。重い本文は待ちの表示を先に塗ってから計算する(parliamentの diffBodyCost の slow 段)。
// 途中で次の要求が来たら、古い描画はそこで止める。
async function draw(data) {
  const turn = ++drawing;
  // 画像を並べるSVGは本文の差分を計算しないので、待ちの表示を挟まない。
  waiting.value = data.slow === true && data.newText !== undefined && !showsImage(data);
  // t で同じ本文を描き直すときは残す。ソース差分の間も、描画差分で知った上限をツールチップに使う。
  // 本文が同じMarkdownをソース差分で開いたときは、描画差分をまだ描いていないので、ここで上限に当たるかを数える
  // (ツールチップが t を案内したまま、描画差分では本文を描かない食い違いを避ける)。
  if (data !== content.value) {
    // 埋め込み画像を結ぶ変更ファイル一覧と、新旧のMarkdownのパス。本文ごとに1回だけ作る
    // (描画差分は受け取ったものが同じ間、解析と整列をやり直さない)。
    const file = files[selected.value];
    embeds = file ? { files, oldPath: file.oldPath ?? file.path, newPath: file.path,
      repoRoot: data.repoRoot ?? null, homeDir: data.homeDir ?? null } : null;
    limited.value = !rendered.value && data.markdown === true && data.unchanged !== undefined && !data.renderBlock
      && renderMarkdownDiff(data.oldMissing ? null : data.oldText, data.newMissing ? null : data.newText,
        undefined, undefined, embeds).limit !== undefined;
  }
  // 開いた区間はCoreが本文と一緒に渡す。本文が替わればCoreが空にしている。
  if (data !== content.value) {
    // Vue が行を再利用しても、前のファイルの選択を新しい本文へ持ち越さない。
    if (data.document !== shownDocument) window.getSelection()?.removeAllRanges();
    // 別の本文のかたまりと現在地を持ち込まない。新しい本文を描いた部品が数え直して知らせる。
    markdownHunks.value = [];
    sourceHunks.value = [];
    markdownView.value = null;
    resetHunks();
    expanded.value = data.expanded ?? [];
    shownDocument = data.document ?? -1;
    imageBases.value = data.imageBase ?? null;
    // 別のファイルや自動更新の本文では、変更後から見せる。
    flipped.value = false;
  }
  renderID++;
  content.value = data;
  await nextTick();
  if (!waiting.value) return true;
  await afterNextPaint();
  if (turn !== drawing) return false;
  waiting.value = false;
  await nextTick();
  return turn === drawing;
}

globalThis.gitDiff = {
  context(x, y) {
    if (document.body.inert) return null;
    const hit = document.elementFromPoint(x, y);
    const row = hit?.closest("#panel-files .file, #panel-files .dir");
    if (row) return { version, index: Number(row.dataset.index ?? row.dataset.first), depth: Number(row.dataset.depth ?? 0) };
    if (waiting.value || !hit?.closest(".body .src, .body .mdd-view")) return null;
    return { version, document: shownDocument, selected: !!selectedDiffText(body()) };
  },
  controls(value) { controls.value = value; },
  selection(doc) {
    if (document.body.inert || waiting.value || doc !== shownDocument) return "";
    return selectedDiffText(body());
  },
  fontSize(size = 12.5) { sourceFontSize.value = size; },
  showOutline(show, doc) {
    if (document.body.inert || doc !== shownDocument || !outline.value.length) return;
    showingOutline.value = show;
    if (!show) nextTick(revealSelectedFile);
  },
  heading(move, doc) {
    if (document.body.inert || doc !== shownDocument || !showingOutline.value) return;
    // 端の区間を開けなければ、一覧の内側へ向かって移れる見出しを探す。
    const step = move === "first" || move === "next" ? 1 : -1;
    // 連打で区間の展開を追い越したら、最後に要求した見出しから進む。
    const index = move === "first" ? 0 : move === "last" ? outline.value.length - 1 : headingIndex() + step;
    const item = outline.value[index];
    if (item) gotoHeading(item.at, step);
  },
  beginHeadingSearch(doc) {
    if (doc !== shownDocument || !showingOutline.value) return;
    searchOrigin = { ...readingPosition(), index: headingIndex(), at: outlineAt.value,
      pending: pendingHeading?.at, step: pendingHeading?.step };
  },
  searchHeadings(doc, offsets, step, finished) {
    if (doc !== shownDocument || !showingOutline.value || !searchOrigin) return;
    const origin = searchOrigin;
    if (finished) searchOrigin = null;
    headingMatches.value = offsets;
    // 入力中は常に検索開始位置から探す。未選択なら下向きは先頭、上向きは末尾から。
    const items = outline.value;
    const start = items[origin.index] ? origin.index : step > 0 ? -1 : items.length;
    for (let n = 1; n <= items.length; n++) {
      const i = (start + step * n + items.length) % items.length;
      if (!offsets[i]) continue;
      gotoHeading(items[i].at, step, { offsets, origin });
      return;
    }
    // Esc、空欄、不一致では、途中の展開の応答で再び移動しないようにする。
    restoreHeading(origin);
  },
  clearHeadingMatches(doc) {
    if (doc === shownDocument) headingMatches.value = {};
  },
  highlightTree(generation, offsets) {
    if (generation === version) matches.value = treeMatches(nodes.value, offsets);
  },
  highlightCopy(revision, folder, milliseconds) {
    copied.value = { revision, folder, milliseconds };
  },
  clearCopyHighlight() {
    copied.value = null;
  },
  // 行を移った直後。古い本文の待ちが明けても描かないよう、描画の番も進める
  // (薄い表示のまま古い本文の差分を計算すると、次の select の描画がその分遅れる)。
  pending(revision) {
    if (revision < request) return;
    drawnSelection.value = null;
    request = revision;
    drawing++;
    keptTop = null;
    document.body.inert = true;
  },
  // 同じツリー内の更新。選択行が先に動いても、操作した行のチェックだけを替える。
  stages(generation, indexes, json, count) {
    if (generation !== version || document.body.inert) return false;
    const rows = JSON.parse(json);
    for (const [i, index] of indexes.entries()) {
      const row = rows[i];
      Object.assign(files[index], { additions: undefined, oldPath: undefined }, row);
    }
    stagedCount.value = count;
    return true;
  },
  selectFolder(generation, selection) {
    if (generation !== version || document.body.inert) return;
    folder.value = selection;
    nextTick(revealSelectedFile);
  },
  async select(json, generation, index, revision, data = {}, render = rendered.value, selection = null, offsets = {}) {
    if (revision < request || (json === null && generation !== version)) return;
    rendered.value = render;
    if (json !== null) {
      files = JSON.parse(json);
      stagedCount.value = null;
      if (files[0]?.stage) {
        files = files.map(file => shallowReactive(file));
        stagedCount.value = files.filter(file => file.stage !== "unstaged").length;
      }
      version = generation;
      nodes.value = tree(files, selection);
      matches.value = treeMatches(nodes.value, offsets);
      document.body.inert = false;
    }
    selected.value = index;
    folder.value = selection;
    drawnSelection.value = revision;
    request = revision;
    keptTop = null;
    // ファイルツリーの選択行は、本文の描画の完了を待たずに表示範囲へ移す。
    // 待ちの表示の間の t で本文の描画が差し替わっても、選択行はこの select のものだから。
    const drawn = draw(data);
    await nextTick();
    if (json !== null && generation === version && stagedCount.value !== null) postVisibleRows();
    if (request === revision) revealSelectedFile();
    // 本文を受け取ったら true(Coreは、Webへ反映した画像の基準をそれで控える)。
    if (await drawn && request === revision) body().scrollTop = 0;
    return true;
  },
  async show(revision, data, render = rendered.value) {
    if (document.body.inert || request !== revision) return false;
    rendered.value = render;
    keptTop = null;
    if (await draw(data) && request === revision) body().scrollTop = 0;
    return true;
  },
  // t の切り替え。本文は取り直さず、スクロール位置も触らない(parliamentの描画・ソースのタブと同じ)。
  // 薄い表示の間と、表示中の要求より新しい選択には効かせない。Coreの状態は次の select・show が運ぶ。
  // 描画とソースの切り替えでCoreの文書の番号が進む。画像の基準のURLも、その番号で作り直して届く。
  // 受け取ったら true。
  async view(render, revision, doc, bases) {
    if (document.body.inert || request !== revision) return false;
    if (doc !== undefined) {
      shownDocument = doc;
      imageBases.value = bases ?? null;
    }
    if (rendered.value === render) return true;
    rendered.value = render;
    // 描画とソースはかたまりを別の物差しで数えるので、現在地を捨てる。本文の縦位置は保つ。
    resetHunks();
    if (!content.value.slow) return true;
    // 待ちの表示の間の t は、最初の t の前の位置を使う(待ちの表示の位置は0)
    keptTop ??= body().scrollTop;
    const top = keptTop;
    if (!await draw(content.value)) return true;
    // mermaidの図が結果を出してDOMへ着くまで待つ。待ちの丈のままの本文で戻すと、位置が切り詰められる。
    // 待つ間に次の描き直しが始まったら、位置はその描き直しが戻す。
    const turn = drawing;
    await drawingsSettled();
    await nextTick();
    if (turn !== drawing) return true;
    keptTop = null;
    body().scrollTop = top;
    return true;
  },
  // 畳んだ区間を開いたあと。本文は描き直さず、畳みだけを計算し直す(スクロール位置はそのまま)。
  // Coreが要求を断ったときも、今の開いた区間で呼ばれ、それで描き直すだけにする。別の文書へは効かせない。
  // 目次から畳んだ節へ飛んだ途中なら、開いて描き直したあとにその見出しへ寄せる。
  async expand(keys, doc, request, heading = true) {
    if (document.body.inert || doc !== shownDocument) return;
    const pending = pendingHeading;
    // Escや別の検索に追い越された展開で、現在読んでいる行を押し下げない。
    const preserve = heading && request !== pending?.request && keys.length > expanded.value.length;
    const position = preserve ? readingPosition() : null;
    expanded.value = keys;
    if (request !== pending?.request) {
      if (position) {
        await nextTick();
        if (doc === shownDocument && pendingHeading === pending) restorePosition(position);
      }
      return;
    }
    // 連打で別の区間が先に開いた場合は、更新後の行で最後のキーの移動先を再判定する。
    // 開いた数が増えたときだけ再試行し、ほかの操作で取り消した移動は再開しない。
    if (pending.step && !keys.includes(pending.key) && keys.length > pending.count) {
      await nextTick();
      if (pendingHeading === pending && doc === shownDocument) gotoHeading(pending.at, pending.step, pending.search);
      return;
    }
    pendingHeading = null;
    if (!keys.includes(pending.key)) return;
    outlineAt.value = pending.at;
    await nextTick();
    if (outlineAt.value === pending.at) scrollToHeading(body(), pending.at);
  },
  // 同じ本文のまま、画像だけを読み直す(未コミット変更で、作業ツリーの画像か比較元が替わった)。
  // 本文は描き直さず、画像のURLの世代だけを替える。別の文書へは効かせない。受け取ったら true。
  images(bases, doc) {
    if (document.body.inert || doc !== shownDocument) return false;
    imageBases.value = bases;
    return true;
  },
  // ほかのGitビューで決めた幅と、読み込み直したページ。掴んでいる間は動かさず、取り消したときの戻り先だけを替える。
  treeWidth(width) {
    if (grip) grip.previous = width;
    else setTreeWidth(width);
  },
  // Gitビューを隠す・ウィンドウから外す・キーでなくなるとき。終わりの知らせが来ないまま掴み続けない。
  cancelDrag() {
    endGrip(true);
  },
  // d・u の半ページは現在地を変えない。
  scroll(pages) {
    const panel = body();
    panel.scrollTop += panel.clientHeight * pages / 2;
  },
  // ]・[ で次・前の変更のかたまりへ。端で止まる。薄い表示の間は効かせない。
  hunk(step) {
    if (document.body.inert) return;
    // 端で止まって移れなくても、見出しへの移動の保留は捨てる(あとから見出しへ引き戻さない)。
    pendingHeading = null;
    gotoHunk(Math.min(cursor.value, jumpTotal.value) + step);
  },
  // 1列か左右か。全Gitビューで共有する値を、ページの読み込み直後と切り替えたときにSwiftが渡す。
  // ソース差分は表示行の番号が並べ方で変わるので、かたまりを数え直し、現在地を捨てる。
  layout(value) {
    if (value !== "split" && value !== "unified") return;
    if (layout.value === value) return;
    // 見出しの位置は1列と左右で共通。栞の位置を初期化する前に、その節も控える。
    const heading = currentOutlineAt(outline.value, outlineCurrent.value);
    layout.value = value;
    sourceHunks.value = [];
    resetHunks();
    outlineAt.value = heading;
  },
  // 画像の見せ方。並べ方と同じく、ページの読み込み直後と切り替えたときにSwiftが渡す。
  // 切り替えに入るときは変更後から見せる。
  imageMode(value) {
    if (value !== "pair" && value !== "highlight" && value !== "flip") return;
    if (imageMode.value === value) return;
    imageMode.value = value;
    flipped.value = false;
  },
  // x。交互に切り替えで変更前と変更後を入れ替える。ほかの見せ方では何もしない。
  flip() {
    if (document.body.inert || imageMode.value !== "flip" || !files[selected.value]) return false;
    const data = content.value;
    if (!showsImage(data) || !comparable(data)) return false;
    flipped.value = !flipped.value;
    return true;
  },
};
