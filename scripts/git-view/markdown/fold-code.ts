/**
 * 変更の無い区間の畳み。TSUZURAで足した部品で、節の畳みはparliamentの `foldUnchangedRows` をそのまま使う。
 *
 * ## 開いた区間はキーで名指す
 *
 * 開いた区間はCoreの `GitViewState` が文字列のキーの集合で持ち、Webは受け取った集合で描くだけ
 * (選択とキー解釈はCore、Webは描くだけ、というフェーズ1の決まり)。
 *
 * - 節をまたぐ畳み(`gap` の行)は、parliamentと同じく区間の先頭のブロックの `at` を十進の字にしたもの
 * - コードブロックの中の畳みは `at:行の添字`。`:` を含むので、節の畳みのキーとは重ならない
 *
 * ## コードブロックの中も畳む(parliamentに無い)
 *
 * parliamentはコードブロックを1つのブロックとして扱い、中を畳まない。節の畳みは節の中のブロックを
 * 数えるので、3万行のコードブロックの1行だけが変わっても、その1ブロックを丸ごと描く。
 * TSUZURAは描く要素の数に上限(`MARKDOWN_DIFF_ELEMENTS`)を置くので、そのままでは描画差分を出せない。
 *
 * そこで、大きすぎる節の中と同じ規則をコードブロックの行へも当てる。`MAX_SECTION_BLOCKS` を超える行の
 * コードブロックは、変わった行の前後 `INNER_CONTEXT` 行だけを残し、`MIN_FOLDED_BLOCKS` 行以上
 * 続く変更の無い行を1本のバーへ畳む。数はどちらも節の畳みと同じ値を使う。
 * 本文直下のコードブロックだけが対象で、引用やコールアウトの中のコードブロックは畳まない
 * (そこは `MarkdownDiffFace` が1つの箱として描く)。
 */
import {
  foldUnchangedRows,
  INNER_CONTEXT,
  type MarkdownDiffRow,
  MAX_SECTION_BLOCKS,
  MIN_FOLDED_BLOCKS,
} from "./diff-view";
import type { DiffCodeLine } from "./markdown-diff";

/** コードブロックの中の畳みのキー */
export const codeFoldKey = (at: number, from: number): string => `${at}:${from}`;

/** コードブロックの行を畳む。畳むに値しないときは渡された配列をそのまま返す */
const foldCodeLines = (
  at: number,
  lines: readonly DiffCodeLine[],
  expanded: ReadonlySet<string>,
): readonly DiffCodeLine[] => {
  if (lines.length <= MAX_SECTION_BLOCKS) return lines;
  const keep = lines.map(() => false);
  lines.forEach((line, index) => {
    if (line.status === "equal") return;
    const to = Math.min(lines.length - 1, index + INNER_CONTEXT);
    for (let near = Math.max(0, index - INNER_CONTEXT); near <= to; near += 1) keep[near] = true;
  });
  const out: DiffCodeLine[] = [];
  let index = 0;
  let folded = false;
  while (index < lines.length) {
    if (keep[index]) {
      out.push({ ...lines[index], origin: index });
      index += 1;
      continue;
    }
    let end = index;
    while (end < lines.length && !keep[end]) end += 1;
    const key = codeFoldKey(at, index);
    if (end - index < MIN_FOLDED_BLOCKS || expanded.has(key)) {
      for (let line = index; line < end; line += 1) out.push({ ...lines[line], origin: line });
    } else {
      out.push({ status: "equal", text: "", fold: { key, count: end - index }, origin: index });
      folded = true;
    }
    index = end;
  }
  return folded ? out : lines;
};

/**
 * 変更の無い区間を畳んだ行。節の畳み(`foldUnchangedRows`)のあとで、本文直下の
 * コードブロックの中を畳む。`expanded` はCoreが持つ開いた区間のキー。
 */
export const foldDiffRows = (
  rows: readonly MarkdownDiffRow[],
  expanded: ReadonlySet<string>,
): MarkdownDiffRow[] => {
  const sections = new Set<number>();
  for (const key of expanded) if (/^\d+$/.test(key)) sections.add(Number(key));
  const folded = foldUnchangedRows(rows, true, sections);
  for (let index = 0; index < folded.length; index += 1) {
    const row = folded[index];
    if (row.kind !== "block" || row.block.kind !== "code") continue;
    const lines = foldCodeLines(row.at, row.block.lines, expanded);
    if (lines !== row.block.lines) folded[index] = { ...row, block: { ...row.block, lines: [...lines] } };
  }
  return folded;
};
