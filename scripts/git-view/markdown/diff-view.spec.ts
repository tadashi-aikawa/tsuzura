import { expect, test } from "vitest";
import {
  changedHunks,
  foldRemovedBlocks,
  foldUnchangedRows,
  frontmatterDiffFields,
  frontmatterValueRows,
  gapCovering,
  inHunk,
  innerRowKey,
  isMarkdownPath,
  markdownSections,
  navigationRows,
  rowsNeedBlockFallback,
} from "./diff-view";
import { frontmatterFields, splitFrontmatter } from "./frontmatter";
import type { BlockStatus, MarkdownDiffBlock } from "./markdown-diff";
import { alignMarkdownBlocks, pairTableRows } from "./markdown-diff";
import { messageBlockEntries } from "./message-tokens";

/** テスト用の最小ブロック。整列の中身は `markdown-diff.spec.ts` の担当なのでコンテナだけ作る */
const line = (status: BlockStatus): MarkdownDiffBlock => ({ status, kind: "line", runs: [] });

test("入れ子の変更は外側のコンテナ1行へ集約し、畳み・移動・目次に反映する", () => {
  const before =
    "## 前の節\n\n> 親\n>> [!note] 外\n>>> [!warning] 内\n>>> ## 内側の見出し\n>>> | 名前 | 状態 |\n>>> | --- | --- |\n>>> | A | todo |\n\n## 後の節\n\n本文\n終わり";
  const after = before.replace("todo", "done");
  const { blocks, spans } = alignMarkdownBlocks(
    messageBlockEntries(before, 5),
    messageBlockEntries(after, 5),
  );
  const at = blocks.findIndex((block) => block.kind === "quote");
  const rows = foldRemovedBlocks(blocks, true, spans);
  const folded = foldUnchangedRows(rows, true);
  expect(blocks[at].status).toBe("modified");
  expect(navigationRows(rows).filter((row) => row.status !== "equal")).toEqual([
    { at, status: "modified" },
  ]);
  expect(changedHunks(folded)).toEqual([{ at, endAt: at, tone: "both" }]);
  expect(folded.some((row) => row.kind === "block" && row.at === at)).toBe(true);
  expect(markdownSections(rows)).toHaveLength(2);
});

test("入れ子の行追加後も外側の消費行数と後続の左右開始行が正しい", () => {
  const before = "> 親\n>> 子\n> 戻る\n後";
  const after = "> 親\n>> 子\n>>> 孫\n> 戻る\n後";
  const { blocks, spans } = alignMarkdownBlocks(
    messageBlockEntries(before, 5),
    messageBlockEntries(after, 8),
  );
  expect(blocks.map((block) => block.status)).toEqual(["modified", "equal"]);
  expect(spans).toEqual([
    { oldLine: 5, oldLines: 3, newLine: 8, newLines: 4 },
    { oldLine: 8, oldLines: 1, newLine: 12, newLines: 1 },
  ]);
});

test("表内の離れた変更は別のかたまりになり、左右と1列で行キーと件数が一致する", () => {
  const before =
    "## 表\n\n| 名前 | 状態 |\n| --- | --- |\n| A | todo |\n| B | todo |\n| C | todo |\n| D | todo |\n| E | todo |";
  const after = before
    .replace("A | todo", "A | done")
    .replace("B | todo", "B | done")
    .replace("E | todo", "E | done");
  const { blocks } = alignMarkdownBlocks(messageBlockEntries(before), messageBlockEntries(after));
  const rows = foldRemovedBlocks(blocks, false);
  const at = blocks.findIndex((block) => block.kind === "table");
  const hunks = changedHunks(rows);
  expect(hunks).toEqual([
    { at: `${at}:1`, endAt: `${at}:2`, tone: "both" },
    { at: `${at}:5`, endAt: `${at}:5`, tone: "both" },
  ]);
  expect(inHunk(hunks[0], innerRowKey(at, 2))).toBe(true);
  expect(inHunk(hunks[0], innerRowKey(at, 3))).toBe(false);
  expect(inHunk(hunks[0], at)).toBe(false);
  expect(changedHunks(foldUnchangedRows(rows, true))).toEqual(hunks);
  const table = blocks[at];
  if (table.kind !== "table") throw new Error("table のはず");
  for (const unified of [false, true]) {
    const displayed = pairTableRows(table, unified);
    expect(
      displayed.map((row, index) => ({ at: innerRowKey(at, index), status: row.status })),
    ).toEqual(navigationRows([rows[at]]));
  }
});

