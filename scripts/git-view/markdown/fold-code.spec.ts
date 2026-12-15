import { describe, expect, test } from "vitest";
import { type MarkdownDiffRow, navigationRows } from "./diff-view";
import { codeFoldKey, foldDiffRows } from "./fold-code";
import { alignMarkdownDiff, viewMarkdownDiff } from "./render-diff";

const lines = (count: number, line: (i: number) => string) =>
  Array.from({ length: count }, (_, i) => line(i)).join("\n");

const aligned = (before: string, after: string) => {
  const value = alignMarkdownDiff(before, after);
  if (value.limit !== undefined) throw new Error(value.limit);
  return value;
};

const codeRow = (rows: readonly MarkdownDiffRow[]) => {
  const row = rows.find((item) => item.kind === "block" && item.block.kind === "code");
  if (row?.kind !== "block" || row.block.kind !== "code") throw new Error("コードブロックがありません");
  return row as MarkdownDiffRow & { kind: "block"; block: { kind: "code" } };
};

describe("コードブロックの中の畳み", () => {
  const code = (count: number, changed?: number) =>
    `\`\`\`\n${lines(count, (i) => (i === changed ? `changed ${i}` : `line ${i}`))}\n\`\`\``;

  test("変わった行の前後6行を残し、前後を1本ずつのバーへ畳む", () => {
    const value = aligned(code(100), code(100, 50));
    const row = codeRow(foldDiffRows(value.rows, new Set()));
    const folds = row.block.lines.filter((line) => line.fold);
    expect(folds.map((line) => line.fold?.count)).toEqual([44, 43]);
    /* 削除と追加の2行と、前後6行ずつ */
    expect(row.block.lines.filter((line) => !line.fold)).toHaveLength(14);
    expect(folds[0]?.fold?.key).toBe(codeFoldKey(row.at, 0));
  });

  test("開いた区間のキーを渡すと、その区間だけを本文のまま描く", () => {
    const value = aligned(code(100), code(100, 50));
    const first = codeRow(foldDiffRows(value.rows, new Set())).block.lines.find((line) => line.fold);
    const opened = codeRow(foldDiffRows(value.rows, new Set([first?.fold?.key ?? ""])));
    expect(opened.block.lines.filter((line) => line.fold).map((line) => line.fold?.count)).toEqual([43]);
    expect(opened.block.lines[0]).toEqual({ status: "equal", text: "line 0", origin: 0 });
  });

  /* 2段目のレビュー(2周目)の9: 変更区間のキーは、畳む前の行で名指す */
  test("畳んだあとも、変更区間のキーは畳む前の行のまま", () => {
    const value = aligned(code(100), code(100, 50));
    const changedKeys = (rows: readonly MarkdownDiffRow[]) =>
      navigationRows(rows)
        .filter((row) => row.status !== "equal")
        .map((row) => row.at);
    const before = changedKeys(value.rows);
    expect(before).toEqual(["0:50", "0:51"]);
    expect(changedKeys(foldDiffRows(value.rows, new Set()))).toEqual(before);
    const folds = codeRow(foldDiffRows(value.rows, new Set())).block.lines.filter((line) => line.fold);
    expect(changedKeys(foldDiffRows(value.rows, new Set([folds[0]?.fold?.key ?? ""])))).toEqual(before);
  });

  test("整列した行が40行以下のコードブロックは畳まない", () => {
    /* 変わった1行は削除と追加の2行になるので、39行のコードは40行に並ぶ */
    const value = aligned(code(39), code(39, 20));
    const row = codeRow(foldDiffRows(value.rows, new Set()));
    expect(row.block.lines.some((line) => line.fold)).toBe(false);
  });

  test("畳む前の行は書き換えない", () => {
    const value = aligned(code(100), code(100, 50));
    const before = JSON.stringify(value.rows);
    foldDiffRows(value.rows, new Set());
    expect(JSON.stringify(value.rows)).toBe(before);
  });
});

describe("節の畳み", () => {
  const note = (changed: boolean) =>
    lines(20, (i) => `## 節 ${i}\n\n本文 ${i}${changed && i === 10 ? " 変更" : ""}\n`);

  test("変更の無い節を畳み、キーは区間の先頭のブロックの at", () => {
    const value = aligned(note(false), note(true));
    const rows = foldDiffRows(value.rows, new Set());
    const gaps = rows.filter((row) => row.kind === "gap");
    expect(gaps).toHaveLength(2);
    const opened = foldDiffRows(value.rows, new Set([String(gaps[0]?.at)]));
    expect(opened.filter((row) => row.kind === "gap")).toHaveLength(1);
  });

  test("コードブロックの中の畳みのキーは節の畳みのキーと重ならない", () => {
    expect(codeFoldKey(3, 0)).toBe("3:0");
    expect(/^\d+$/.test(codeFoldKey(3, 0))).toBe(false);
  });
});

describe("開くと描く要素の数の上限を超える区間", () => {
  test("3万行のコードブロックの畳んだ区間は、開くと上限を超える", () => {
    const before = `\`\`\`ts\n${lines(30_000, (i) => `const value${i} = ${i};`)}\n\`\`\``;
    const value = aligned(before, before.replace("value15000 = 15000", "value15000 = 15001"));
    const view = viewMarkdownDiff(value);
    if (!view) throw new Error("畳んだ形が上限を超えています");
    const fold = codeRow(view.rows).block.lines.find((line) => line.fold);
    expect(fold?.fold?.count).toBeGreaterThan(14_000);
    expect(viewMarkdownDiff(value, { expanded: new Set([fold?.fold?.key ?? ""]) })).toBeNull();
  });
});
