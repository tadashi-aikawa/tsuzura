// 左右の行は DOM 上では交互に並ぶ。逆向きのドラッグでも、始めた側の本文だけを読む。
function side(node) {
  const element = node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement;
  const cell = element.closest("td[data-side], .is-side-old, .is-side-new, .mdd-row > .mdd-body");
  if (!cell) return null;
  if (cell.dataset.side) return cell.dataset.side;
  if (cell.classList.contains("is-side-old")) return "old";
  if (cell.classList.contains("is-side-new")) return "new";
  return cell.matches(".is-split .mdd-body:not(:last-child)") ? "old" : "new";
}

// 選択の両端が印の中にあっても判別できるよう、元の要素をたどる。
const decorations = [
  "[data-newline-symbol]", "[data-no-newline-at-end-of-file-symbol]",
  ".sr-only", ".tok-image-mark", ".msg-footnote-number > span",
  ".bullet-mark:has(.task-check:not(.after-marker))",
].join(",");

function selectedPartText(part, range) {
  let text = "";
  let previousItem = null;
  function visit(node, item) {
    if (!range.intersectsNode(node)) return;
    if (node.nodeType === Node.TEXT_NODE) {
      const start = node === range.startContainer ? range.startOffset : 0;
      const end = node === range.endContainer ? range.endOffset : node.length;
      const value = node.data.slice(start, end);
      if (!value) return;
      if (item !== previousItem && text && !text.endsWith("\n")) text += "\n";
      text += value;
      previousItem = item;
    } else if (node.nodeType === Node.ELEMENT_NODE && !node.matches(decorations)) {
      if (node.matches("br")) text += "\n";
      if (node.classList.contains("html-li")) item = node;
      for (const child of node.childNodes) visit(child, item);
    }
  }
  visit(part, null);
  return text;
}

export function selectedDiffText(panel) {
  const selection = window.getSelection();
  if (!selection || selection.isCollapsed || !panel?.contains(selection.anchorNode)) return "";
  const range = selection.getRangeAt(0);
  let column = side(selection.anchorNode);
  // 行番号、差分の印、展開ボタンを含まない本文だけを選び、色付けの境目はつなぐ。
  const parts = panel.querySelectorAll([
    ".src .diff-line-syntax-raw", ".src .diff-line-content-raw",
    ".mdd .msg-line", ".mdd .msg-callout-title", ".mdd .msg-footnote-number",
    ".mdd .mdd-code-line:not(.is-absent, .is-fold)", ".mdd .mdd-cell:not(.is-absent) > .mdd-cell-body",
    ".mdd .msg-table :is(td, th)", ".mdd-meta dt", ".mdd-meta .meta-value > :not(.meta-sign, .meta-empty)",
  ].join(","));
  const result = [];
  let previous;
  for (const part of parts) {
    if (!range.intersectsNode(part)) continue;
    const current = side(part);
    column ??= current;
    if (current && current !== column) continue;
    const row = part.closest(".mdd-tr, tr:not(.diff-line), .meta-value");
    if (result.length) result.push(row && row === previous ? (row.matches(".meta-value") ? "" : "\t") : "\n");
    result.push(selectedPartText(part, range));
    previous = row;
  }
  return result.join("");
}