test("表の見出しの変更・行追加は同じ行規則で数え、目次にも追加だけの色を渡す", () => {
  const before = "## 表\n\n| 名前 |\n| --- |\n| A |\n| C |";
  const after = before.replace("| C |", "| B |\n| C |");
  const rows = foldRemovedBlocks(
    alignMarkdownBlocks(messageBlockEntries(before), messageBlockEntries(after)).blocks,
    false,
  );
  expect(changedHunks(rows)).toEqual([{ at: "2:2", endAt: "2:2", tone: "add" }]);
  const headers = foldRemovedBlocks(
    alignMarkdownBlocks(
      messageBlockEntries(before),
      messageBlockEntries(before.replace("名前", "名称")),
    ).blocks,
    false,
  );
  expect(changedHunks(headers)).toEqual([{ at: "2:0", endAt: "2:0", tone: "both" }]);
});

test("表の行キーは10行以上・複数の表でも一意で数値順に比較し、ブロック境界も渡れる", () => {
  const table: MarkdownDiffBlock = {
    kind: "table",
    status: "added",
    header: [{ status: "added", cells: [] }],
    rows: Array.from({ length: 12 }, () => ({ status: "added", cells: [] })),
  };
  const rows = foldRemovedBlocks(
    [line("added"), table, line("added"), table, line("equal")],
    false,
  );
  const keys = navigationRows(rows).map((row) => row.at);
  expect(new Set(keys).size).toBe(keys.length);
  expect(keys).toEqual([
    0,
    ...Array.from({ length: 13 }, (_, index) => `1:${index}` as const),
    2,
    ...Array.from({ length: 13 }, (_, index) => `3:${index}` as const),
    4,
  ]);
  expect(changedHunks(rows)).toEqual([{ at: 0, endAt: "3:12", tone: "add" }]);
  expect(inHunk({ at: "1:2", endAt: "1:10", tone: "add" }, "1:9")).toBe(true);
  expect(inHunk({ at: "1:2", endAt: "1:10", tone: "add" }, "1:11")).toBe(false);
  expect(inHunk({ at: "1:2", endAt: "1:10", tone: "add" }, "2:0")).toBe(false);
});

test("表のブロックが変更なら行が空・全equalでも必ずかたまりとブロックの移動先を残す", () => {
  for (const status of ["modified", "added", "removed"] as const) {
    for (const rows of [[], [{ status: "equal" as const, cells: [] }]]) {
      const table: MarkdownDiffBlock = { kind: "table", status, header: [], rows };
      expect(changedHunks(foldRemovedBlocks([table], false))).toEqual([
        {
          at: 0,
          endAt: 0,
          tone: status === "modified" ? "both" : status === "added" ? "add" : "del",
        },
      ]);
      expect(changedHunks(foldRemovedBlocks([{ ...table, status: "equal" }], false))).toEqual([]);
    }
  }
});

test("コードブロック内の離れた変更は別のかたまりになり、行キーは整列した行の位置を指す", () => {
  const code = Array.from({ length: 30 }, (_, index) => `line ${index}`);
  const before = `## 設定\n\n\`\`\`json\n${code.join("\n")}\n\`\`\`\n\n後`;
  const after = before.replace("line 3\n", "line 3\nadded\n").replace("line 25", "line 25!");
  const { blocks } = alignMarkdownBlocks(messageBlockEntries(before), messageBlockEntries(after));
  const rows = foldRemovedBlocks(blocks, false);
  const at = blocks.findIndex((block) => block.kind === "code");
  const code2 = blocks[at];
  if (code2.kind !== "code") throw new Error("code のはず");
  const changed = code2.lines.flatMap((line, index) => (line.status === "equal" ? [] : [index]));
  expect(changed.map((index) => code2.lines[index])).toEqual([
    { status: "added", text: "added" },
    { status: "removed", text: "line 25" },
    { status: "added", text: "line 25!" },
  ]);
  expect(changedHunks(rows)).toEqual([
    { at: innerRowKey(at, changed[0]), endAt: innerRowKey(at, changed[0]), tone: "add" },
    { at: innerRowKey(at, changed[1]), endAt: innerRowKey(at, changed[2]), tone: "both" },
  ]);
  expect(changedHunks(foldUnchangedRows(rows, true))).toEqual(changedHunks(rows));
});

test("コードブロックのブロックが変更なのに行が全equalなら、ブロック全体を移動先に残す", () => {
  const code: MarkdownDiffBlock = {
    kind: "code",
    status: "modified",
    lines: [{ status: "equal", text: "a" }],
  };
  expect(rowsNeedBlockFallback(code)).toBe(true);
  expect(changedHunks(foldRemovedBlocks([code], false))).toEqual([
    { at: 0, endAt: 0, tone: "both" },
  ]);
  expect(rowsNeedBlockFallback({ ...code, status: "equal" })).toBe(false);
  expect(rowsNeedBlockFallback({ status: "modified", kind: "line", runs: [] })).toBe(false);
});

