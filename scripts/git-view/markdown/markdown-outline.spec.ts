// parliamentの `markdown-outline.spec.ts` を写した。TSUZURA: テストの実行はvitestで行う
import { expect, test } from "vitest";
import { foldRemovedBlocks, foldUnchangedRows, gapCovering } from "./diff-view";
import {
  alignMarkdownBlocks,
  type BlockStatus,
  type MarkdownDiffBlock,
  type MarkedRun,
} from "./markdown-diff";
import { currentOutlineAt, outlineItems, outlineTitle } from "./markdown-outline";
import { messageBlockEntries } from "./message-tokens";

/** 1つの印だけを持つ run。行内の差分そのものは `markdown-diff.spec.ts` の担当 */
const run = (mark: MarkedRun["mark"], text: string): MarkedRun => ({
  mark,
  tokens: [{ kind: "text", text }],
});

const heading = (status: BlockStatus, level: number, ...runs: MarkedRun[]): MarkdownDiffBlock => ({
  status,
  kind: "heading",
  level,
  runs,
});

const line = (status: BlockStatus): MarkdownDiffBlock => ({ status, kind: "line", runs: [] });

/** 畳む前の行(`foldRemovedBlocks` を通した形)。畳まない側で組む */
const rowsOf = (blocks: MarkdownDiffBlock[]) => foldRemovedBlocks(blocks, false);

test("表以外の節の色はかたまりへの集約後も追加・削除・変更・未変更の規則を保つ", () => {
  for (const folded of [false, true]) {
    const blocks = alignMarkdownBlocks(
      messageBlockEntries(
        "## 維持\n同じ\n\n## 追加\n\n## 削除\n消える\n\n## 変更\n状態はtodo\n\n## 混在\n旧文章\n",
      ),
      messageBlockEntries(
        "## 維持\n同じ\n\n## 追加\n増える\n\n## 削除\n\n## 変更\n状態はdone\n\n## 混在\n新文章\n追加文章\n",
      ),
    ).blocks;
    expect(
      outlineItems(foldRemovedBlocks(blocks, folded)).map((item) => [item.text, item.tone]),
    ).toEqual([
      ["維持", null],
      ["追加", "add"],
      ["削除", "del"],
      ["変更", "both"],
      ["混在", "both"],
    ]);
  }
});

test("見出しを拾い、飛び先は行のキーになる", () => {
  const items = outlineItems(
    rowsOf([
      heading("equal", 2, run("equal", "スコープ")),
      line("equal"),
      heading("equal", 3, run("equal", "データ")),
    ]),
  );
  expect(items.map((item) => [item.at, item.level, item.text])).toEqual([
    [0, 2, "スコープ"],
    [2, 3, "データ"],
  ]);
});

test("印はその節に含まれる変更(見出し自身は変わっていなくても光る)", () => {
  const items = outlineItems(
    rowsOf([
      heading("equal", 2, run("equal", "足した節")),
      line("added"),
      heading("equal", 2, run("equal", "消した節")),
      line("removed"),
      heading("equal", 2, run("equal", "書き換えた節")),
      line("modified"),
      heading("equal", 2, run("equal", "変わらない節")),
      line("equal"),
    ]),
  );
  expect(items.map((item) => item.tone)).toEqual(["add", "del", "both", null]);
});

test("節は次の見出しまで(子の節の変更を親が吸わない)", () => {
  const items = outlineItems(
    rowsOf([
      heading("equal", 1, run("equal", "親")),
      line("equal"),
      heading("equal", 2, run("equal", "子")),
      line("added"),
    ]),
  );
  expect(items.map((item) => [item.text, item.tone])).toEqual([
    ["親", null],
    ["子", "add"],
  ]);
});

test("追加された見出しは緑・削除された見出しは赤(見出しの行も節の一部)", () => {
  const items = outlineItems(
    rowsOf([
      heading("added", 2, run("ins", "足した見出し")),
      heading("removed", 2, run("del", "消した見出し")),
    ]),
  );
  expect(items.map((item) => [item.text, item.tone, item.removed])).toEqual([
    ["足した見出し", "add", false],
    ["消した見出し", "del", true],
  ]);
});

