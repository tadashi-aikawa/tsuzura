import { describe, expect, test } from "vitest";
import { type ListPiece, listLayout, listRoles, segmentRuns } from "./html-list";
import {
  alignMarkdownBlocks,
  type MarkdownDiffBlock,
  type MarkedRun,
  projectBlock,
} from "./markdown-diff";
import {
  type InlineToken,
  inlineTokenSpans,
  inlineTokens,
  messageBlockEntries,
  messageBlocks,
} from "./message-tokens";

const shape = (tokens: InlineToken[]): string[] =>
  tokens.map((token) =>
    token.kind === "listItem"
      ? `li:${token.depth}${token.ordered ? ":ol" : ""}`
      : `${token.kind}:${token.text}`,
  );

const text = (tokens: readonly InlineToken[]): string => tokens.map((token) => token.text).join("");

/**
 * 描く側と同じ割り方(`listLayout` + `segmentRuns`)で、項目を1行ずつの字へ均す。
 * 印は `+{…}` / `-{…}`、足した・消した項目の記号は頭に `+` / `-` を付ける。
 */
const view = (runs: readonly MarkedRun[], side: "old" | "new" = "new"): string[] => {
  const entries = runs.flatMap((run) => run.tokens.map((token) => ({ token, mark: run.mark })));
  return (listLayout(entries, side) ?? []).map((segment) => {
    const body = segmentRuns(entries.slice(segment.start, segment.end))
      .map((run) =>
        run.mark === "equal"
          ? text(run.tokens)
          : `${run.mark === "ins" ? "+" : "-"}{${text(run.tokens)}}`,
      )
      .join("");
    if (segment.kind === "inline") return body;
    const sign = segment.mark === "ins" ? "+" : segment.mark === "del" ? "-" : "";
    return `${"  ".repeat(segment.depth)}${sign}${segment.marker} ${body}`;
  });
};

const tokensView = (tokens: InlineToken[]): string[] => view([{ mark: "equal", tokens }]);

const align = (oldText: string, newText: string): MarkdownDiffBlock[] =>
  alignMarkdownBlocks(messageBlockEntries(oldText), messageBlockEntries(newText)).blocks;

/** 1行のテーブルの、本文の1行目の2列目 */
const table = (cell: string): string => `| 項目 | 中身 |\n|---|---|\n| 例 | ${cell} |`;

const cellRuns = (block: MarkdownDiffBlock | undefined): MarkedRun[] => {
  if (block?.kind !== "table") throw new Error(`table ではない: ${block?.kind}`);
  return block.rows[0]?.cells[1] ?? [];
};

describe("listRoles", () => {
  const tag = (name: "ul" | "ol" | "li", close = false): ListPiece => ({ tag: name, close });
  const word: ListPiece = { blank: false };
  const space: ListPiece = { blank: true };

  test("対になったリストは、項目の開きを印にし、構造のタグと項目の間の空白を落とす", () => {
    const roles = listRoles([tag("ul"), space, tag("li"), word, tag("li", true), tag("ul", true)]);
    expect(roles.map((role) => role.role)).toEqual([
      "drop",
      "drop",
      "item",
      "content",
      "drop",
      "end",
    ]);
  });

  test("閉じ忘れ・`</li>` の省略・項目の無いリストは字のまま", () => {
    for (const pieces of [
      [tag("ul"), tag("li"), word, tag("li", true)],
      [tag("ul"), tag("li"), word, tag("li"), word, tag("li", true), tag("ul", true)],
      [tag("ul"), tag("ul", true)],
      [tag("ul"), tag("li"), word, tag("li", true), tag("ol", true)],
    ]) {
      expect(listRoles(pieces).every((role) => role.role === "literal")).toBe(true);
    }
  });

  test("項目の間に字があるリスト・入れ子の後ろに字が続く項目は字のまま", () => {
    const between = [tag("ul"), word, tag("li"), word, tag("li", true), tag("ul", true)];
    const after = [
      ...[tag("ul"), tag("li"), word],
      ...[tag("ul"), tag("li"), word, tag("li", true), tag("ul", true)],
      ...[word, tag("li", true), tag("ul", true)],
    ];
    expect(listRoles(between).every((role) => role.role === "literal")).toBe(true);
    /* 外側は字のまま。内側の `<ul>…</ul>` はそれだけで対になっているので読む */
    expect(listRoles(after).map((role): string => role.role)).toEqual([
      ...["literal", "literal", "literal"],
      ...["drop", "item", "content", "drop", "end"],
      ...["literal", "literal", "literal"],
    ]);
  });

  test("壊れた開きの後ろの正しいリストは読む(巻き込んで字にしない)", () => {
    const roles = listRoles([
      tag("ul"),
      tag("ul"),
      tag("li"),
      word,
      tag("li", true),
      tag("ul", true),
    ]);
    expect(roles.map((role) => role.role)).toEqual([
      "literal",
      "drop",
      "item",
      "content",
      "drop",
      "end",
    ]);
  });
});