test("追加されたコードブロックは全行を1つのかたまりにし、削除を畳むと1ブロックに戻る", () => {
  const text = "```\na\nb\nc\n```";
  const added = alignMarkdownBlocks([], messageBlockEntries(text)).blocks;
  expect(changedHunks(foldRemovedBlocks(added, false))).toEqual([
    { at: "0:0", endAt: "0:2", tone: "add" },
  ]);
  const removed = alignMarkdownBlocks(messageBlockEntries(text), []).blocks;
  expect(changedHunks(foldRemovedBlocks(removed, true))).toEqual([
    { at: 0, endAt: 0, tone: "del" },
  ]);
});

test("削除を畳むと表全体は従来の1ブロックになり、部分削除は表内に残る", () => {
  const text = "| 名前 |\n| --- |\n| A |\n| B |\n| C |";
  const removed = alignMarkdownBlocks(messageBlockEntries(text), []).blocks;
  expect(changedHunks(foldRemovedBlocks(removed, false))).toEqual([
    { at: "0:0", endAt: "0:3", tone: "del" },
  ]);
  expect(changedHunks(foldRemovedBlocks(removed, true))).toEqual([
    { at: 0, endAt: 0, tone: "del" },
  ]);
  const partial = alignMarkdownBlocks(
    messageBlockEntries(text),
    messageBlockEntries(text.replace("| B |\n", "")),
  ).blocks;
  expect(changedHunks(foldRemovedBlocks(partial, true))).toEqual([
    { at: "0:2", endAt: "0:2", tone: "del" },
  ]);
});

test("frontmatterを本文から外し、本文がファイルの何行目から始まるかを返す", () => {
  const note = ["---", "type: task", "status: doing", "---", "", "## 内容", "本文"].join("\n");
  expect(splitFrontmatter(note)).toEqual({
    frontmatter: "type: task\nstatus: doing",
    body: "\n## 内容\n本文",
    /* 閉じ `---` は4行目なので、本文の1行目はファイルの5行目 */
    bodyLine: 5,
  });
});

test("閉じ `---` が無ければfrontmatterではない(本文を丸ごと失わない)", () => {
  const text = "---\ntype: task\n本文";
  expect(splitFrontmatter(text)).toEqual({ frontmatter: null, body: text, bodyLine: 1 });
});

test("先頭が `---` でなければ触らない", () => {
  const text = "# 見出し\n---\n本文";
  expect(splitFrontmatter(text)).toEqual({ frontmatter: null, body: text, bodyLine: 1 });
});

test("空のfrontmatterも剥がす(`---` が2行続くだけのノート)", () => {
  expect(splitFrontmatter("---\n---\n本文")).toEqual({
    frontmatter: "",
    body: "本文",
    bodyLine: 3,
  });
});

/**
 * 行番号が**ソースタブと同じ数**を指すことを、frontmatterを剥がす経路ごと固定する
 * (剥がした本文の中で数え直すと、属性表の丈だけ全部の番号がずれる)。
 */
test("行番号はファイルの行番号(frontmatterを剥がしても数え直さない)", () => {
  const note = [
    "---", // 1
    "type: task", // 2
    "---", // 3
    "", // 4
    "## 内容", // 5
    "", // 6
    "本文", // 7
  ].join("\n");
  const { body, bodyLine } = splitFrontmatter(note);
  const entries = messageBlockEntries(body, bodyLine);
  const source = note.split("\n");
  /* 見出しは5行目・本文は7行目。原文のその行を引くと、書かれた字がそのまま出る */
  expect(entries.map((entry) => [entry.line, source[entry.line - 1]])).toEqual([
    [4, ""],
    [5, "## 内容"],
    [6, ""],
    [7, "本文"],
  ]);
});

test("続く行はインデントを落として項目ごとに改行する", () => {
  const fields = frontmatterFields(
    ["type: task", "sessions:", "  - aaa", "  - bbb", "done:"].join("\n"),
  );
  expect(fields.get("type")).toBe("task");
  expect(fields.get("sessions")).toBe("- aaa\n- bbb");
  /* 値が空のキーも「在る」。消えたのか空なのかを潰さない */
  expect(fields.get("done")).toBe("");
});

test("全キーを新しい側の並びで出し、変更種別を区別する", () => {
  const before = ["type: task", "status: doing", "waiting_for: reviewer"].join("\n");
  const after = ["type: task", "status: waiting", "due: 2026-08-30"].join("\n");
  expect(frontmatterDiffFields(before, after)).toEqual([
    { key: "type", old: "task", new: "task", status: "equal" },
    { key: "status", old: "doing", new: "waiting", status: "modified" },
    { key: "waiting_for", old: "reviewer", new: null, status: "removed" },
    { key: "due", old: null, new: "2026-08-30", status: "added" },
  ]);
});