test("改名は新しい名前を出し、変更前を `before` に持つ", () => {
  const items = outlineItems(
    rowsOf([heading("modified", 2, run("equal", "画面"), run("ins", "(packages/web)"))]),
  );
  expect(items[0].text).toBe("画面(packages/web)");
  expect(items[0].before).toBe("画面");
  expect(items[0].tone).toBe("both");
  expect(outlineTitle(items[0])).toBe("画面(packages/web)(変更前: 画面 / この節に追加と削除あり)");
});

test("`title` は節の印も字で言う(色でしか語らないバーの補い)", () => {
  const items = outlineItems(
    rowsOf([
      heading("equal", 2, run("equal", "足した節")),
      line("added"),
      heading("equal", 2, run("equal", "変わらない節")),
      line("equal"),
    ]),
  );
  expect(outlineTitle(items[0])).toBe("足した節(この節に追加あり)");
  expect(outlineTitle(items[1])).toBe("変わらない節");
});

test("字が同じでレベルだけ変わった見出しは `before` を持たない(言うことが無い)", () => {
  const items = outlineItems(
    rowsOf([
      {
        status: "modified",
        kind: "heading",
        level: 3,
        before: { kind: "heading", level: 2 },
        runs: [run("equal", "見出し")],
      },
    ]),
  );
  expect(items[0].before).toBeNull();
  expect(outlineTitle(items[0])).toBe("見出し(この節に追加と削除あり)");
});

test("「削除を畳む」がONなら、消えた見出しは項目にならない(節の赤は残る)", () => {
  const blocks = [
    heading("equal", 2, run("equal", "残る節")),
    heading("removed", 3, run("del", "消えた見出し")),
    line("removed"),
  ];
  const off = outlineItems(foldRemovedBlocks(blocks, false));
  const on = outlineItems(foldRemovedBlocks(blocks, true));
  expect(off.map((item) => item.text)).toEqual(["残る節", "消えた見出し"]);
  expect(on.map((item) => [item.text, item.tone])).toEqual([["残る節", "del"]]);
});

test("最初の見出しより前の変更は項目にならない", () => {
  const items = outlineItems(rowsOf([line("added"), heading("equal", 2, run("equal", "節"))]));
  expect(items).toEqual([
    { at: 1, level: 2, depth: 0, text: "節", before: null, removed: false, tone: null },
  ]);
});

test("字を持たない見出しは項目にしない", () => {
  expect(outlineItems(rowsOf([heading("equal", 2)]))).toEqual([]);
});

test("字を持たない見出しでも節は切れる(手前の見出しへ変更を付け替えない)", () => {
  const items = outlineItems(
    rowsOf([heading("equal", 1, run("equal", "A")), heading("equal", 2), line("added")]),
  );
  expect(items.map((item) => [item.text, item.tone])).toEqual([["A", null]]);
});

/**
 * 上の「字を持たない見出し」が**原文から実際に生まれる**ことを、
 * パーサ(`messageBlocks`)と整列(`alignMarkdownBlocks`)を通して確かめる
 * (2026-08-30 Codexレビュー2周目。コンテナを手で組むテストだけでは経路を踏めていなかった)。
 *
 * **空白の無い `##` は見出しにならない**(`HEADING` が記号のあとの空白を要る)ので、
 * あれは段落として描かれ、目次も節を切らない ── 本文がそう描いている以上そちらへ揃える。
 */
test("原文から組んでも、`## `(記号のあとが空白だけ)は節を切り `##` は切らない", () => {
  const outlineOf = (oldText: string, newText: string) =>
    outlineItems(
      foldRemovedBlocks(
        alignMarkdownBlocks(messageBlockEntries(oldText), messageBlockEntries(newText)).blocks,
        false,
      ),
    ).map((item) => [item.text, item.tone]);

  /* `## ` は字を持たない見出しになるので、その下の追加は名前の無い節のもの */
  expect(outlineOf("# A\n\n本文\n\n## \n", "# A\n\n本文\n\n## \n\n足した段落\n")).toEqual([
    ["A", null],
  ]);
  /* `##` は見出しではなく段落。節は `A` のまま続く */
  expect(outlineOf("# A\n\n本文\n\n##\n", "# A\n\n本文\n\n##\n\n足した段落\n")).toEqual([
    ["A", "add"],
  ]);
});

test("見出しが1つも無ければ空(コンテナを出す側が判断できる)", () => {
  expect(outlineItems(rowsOf([line("added"), line("equal")]))).toEqual([]);
});