describe("行の中のHTMLのリスト(テーブルのセル)", () => {
  test("1行の `<ul>` は項目の印と中身へ割る", () => {
    expect(shape(inlineTokens("<ul><li>A</li><li>B</li></ul>"))).toEqual([
      "li:0",
      "text:A",
      "li:0",
      "text:B",
    ]);
  });

  test("タグの大文字小文字は問わず、タグの間とタグの内側の空白は落とす", () => {
    expect(tokensView(inlineTokens("<UL> <LI> りんご </LI>\t<Li>みかん</lI> </ul>"))).toEqual([
      "• りんご",
      "• みかん",
    ]);
  });

  test("項目の中の強調・リンク・コードスパン・`<br>`・wikilinkはそのまま効く", () => {
    const tokens = inlineTokens(
      "<ul><li>**重要** [仕様](https://example.com/spec) `bun test`<br>次の行</li><li>[[設計メモ|メモ]]</li></ul>",
    );
    expect(shape(tokens)).toEqual([
      "li:0",
      "strong:重要",
      "text: ",
      "link:仕様",
      "text: ",
      "code:bun test",
      "break:",
      "text:次の行",
      "li:0",
      "wikilink:メモ",
    ]);
  });

  test("`<ol>` は番号、入れ子の `<ul>` は1段深い中黒で描く", () => {
    const tokens = inlineTokens(
      "<ol><li>準備<ul><li>道具</li><li>材料</li></ul></li><li>調理</li><li>盛り付け</li></ol>",
    );
    expect(tokensView(tokens)).toEqual([
      "1. 準備",
      "  • 道具",
      "  • 材料",
      "2. 調理",
      "3. 盛り付け",
    ]);
  });

  test("前後の地の文は残り、リストの後ろの地の文は区切りの後ろへ戻る", () => {
    const tokens = inlineTokens("手順: <ol><li>A</li><li>B</li></ol> 以上");
    expect(shape(tokens)).toEqual([
      "text:手順: ",
      "li:0:ol",
      "text:A",
      "li:0:ol",
      "text:B",
      "listEnd:",
      "text:以上",
    ]);
    expect(tokensView(tokens)).toEqual(["手順: ", "1. A", "2. B", "以上"]);
  });

  test("続けて書いた2つのリストは区切りで番号を数え直す", () => {
    expect(tokensView(inlineTokens("<ol><li>A</li></ol><ol><li>B</li></ol>"))).toEqual([
      "1. A",
      "1. B",
    ]);
  });

  test("属性つき・閉じ忘れ・対にならないタグは字のまま", () => {
    for (const line of [
      '<ul class="todo"><li>A</li></ul>',
      "<ul><li>A</li>",
      "<ul><li>A</ul>",
      "<li>A</li>",
      "</ul>",
      "<ul><ol><li>A</li></ul></ol>",
    ]) {
      expect(inlineTokens(line)).toEqual([{ kind: "text", text: line }]);
    }
  });

  test("コードスパンの中の `<ul>` は字のまま(項目の中でも)", () => {
    const code = inlineTokens("`<ul><li>A</li></ul>`");
    expect(code).toHaveLength(1);
    expect(code[0]?.text).toBe("<ul><li>A</li></ul>");
    expect(tokensView(inlineTokens("<ul><li>`<li>` を書く</li></ul>"))).toEqual(["• <li> を書く"]);
  });

  test("表示する字の原文位置は保ち、印は原文位置を持たない", () => {
    const line = "<ul><li> A </li><li>**B**</li></ul>";
    expect(inlineTokenSpans(line)).toEqual([
      { token: { kind: "listItem", text: "", depth: 0 }, from: null },
      { token: { kind: "text", text: "A" }, from: [9, 10] },
      { token: { kind: "listItem", text: "", depth: 0 }, from: null },
      { token: { kind: "strong", text: "B" }, from: [22, 23] },
    ]);
  });

  test("テーブルのセルの中に1行で書いたリストは、セルのトークンになる", () => {
    const [block] = messageBlocks(table("<ul><li>Bun</li><li>Vite</li></ul>"));
    if (block?.kind !== "table") throw new Error("table ではない");
    expect(tokensView(block.rows[0]?.[1] ?? [])).toEqual(["• Bun", "• Vite"]);
  });

  test("コードブロックの中の `<ul>` は字のまま", () => {
    expect(messageBlocks("```html\n<ul>\n  <li>A</li>\n</ul>\n```")).toEqual([
      { kind: "code", text: "<ul>\n  <li>A</li>\n</ul>" },
    ]);
  });
});