test("frontmatterが片側に無いときは、在る側の全キーが変更になる", () => {
  expect(frontmatterDiffFields(null, "type: task")).toEqual([
    { key: "type", old: null, new: "task", status: "added" },
  ]);
  expect(frontmatterDiffFields("type: task", null)).toEqual([
    { key: "type", old: "task", new: null, status: "removed" },
  ]);
  expect(frontmatterDiffFields(null, null)).toEqual([]);
});

test("同じfrontmatterでも全キーを出し、空値は欠けたキーと区別する", () => {
  const text = "type: task\nstatus: doing";
  expect(frontmatterDiffFields(text, text)).toEqual([
    { key: "type", old: "task", new: "task", status: "equal" },
    { key: "status", old: "doing", new: "doing", status: "equal" },
  ]);
  expect(frontmatterDiffFields("done:", "done: ")).toEqual([
    { key: "done", old: "", new: "", status: "equal" },
  ]);
});

test("リスト項目の追加・削除を改行を保った値として出す", () => {
  expect(frontmatterDiffFields("sessions:\n  - aaa", "sessions:\n  - aaa\n  - bbb")).toEqual([
    { key: "sessions", old: "- aaa", new: "- aaa\n- bbb", status: "modified" },
  ]);
  expect(frontmatterDiffFields("sessions:\n  - aaa\n  - bbb", "sessions:\n  - aaa")).toEqual([
    { key: "sessions", old: "- aaa\n- bbb", new: "- aaa", status: "modified" },
  ]);
});

test("リストのインデントだけの変更は差分にしない", () => {
  expect(
    frontmatterDiffFields("sessions:\n  - aaa\n  - bbb", "sessions:\n    - aaa\n - bbb"),
  ).toEqual([{ key: "sessions", old: "- aaa\n- bbb", new: "- aaa\n- bbb", status: "equal" }]);
});

test("リストは共通行を残し、追加・削除行だけを元の位置で示す", () => {
  const rows = (oldText: string, newText: string) =>
    frontmatterValueRows(frontmatterDiffFields(oldText, newText)[0]).map((row) => [
      row.status,
      row.text,
    ]);
  expect(rows("sessions:\n  - aaa", "sessions:\n  - aaa\n  - bbb")).toEqual([
    ["equal", "- aaa"],
    ["added", "- bbb"],
  ]);
  expect(rows("sessions:\n  - aaa\n  - bbb", "sessions:\n  - aaa")).toEqual([
    ["equal", "- aaa"],
    ["removed", "- bbb"],
  ]);
  expect(rows("items:\n  - aaa\n  - bbb\n  - ccc", "items:\n  - aaa\n  - xxx\n  - ccc")).toEqual([
    ["equal", "- aaa"],
    ["removed", "- bbb"],
    ["added", "- xxx"],
    ["equal", "- ccc"],
  ]);
});

test("スカラーとリストの変化も行で整列し、スカラー同士は文字差分を残す", () => {
  const rows = (oldText: string, newText: string) =>
    frontmatterValueRows(frontmatterDiffFields(oldText, newText)[0]);
  expect(
    rows("value: aaa", "value: aaa\n  - bbb").map(({ status, text }) => [status, text]),
  ).toEqual([
    ["equal", "aaa"],
    ["added", "- bbb"],
  ]);
  expect(
    rows("value: aaa\n  - bbb", "value: aaa").map(({ status, text }) => [status, text]),
  ).toEqual([
    ["equal", "aaa"],
    ["removed", "- bbb"],
  ]);
  const scalar = rows("status: doing", "status: done");
  expect(scalar.map(({ status }) => status)).toEqual(["removed", "added"]);
  expect(scalar[0].runs.some((run) => run.changed)).toBe(true);
  expect(scalar[1].runs.some((run) => run.changed)).toBe(true);
});

test("インデントだけが違うリストには行の印を付けない", () => {
  const field = frontmatterDiffFields("items:\n  - aaa\n  - bbb", "items:\n    - aaa\n - bbb")[0];
  expect(frontmatterValueRows(field).map((row) => row.status)).toEqual(["equal", "equal"]);
});

test("削除キーは旧側の隣接位置へ差し込み、連続した削除の順も保つ", () => {
  const oldText = "first: 1\nremoved1: a\nremoved2: b\nlast: 2";
  const newText = "last: 2\nnew: 3\nfirst: 1";
  expect(frontmatterDiffFields(oldText, newText).map((field) => field.key)).toEqual([
    "last",
    "new",
    "first",
    "removed1",
    "removed2",
  ]);
  expect(frontmatterDiffFields("removed: x\nkept: y", "kept: y").map((field) => field.key)).toEqual(
    ["removed", "kept"],
  );
});