test("字下げは文書内の最小のレベルからの相対で、上限で頭打ちになる", () => {
  const items = outlineItems(
    rowsOf([
      heading("equal", 2, run("equal", "h2")),
      heading("equal", 3, run("equal", "h3")),
      heading("equal", 4, run("equal", "h4")),
      heading("equal", 5, run("equal", "h5")),
      heading("equal", 6, run("equal", "h6")),
    ]),
  );
  expect(items.map((item) => item.depth)).toEqual([0, 1, 2, 3, 3]);
});

test("いま居る節は、その行を超えない最後の見出し", () => {
  const items = outlineItems(
    rowsOf([
      heading("equal", 2, run("equal", "A")),
      line("equal"),
      heading("equal", 2, run("equal", "B")),
      line("equal"),
    ]),
  );
  expect(currentOutlineAt(items, 0)).toBe(0);
  expect(currentOutlineAt(items, 1)).toBe(0);
  expect(currentOutlineAt(items, 2)).toBe(2);
  expect(currentOutlineAt(items, 3)).toBe(2);
});

test("現在地が無いとき・最初の見出しより前のときは1つも光らない", () => {
  const items = outlineItems(rowsOf([line("equal"), heading("equal", 2, run("equal", "A"))]));
  expect(currentOutlineAt(items, null)).toBeNull();
  expect(currentOutlineAt(items, 0)).toBeNull();
  expect(currentOutlineAt([], 3)).toBeNull();
});

test("消えた見出しの `title` は、この版で削除されたことを言う", () => {
  const items = outlineItems(rowsOf([heading("removed", 2, run("del", "取得の待ち方"))]));
  expect(outlineTitle(items[0])).toBe("取得の待ち方(この版で削除された見出し)");
});

test("畳んだ区間の中の見出しは、その区間のキーで引ける(展開してから着地する)", () => {
  const blocks = [
    line("added"),
    heading("equal", 2, run("equal", "畳まれた節")),
    line("equal"),
    line("equal"),
    heading("equal", 2, run("equal", "これも畳まれる")),
    line("equal"),
    line("equal"),
    heading("equal", 2, run("equal", "変わった節")),
    line("added"),
  ];
  const rows = foldRemovedBlocks(blocks, false);
  const viewRows = foldUnchangedRows(rows, true);
  const items = outlineItems(rows);
  /* 変更の無い2節はまとめて1本のバーになるので、その中の見出しは描かれていない */
  expect(viewRows.some((row) => row.at === 4 && row.kind === "block")).toBe(false);
  expect(gapCovering(rows, viewRows, items[0].at)).toBe(1);
  expect(gapCovering(rows, viewRows, items[1].at)).toBe(1);
  /* 変更を含む節の見出しは描かれているので、区間には属さない */
  expect(gapCovering(rows, viewRows, items[2].at)).toBeNull();
});

test("描かれている行は畳んだ区間に属さない", () => {
  const rows = foldRemovedBlocks([line("added"), line("equal"), line("equal")], false);
  expect(gapCovering(rows, foldUnchangedRows(rows, true), 0)).toBeNull();
  expect(gapCovering(rows, foldUnchangedRows(rows, false), 2)).toBeNull();
});

test("畳んだ削除で `at` が飛んでも、区間の当たりはずれない", () => {
  const blocks = [
    line("removed"),
    line("removed"),
    line("removed"),
    heading("equal", 2, run("equal", "畳まれる節")),
    ...Array.from({ length: 8 }, () => line("equal")),
    heading("equal", 2, run("equal", "変わった節")),
    line("added"),
  ];
  /* 先頭3つが `folded` の1行へ畳まれるので、続く行の `at` は 3, 4, … のまま飛ぶ */
  const rows = foldRemovedBlocks(blocks, true);
  const viewRows = foldUnchangedRows(rows, true);
  expect(rows.map((row) => row.at)).toEqual([0, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]);
  const gap = viewRows.find((row) => row.kind === "gap");
  expect(gap?.at).toBe(3);
  expect(gapCovering(rows, viewRows, 3)).toBe(3);
  expect(gapCovering(rows, viewRows, 11)).toBe(3);
  expect(gapCovering(rows, viewRows, 0)).toBeNull();
  expect(gapCovering(rows, viewRows, 12)).toBeNull();
});