describe("複数行のHTMLのリスト(地の文のブロック)", () => {
  const note = [
    "前置き", // 1
    "<ul>", // 2
    "  <li>A</li>", // 3
    "  <li>B", // 4
    "    <ol>", // 5
    "      <li>**b1**</li>", // 6
    "      <li>b2", // 7
    "        の続き</li>", // 8
    "    </ol>", // 9
    "  </li>", // 10
    "</ul>", // 11
    "後書き", // 12
  ].join("\n");

  test("項目ごとに箇条書きのブロックにする(番号は入れ子のリストごと)", () => {
    expect(messageBlocks(note)).toEqual([
      { kind: "line", tokens: [{ kind: "text", text: "前置き" }] },
      { kind: "bullet", marker: "•", depth: 0, html: true, tokens: [{ kind: "text", text: "A" }] },
      { kind: "bullet", marker: "•", depth: 0, html: true, tokens: [{ kind: "text", text: "B" }] },
      {
        kind: "bullet",
        marker: "1.",
        depth: 1,
        ordered: true,
        html: true,
        tokens: [{ kind: "strong", text: "b1" }],
      },
      {
        kind: "bullet",
        marker: "2.",
        depth: 1,
        ordered: true,
        html: true,
        tokens: [{ kind: "text", text: "b2 の続き" }],
      },
      { kind: "line", tokens: [{ kind: "text", text: "後書き" }] },
    ]);
  });

  test("項目の範囲は次の `<li>` の手前まで。タグだけの行もどれかの項目に入り、取りこぼさない", () => {
    expect(
      messageBlockEntries(note).map((entry) => `${entry.block.kind}@${entry.line}+${entry.lines}`),
    ).toEqual(["line@1+1", "bullet@2+2", "bullet@4+2", "bullet@6+1", "bullet@7+5", "line@12+1"]);
  });

  test("2つの項目が同じ行から始まるなら、1つの行ブロックにリストの印を入れる", () => {
    const entries = messageBlockEntries("<ul>\n  <li>A</li><li>B</li>\n</ul>");
    expect(entries.map((entry) => `${entry.block.kind}@${entry.line}+${entry.lines}`)).toEqual([
      "line@1+3",
    ]);
    const [entry] = entries;
    if (entry?.block.kind !== "line") throw new Error("line ではない");
    expect(tokensView(entry.block.tokens)).toEqual(["• A", "• B"]);
  });

  test("空行で切れる・閉じが無い・リストの外に字があるブロックは、従来どおり1行ずつの地の文", () => {
    for (const source of [
      "<ul>\n  <li>A</li>\n\n</ul>",
      "<ul>\n  <li>A</li>",
      "<ul>\n  <li>A</li>\n</ul> 補足",
      '<ul class="x">\n  <li>A</li>\n</ul>',
    ]) {
      expect(messageBlocks(source).every((block) => block.kind === "line")).toBe(true);
      expect(
        messageBlocks(source).map((block) => text(block.kind === "line" ? block.tokens : [])),
      ).toEqual(source.split("\n"));
    }
  });

  test("閉じ忘れたリストは、後ろのコードフェンスの中の閉じタグを使わない", () => {
    const blocks = messageBlocks(["<ul>", "<li>", "```html", "</li>", "</ul>", "```"].join("\n"));
    expect(blocks.map((block) => block.kind)).toEqual(["line", "line", "code"]);
    expect(blocks[2]).toMatchObject({ kind: "code", text: "</li>\n</ul>" });
  });
});