test("畳まない設定では、ブロックがそのままの順で出る", () => {
  const blocks = [line("equal"), line("removed"), line("added")];
  expect(foldRemovedBlocks(blocks, false)).toEqual([
    { kind: "block", at: 0, block: blocks[0], span: null },
    { kind: "block", at: 1, block: blocks[1], span: null },
    { kind: "block", at: 2, block: blocks[2], span: null },
  ]);
});

test("連続する削除は1行に畳み、件数を残す", () => {
  const blocks = [line("equal"), line("removed"), line("removed"), line("added"), line("removed")];
  expect(foldRemovedBlocks(blocks, true)).toEqual([
    { kind: "block", at: 0, block: blocks[0], span: null },
    { kind: "folded", at: 1, count: 2, span: null, heading: false },
    { kind: "block", at: 3, block: blocks[3], span: null },
    { kind: "folded", at: 4, count: 1, span: null, heading: false },
  ]);
});

test("消えた見出しは手前の削除に混ぜない(節の切れ目を1行の中に埋めない)", () => {
  const blocks = [line("removed"), head("removed", "消えた節"), line("removed")];
  expect(foldRemovedBlocks(blocks, true).map((row) => [row.at, row.kind])).toEqual([
    [0, "folded"],
    /* 見出しから新しい1行が起きるので、続く削除はそちらへまとまる */
    [1, "folded"],
  ]);
  expect(foldRemovedBlocks(blocks, true)[1]).toMatchObject({ count: 2, heading: true });
});

test("畳んだ削除の位置は、先頭の番号と合計の丈で名乗る", () => {
  const blocks = [line("removed"), line("removed"), line("equal")];
  const spans = [
    { oldLine: 5, newLine: null, oldLines: 1, newLines: 0 },
    /* 2つ目は3行のコード塊。合計は 1 + 3 = 4行が視界から外れる */
    { oldLine: 6, newLine: null, oldLines: 3, newLines: 0 },
    { oldLine: 9, newLine: 5, oldLines: 1, newLines: 1 },
  ];
  expect(foldRemovedBlocks(blocks, true, spans)[0]).toEqual({
    kind: "folded",
    at: 0,
    count: 2,
    heading: false,
    span: { oldLine: 5, newLine: null, oldLines: 4, newLines: 0 },
  });
});

test("変更のある行だけが移動の対象になる(畳んだ削除も1つと数える)", () => {
  const blocks = [line("equal"), line("modified"), line("equal"), line("removed")];
  expect(changedHunks(foldRemovedBlocks(blocks, false)).map((hunk) => hunk.at)).toEqual([1, 3]);
  expect(changedHunks(foldRemovedBlocks(blocks, true)).map((hunk) => hunk.at)).toEqual([1, 3]);
});

test("連続する変更は1つのかたまりとして数える(行ごとに数えない)", () => {
  const blocks = [
    line("added"),
    line("added"),
    line("added"),
    line("equal"),
    line("modified"),
    line("equal"),
  ];
  /* 3行の追加は「1箇所」。行で数えていた頃はここが 4 だった */
  expect(changedHunks(foldRemovedBlocks(blocks, false))).toEqual([
    { at: 0, endAt: 2, tone: "add" },
    { at: 4, endAt: 4, tone: "both" },
  ]);
});

test("かたまりの色は、中に居る行の増減を足し合わせる", () => {
  const blocks = [line("removed"), line("added"), line("equal"), line("removed")];
  expect(changedHunks(foldRemovedBlocks(blocks, false))).toEqual([
    /* 削除の直後に追加が続けば、そのかたまりは両方の色を持つ */
    { at: 0, endAt: 1, tone: "both" },
    { at: 3, endAt: 3, tone: "del" },
  ]);
});

test("畳んだ削除は削除のかたまりとして数える(隣の変更と地続きにする)", () => {
  const blocks = [line("removed"), line("removed"), line("added"), line("equal")];
  expect(changedHunks(foldRemovedBlocks(blocks, true))).toEqual([
    { at: 0, endAt: 2, tone: "both" },
  ]);
});

test("`equal` しか無ければかたまりは1つも出ない", () => {
  expect(changedHunks(foldRemovedBlocks([line("equal"), line("equal")], false))).toEqual([]);
  expect(changedHunks([])).toEqual([]);
});

test("栞は、いま居るかたまりの両端の間にある行すべてに出る", () => {
  const hunk = { at: 2, endAt: 4, tone: "add" } as const;
  expect([0, 1, 2, 3, 4, 5].map((at) => inHunk(hunk, at))).toEqual([
    false,
    false,
    true,
    true,
    true,
    false,
  ]);
});

test("栞を出すかたまりが無ければ、どの行にも栞は出ない", () => {
  expect(inHunk(null, 0)).toBe(false);
});

test("畳んだ削除で番号が飛んでも、栞は続きの行に出る", () => {
  const blocks = [line("removed"), line("removed"), line("added"), line("equal")];
  /* 畳むと行は `at: 0`(2件ぶん)と `at: 2` の2つ。かたまりは 0..2 で、間の 1 は行として存在しない */
  const hunk = changedHunks(foldRemovedBlocks(blocks, true))[0];
  expect(foldRemovedBlocks(blocks, true).map((row) => inHunk(hunk, row.at))).toEqual([
    true,
    true,
    false,
  ]);
});

/* ---- 変更の無い節を畳む(`foldUnchangedRows`。既定ON) ---- */

/** 畳み前の行(削除の畳みを掛けない素の並び) */
const plainRows = (blocks: readonly MarkdownDiffBlock[]) => foldRemovedBlocks(blocks, false);

/** 見出しのブロック。レベルは畳みに効かない(節は次の見出しで切れる)ので既定は `##` */
const head = (status: BlockStatus, text: string, level = 2): MarkdownDiffBlock => ({
  status,
  kind: "heading",
  level,
  runs: [{ mark: "equal", tokens: [{ kind: "text", text }] }],
});

/** 行の並びを `at`(バーは `gap:at:節数:行数`)の1行へ均す */
const shape = (rows: readonly ReturnType<typeof plainRows>[number][]): (string | number)[] =>
  rows.map((row) =>
    row.kind === "gap" ? `gap:${row.at}:${row.sections}:${row.lines}` : `${row.kind}:${row.at}`,
  );

test("トグルがOFFなら、行は1つも畳まれない", () => {
  const blocks = [...Array(20)].map(() => line("equal"));
  blocks[10] = line("added");
  expect(foldUnchangedRows(plainRows(blocks), false)).toEqual(plainRows(blocks));
});

test("変更を含む節は丸ごと描き、変更の無い節を畳む", () => {
  const blocks = [
    head("equal", "変わった節"),
    line("equal"),
    line("added"),
    line("equal"),
    head("equal", "変わらない節"),
    line("equal"),
    line("equal"),
    line("equal"),
  ];
  /* 変更が節の途中にあっても、その節は先頭の見出しから末尾まで丸ごと出る */
  expect(shape(foldUnchangedRows(plainRows(blocks), true))).toEqual([
    "block:0",
    "block:1",
    "block:2",
    "block:3",
    "gap:4:1:0",
  ]);
});

test("連続する変更の無い節は1本のバーへまとめ、節の数と行数を名乗る", () => {
  const blocks = [
    head("equal", "A"),
    line("equal"),
    head("equal", "B"),
    line("equal"),
    head("equal", "C"),
    line("added"),
  ];
  const spans = blocks.map((_, at) => ({
    oldLine: at + 1,
    newLine: at + 1,
    /* 2番目の節の本文は3行のコード塊。行数は原文どおり数える */
    oldLines: at === 3 ? 3 : 1,
    newLines: at === 3 ? 3 : 1,
  }));
  const rows = foldUnchangedRows(foldRemovedBlocks(blocks, false, spans), true);
  /* 2節ぶん(見出し2 + 本文2、うち1つが3行)= 6行が1本のバーに隠れる */
  expect(shape(rows)).toEqual(["gap:0:2:6", "block:4", "block:5"]);
});

test("変更が1つも無いファイルは丸ごと畳む(節がいくつ在ってもバーは1本)", () => {
  /* 冒頭の1行 + 見出しの節2つ = 3節。全部が変更なしなので1本のバーへ潰れる */
  const blocks = [
    line("equal"),
    head("equal", "A"),
    line("equal"),
    head("equal", "B"),
    line("equal"),
  ];
  expect(foldUnchangedRows(plainRows(blocks), true)).toEqual([
    { kind: "gap", at: 0, count: 5, sections: 3, lines: 0 },
  ]);
});

test("見出しが1つも無い短い文書は、変更が在れば丸ごと描く(冒頭も1つの節)", () => {
  const blocks = [...Array(30)].map(() => line("equal"));
  blocks[15] = line("added");
  expect(foldUnchangedRows(plainRows(blocks), true)).toEqual(plainRows(blocks));
});