describe("属性の値と `<script>` の中のタグ", () => {
  test("字のまま残す", () => {
    for (const line of [
      '<ul title="<ol><li>X</li></ol>"><li>A</li></ul>',
      '<script>const s = "<ul><li>A</li></ul>";</script>',
      "<style><ol><li>A</li></ol></style>",
    ]) {
      const tokens = inlineTokens(line);
      expect(tokens.some((token) => token.kind === "listItem")).toBe(false);
      expect(text(tokens)).toBe(line);
    }
  });

  test("項目の中の属性の値に書かれたタグは、項目の字として残す", () => {
    expect(tokensView(inlineTokens('<ul><li>x <span title="<ol>">y</span></li></ul>'))).toEqual([
      '• x <span title="<ol>">y</span>',
    ]);
  });

  test("コードスパンの中の `<script>` は、後ろのリストを巻き込まない", () => {
    expect(tokensView(inlineTokens("`<script>` <ul><li>A</li></ul>"))).toEqual([
      "<script> ",
      "• A",
    ]);
  });
});

describe("HTMLのリストの描画差分", () => {
  test("セルの中で項目を足すと、足した項目だけが印を持つ", () => {
    const [block] = align(
      table("<ul><li>りんご</li><li>みかん</li></ul>"),
      table("<ul><li>りんご</li><li>バナナ</li><li>みかん</li></ul>"),
    );
    expect(view(cellRuns(block))).toEqual(["• りんご", "+• +{バナナ}", "• みかん"]);
  });

  test("セルの中で項目を消すと、消えた項目が記号ごと印を持つ(末尾の項目でも落とさない)", () => {
    const [block] = align(
      table("<ul><li>りんご</li><li>みかん</li><li>ぶどう</li></ul>"),
      table("<ul><li>りんご</li><li>みかん</li></ul>"),
    );
    expect(view(cellRuns(block))).toEqual(["• りんご", "• みかん", "-• -{ぶどう}"]);
  });

  test("1つの項目を書き換えても、隣の項目は変わって見えない", () => {
    const [block] = align(
      table("<ul><li>foo</li><li>bar</li></ul>"),
      table("<ul><li>foo</li><li>baz</li></ul>"),
    );
    expect(view(cellRuns(block))).toEqual(["• foo", "• -{bar}+{baz}"]);
  });

  test("項目の頭に字を足しても、記号は1つのまま、変えていない語は変わって見えない", () => {
    const [block] = align(
      table("<ol><li>suffix</li></ol>"),
      table("<ol><li>prefix suffix</li></ol>"),
    );
    expect(view(cellRuns(block))).toEqual(["1. +{prefix }suffix"]);
  });

  test("空の項目に字を入れても、後ろの項目は変わって見えない", () => {
    const [block] = align(
      table("<ol><li></li><li>B</li></ol>"),
      table("<ol><li>X</li><li>B</li></ol>"),
    );
    expect(view(cellRuns(block))).toEqual(["1. +{X}", "2. B"]);
  });

  test("2つの `<ol>` を1つにまとめると、新しい側の番号は続き、左は旧の番号のまま", () => {
    const [block] = align(
      table("<ol><li>A</li></ol><ol><li>B</li></ol>"),
      table("<ol><li>A</li><li>B</li></ol>"),
    );
    if (!block) throw new Error("ブロックが無い");
    expect(view(cellRuns(block))).toEqual(["1. A", "2. B"]);
    expect(view(cellRuns(projectBlock(block, "old") ?? undefined), "old")).toEqual([
      "1. A",
      "1. B",
    ]);
    expect(view(cellRuns(projectBlock(block, "new") ?? undefined), "new")).toEqual([
      "1. A",
      "2. B",
    ]);
  });

  test("空の項目を末尾に足しても印を落とさない", () => {
    const [block] = align(table("<ul><li>A</li></ul>"), table("<ul><li>A</li><li></li></ul>"));
    expect(view(cellRuns(block))).toEqual(["• A", "+• "]);
  });

  test("`<ol>` の番号は、左右それぞれの版で数える", () => {
    const [block] = align(
      table("<ol><li>準備</li><li>調理</li></ol>"),
      table("<ol><li>買い出し</li><li>準備</li><li>調理</li></ol>"),
    );
    if (!block) throw new Error("ブロックが無い");
    const side = (which: "old" | "new") =>
      view(cellRuns(projectBlock(block, which) ?? undefined), which);
    expect(side("old")).toEqual(["1. 準備", "2. 調理"]);
    expect(side("new")).toEqual(["+1. +{買い出し}", "2. 準備", "3. 調理"]);
    expect(view(cellRuns(block))).toEqual(["+1. +{買い出し}", "2. 準備", "3. 調理"]);
  });

  test("可視テキストが同じでも、項目の割り方が変われば旧と新の両方を出す(左に存在しなかった版を出さない)", () => {
    const [block] = align(table("<ul><li>AB</li></ul>"), table("<ul><li>A</li><li>B</li></ul>"));
    expect(block?.status).toBe("modified");
    if (!block) throw new Error("ブロックが無い");
    expect(view(cellRuns(projectBlock(block, "old") ?? undefined), "old")).toEqual(["• -{AB}"]);
    expect(view(cellRuns(projectBlock(block, "new") ?? undefined))).toEqual(["• +{A}", "+• +{B}"]);
  });

  /** 複数行のリストの各ブロックを、ペインごとに `状態 字下げ 記号 字` へ均す */
  const paneView = (blocks: MarkdownDiffBlock[], side: "old" | "new"): string[] =>
    blocks.flatMap((block) => {
      const face = projectBlock(block, side);
      if (face?.kind !== "bullet") return [];
      return [
        `${face.status} ${"  ".repeat(face.depth)}${face.marker} ${text(face.runs.flatMap((run) => run.tokens))}`,
      ];
    });

  test("複数行のリストで階層だけを変えると変更として出し、左は旧の階層で描く", () => {
    const blocks = align(
      ["<ul>", "<li>A<ul>", "<li>B</li>", "</ul></li>", "</ul>"].join("\n"),
      ["<ul>", "<li>A</li>", "<li>B</li>", "</ul>"].join("\n"),
    );
    expect(paneView(blocks, "old")).toEqual(["equal • A", "modified   • B"]);
    expect(paneView(blocks, "new")).toEqual(["equal • A", "modified • B"]);
  });

  test("複数行の `<ol>` の先頭に足しても、後ろの項目は変わらず、各ペインがその版の番号で描く", () => {
    const blocks = align(
      ["<ol>", "  <li>A</li>", "  <li>B</li>", "</ol>"].join("\n"),
      ["<ol>", "  <li>X</li>", "  <li>A</li>", "  <li>B</li>", "</ol>"].join("\n"),
    );
    expect(blocks.map((block) => block.status)).toEqual(["added", "equal", "equal"]);
    expect(paneView(blocks, "old")).toEqual(["equal 1. A", "equal 2. B"]);
    expect(paneView(blocks, "new")).toEqual(["added 1. X", "equal 2. A", "equal 3. B"]);
  });

  test("複数行の2つの `<ol>` を1つにまとめると、区切りの動いた項目を変更として出す", () => {
    const two = ["<ol>", "  <li>A</li>", "</ol>", "<ol>", "  <li>B</li>", "</ol>"].join("\n");
    const one = ["<ol>", "  <li>A</li>", "  <li>B</li>", "</ol>"].join("\n");
    const merged = align(two, one);
    expect(paneView(merged, "old")).toEqual(["equal 1. A", "modified 1. B"]);
    expect(paneView(merged, "new")).toEqual(["equal 1. A", "modified 2. B"]);
    const split = align(one, two);
    expect(paneView(split, "old")).toEqual(["equal 1. A", "modified 2. B"]);
    expect(paneView(split, "new")).toEqual(["equal 1. A", "modified 1. B"]);
  });

  test("区切りを動かしつつ先頭に足しても、足した項目と区切りの動いた項目だけが変わる", () => {
    const blocks = align(
      ["<ol>", "  <li>A</li>", "</ol>", "<ol>", "  <li>B</li>", "  <li>C</li>", "</ol>"].join("\n"),
      ["<ol>", "  <li>X</li>", "  <li>A</li>", "  <li>B</li>", "  <li>C</li>", "</ol>"].join("\n"),
    );
    expect(paneView(blocks, "new")).toEqual([
      "added 1. X",
      "equal 2. A",
      "modified 3. B",
      "equal 4. C",
    ]);
  });

  test("calloutの中で2つの `<ol>` をまとめても、左のペインは旧の番号で描く", () => {
    const callout = (lines: string[]) =>
      ["> [!note] 手順", ...lines.map((line) => `> ${line}`)].join("\n");
    const [block] = align(
      callout(["<ol>", "  <li>A</li>", "</ol>", "<ol>", "  <li>B</li>", "</ol>"]),
      callout(["<ol>", "  <li>A</li>", "  <li>B</li>", "</ol>"]),
    );
    if (block?.kind !== "callout") throw new Error(`callout ではない: ${block?.kind}`);
    expect(block.status).toBe("modified");
    const inner = (side: "old" | "new") => {
      const face = projectBlock(block, side);
      return face?.kind === "callout" ? paneView(face.blocks, side) : [];
    };
    expect(inner("old")).toEqual(["equal 1. A", "modified 1. B"]);
    expect(inner("new")).toEqual(["equal 1. A", "modified 2. B"]);
  });

  test("複数行のリストは項目ごとに整列する(足した項目は追加の行、書き換えた項目は変更の行)", () => {
    const before = ["<ul>", "  <li>りんご</li>", "  <li>みかん</li>", "</ul>"].join("\n");
    const after = [
      "<ul>",
      "  <li>りんご</li>",
      "  <li>みかん(愛媛)</li>",
      "  <li>ぶどう</li>",
      "</ul>",
    ].join("\n");
    expect(align(before, after).map((block) => `${block.kind}:${block.status}`)).toEqual([
      "bullet:equal",
      "bullet:modified",
      "bullet:added",
    ]);
  });
});

describe("大きな入力", () => {
  /** 所要時間の上限。閉じ忘れを毎行で探し直す実装だと、16000行で7秒台かかる */
  const LIMIT_MS = 1500;
  const timed = (run: () => void): number => {
    const start = performance.now();
    run();
    return performance.now() - start;
  };

  test("閉じ忘れの `<ul>` が続く本文も、行数に比例する時間で読む", () => {
    expect(timed(() => messageBlocks("<ul>\n".repeat(16000)))).toBeLessThan(LIMIT_MS);
    expect(
      timed(() => messageBlocks(`${"<ul>\n".repeat(8000)}${"</ul>\n".repeat(8000)}`)),
    ).toBeLessThan(LIMIT_MS);
  });

  test("項目の多い複数行のリストも、行数に比例する時間で読む", () => {
    const source = `<ol>\n${"  <li>A</li>\n".repeat(16000)}</ol>`;
    let blocks: ReturnType<typeof messageBlocks> = [];
    expect(timed(() => (blocks = messageBlocks(source)))).toBeLessThan(LIMIT_MS);
    expect(blocks).toHaveLength(16000);
    expect(blocks.at(-1)).toMatchObject({ kind: "bullet", marker: "16000." });
  });

  test("深さ2で項目が5万あるリストも落ちない(描画差分も)", () => {
    const line = `<ul><li>親<ul>${"<li>A</li>".repeat(50000)}</ul></li></ul>`;
    const tokens = inlineTokens(line);
    expect(tokens.filter((token) => token.kind === "listItem")).toHaveLength(50001);
    const changed = line.replace("<li>A</li></ul>", "<li>B</li></ul>");
    const [block] = align(table(line), table(changed));
    expect(view(cellRuns(block)).slice(-1)).toEqual(["  • -{A}+{B}"]);
  });

  test("1行の大きなリストの種類を変えても、描画差分は止まらず、旧を消して新を足した形で出す", () => {
    const items = "<li>A</li>".repeat(4000);
    let block: MarkdownDiffBlock | undefined;
    expect(
      timed(() => {
        [block] = align(table(`<ol>${items}</ol>`), table(`<ul>${items}</ul>`));
      }),
    ).toBeLessThan(LIMIT_MS);
    const marks = new Set(cellRuns(block).map((run) => run.mark));
    expect([...marks].sort()).toEqual(["del", "ins"]);
  });
});