test("画面1枚に収まらない節は、中でも変更の前後だけを残す", () => {
  /* 見出し + 本文60行 = 61ブロックで上限(40)を超える。変更は末尾寄りの1つだけ */
  const blocks = [head("equal", "長い節"), ...[...Array(60)].map(() => line("equal"))];
  blocks[40] = line("added");
  const rows = foldUnchangedRows(plainRows(blocks), true);
  /* 残るのは見出し(0)と 34〜46(変更の前後6ブロック)。バーは節ではないので `sections: 0` */
  expect(shape(rows)).toEqual([
    "block:0",
    "gap:1:0:0",
    ...[34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46].map((at) => `block:${at}`),
    "gap:47:0:0",
  ]);
});

/** 上限を超える節1つだけの文書。`at` を渡すとそこが変更になる */
const bigSection = (at: number, size = 61) => {
  const blocks = [head("equal", "長い節"), ...[...Array(size - 1)].map(() => line("equal"))];
  blocks[at] = line("added");
  return blocks;
};

test("大きな節の先頭の変更でも、見出しと前後だけが残る", () => {
  /* 変更が見出しの直後 ── 前へ伸ばす余地が無くても、後ろの6ブロックは残る */
  const rows = foldUnchangedRows(plainRows(bigSection(1)), true);
  expect(shape(rows).slice(0, 3)).toEqual(["block:0", "block:1", "block:2"]);
  expect(shape(rows).at(-1)).toBe("gap:8:0:0");
});

test("大きな節の末尾の変更でも、節の外へはみ出さない", () => {
  const rows = foldUnchangedRows(plainRows(bigSection(60)), true);
  /* 末尾(60)の後ろは節の端なので、最後の行は 60 で止まる */
  expect(shape(rows).at(-1)).toBe("block:60");
  expect(shape(rows)[0]).toBe("block:0");
});

test("節の中のバーが2本あれば、押した1本だけが開く", () => {
  /* 変更が2つ離れて在るので、間と両端でバーが3本立つ */
  const blocks = bigSection(10, 81);
  blocks[60] = line("added");
  const rows = plainRows(blocks);
  const gaps = foldUnchangedRows(rows, true).filter((row) => row.kind === "gap");
  expect(gaps.length).toBeGreaterThan(1);
  const opened = foldUnchangedRows(rows, true, new Set([gaps[1].at]));
  /* 開いたバーだけが本文へ戻り、他のバーはそのまま */
  expect(opened.filter((row) => row.kind === "gap").map((row) => row.at)).toEqual(
    gaps.filter((gap) => gap.at !== gaps[1].at).map((gap) => gap.at),
  );
});

test("節の中のバーも、隠した行のキーで引ける(目次からの着地)", () => {
  const rows = plainRows(bigSection(10, 81));
  const viewRows = foldUnchangedRows(rows, true);
  const gap = viewRows.find((row) => row.kind === "gap");
  if (gap?.kind !== "gap") throw new Error("gap のはず");
  /* バーが飲み込んだ範囲の中の行は、そのバーのキーを返す */
  expect(gapCovering(rows, viewRows, gap.at)).toBe(gap.at);
  expect(gapCovering(rows, viewRows, gap.at + gap.count - 1)).toBe(gap.at);
  /* 描かれている行(見出し)はバーに属さない */
  expect(gapCovering(rows, viewRows, 0)).toBeNull();
});

test("節の中で畳んでも `変更 m/n` は同じ数を数える", () => {
  const blocks = bigSection(10, 81);
  blocks[60] = line("added");
  const rows = plainRows(blocks);
  expect(changedHunks(foldUnchangedRows(rows, true))).toEqual(changedHunks(rows));
});

test("上限ちょうどの節は丸ごと描く(境目で切り替わる)", () => {
  const fill = (size: number) => {
    const blocks = [head("equal", "節"), ...[...Array(size - 1)].map(() => line("equal"))];
    blocks[1] = line("added");
    return foldUnchangedRows(plainRows(blocks), true);
  };
  /* 40ブロックまでは丸ごと。41になると中でも畳む */
  expect(fill(40).every((row) => row.kind === "block")).toBe(true);
  expect(fill(41).some((row) => row.kind === "gap")).toBe(true);
});

test("畳んでも1〜2ブロックしか減らないなら畳まない(本文のままにする)", () => {
  /* 変更の無い節が見出し + 本文1行の2ブロックだけ ── バーに化けさせない */
  const blocks = [
    head("equal", "変わった節"),
    line("added"),
    head("equal", "短い節"),
    line("equal"),
    head("equal", "また変わった節"),
    line("modified"),
  ];
  expect(foldUnchangedRows(plainRows(blocks), true).map((row) => row.kind)).toEqual([
    "block",
    "block",
    "block",
    "block",
    "block",
    "block",
  ]);
});

test("テーブルは1ブロックなので、途中で畳まれることが起きない", () => {
  const table: MarkdownDiffBlock = { status: "equal", kind: "table", header: [], rows: [] };
  const blocks = [
    line("added"),
    head("equal", "表の節"),
    ...[...Array(5)].map(() => line("equal")),
  ];
  blocks[4] = table;
  const rows = foldUnchangedRows(plainRows(blocks), true);
  /* 畳んだ節(1〜6)にテーブルが丸ごと入り、描かれる行にテーブルの一部は残らない */
  expect(rows).toEqual([
    { kind: "block", at: 0, block: blocks[0], span: null },
    { kind: "gap", at: 1, count: 6, sections: 1, lines: 0 },
  ]);
});

test("変更を含む巨大なブロックはそのまま描く(丈では畳まない)", () => {
  const bigTable: MarkdownDiffBlock = {
    status: "modified",
    kind: "table",
    header: [],
    rows: [...Array(200)].map(() => ({ status: "modified" as const, cells: [] })),
  };
  const blocks = [head("equal", "節"), ...[...Array(5)].map(() => line("equal")), bigTable];
  const rows = foldUnchangedRows(plainRows(blocks), true);
  expect(rows.at(-1)).toEqual({ kind: "block", at: 6, block: bigTable, span: null });
});

test("畳んだ削除は変更なので、その節は丸ごと描かれる", () => {
  const blocks = [
    head("equal", "消えた本文のある節"),
    line("equal"),
    line("removed"),
    line("removed"),
    line("equal"),
    head("equal", "変わらない節"),
    ...[...Array(4)].map(() => line("equal")),
  ];
  const rows = foldUnchangedRows(foldRemovedBlocks(blocks, true), true);
  expect(shape(rows)).toEqual(["block:0", "block:1", "folded:2", "block:4", "gap:5:1:0"]);
});

test("消えた節が畳まれても、手前の変更の無い節は畳まれたまま", () => {
  /* 「削除を畳む」がONでも、消えた見出しは節を切る ── 手前の節を巻き込ませない */
  const blocks = [
    head("equal", "変わらない節"),
    ...[...Array(4)].map(() => line("equal")),
    head("removed", "消えた節"),
    line("removed"),
    line("removed"),
  ];
  const rows = foldRemovedBlocks(blocks, true);
  expect(shape(foldUnchangedRows(rows, true))).toEqual(["gap:0:1:0", "folded:5"]);
});

test("押して開いた区間は、その区間だけが本文へ戻る", () => {
  const blocks = [
    ...[...Array(9)].map(() => line("equal")),
    head("equal", "変わった節"),
    line("added"),
  ];
  const folded = foldUnchangedRows(plainRows(blocks), true);
  expect(folded[0]).toEqual({ kind: "gap", at: 0, count: 9, sections: 1, lines: 0 });
  const opened = foldUnchangedRows(plainRows(blocks), true, new Set([0]));
  expect(opened).toEqual(plainRows(blocks));
});

test("目次と畳みは同じ節の切り方を使う(境界が食い違わない)", () => {
  const blocks = [
    line("equal"),
    head("equal", "A"),
    line("equal"),
    line("equal"),
    head("equal", "B", 3),
    line("added"),
  ];
  const rows = plainRows(blocks);
  /* 節の境目は見出しの行そのもの。`###` も `##` の節を閉じる(レベルは見ない) */
  expect(markdownSections(rows).map((section) => [section.head, section.from, section.to])).toEqual(
    [
      [null, 0, 1],
      [1, 1, 4],
      [4, 4, 6],
    ],
  );
  /* 畳みが残す行は、変更を含む節(`B`)の範囲とちょうど一致する */
  expect(shape(foldUnchangedRows(rows, true))).toEqual(["gap:0:2:0", "block:4", "block:5"]);
});

test("畳んでも `変更 m/n` は同じ数を数える(畳んだ区間に変更は入らない)", () => {
  const blocks = [...Array(20)].map(() => line("equal"));
  blocks[2] = line("added");
  blocks[15] = line("modified");
  const rows = plainRows(blocks);
  expect(changedHunks(foldUnchangedRows(rows, true))).toEqual(changedHunks(rows));
});

test("描画差分を出すのは `.md` と `.markdown` の拡張子だけ", () => {
  expect(isMarkdownPath("docs/foo.md")).toBe(true);
  expect(isMarkdownPath("README.MD")).toBe(true);
  expect(isMarkdownPath("notes/a.markdown")).toBe(true);
  /* `.mdx` はJSXを混ぜる別の言語。通すとタグが地の文として出る */
  expect(isMarkdownPath("docs/a.mdx")).toBe(false);
  expect(isMarkdownPath("packages/web/src/App.vue")).toBe(false);
  /* 名前に `md` が入るだけのファイルを巻き込まない */
  expect(isMarkdownPath("scripts/markdown.ts")).toBe(false);
});
