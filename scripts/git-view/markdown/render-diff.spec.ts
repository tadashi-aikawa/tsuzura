import { diffArrays } from "diff";
import { describe, expect, test } from "vitest";
import {
  boundedDiff,
  editWork,
  MARKDOWN_DIFF_CELLS,
  MARKDOWN_DIFF_WORK,
  MarkdownDiffLimitError,
  withDiffBudget,
} from "./diff-budget";
import { frontmatterDiffFields } from "./diff-view";
import { frontmatterFields } from "./frontmatter";
import { alignMarkdownBlocks, type MarkdownDiffBlock, projectBlock } from "./markdown-diff";
import { codeSpanFinder, inlineTokens, messageBlockEntries, messageBlocks } from "./message-tokens";
import { renderMarkdownDiff } from "./render-diff";
import { stripBrackets } from "./shared";

const UNLIMITED = { work: Infinity, cells: Infinity, elements: Infinity };
/** 既定の計算量の予算。描く要素の数の上限は外す(`drawn-elements.spec.ts` で確かめる) */
const DEFAULT = { work: MARKDOWN_DIFF_WORK, cells: MARKDOWN_DIFF_CELLS, elements: Infinity };

/* 決まった並びの別物の文字列(乱数の種ごとに違う) */
const noise = (length: number, seed: number): string => {
  const chars = "あいうえおかきくけこabcdefghij 、。";
  let state = seed;
  let out = "";
  for (let i = 0; i < length; i += 1) {
    state = (state * 1103515245 + 12345) & 0x7fffffff;
    out += chars[state % chars.length];
  }
  return out;
};

/* 1行目の見出しと、セルが `columns` 個の行を `rows` 行持つ表 */
const table = (columns: number, rows: number): string =>
  [
    `|${"見出し|".repeat(columns)}`,
    `|${"-|".repeat(columns)}`,
    ...Array.from({ length: rows }, (_, row) => `|${`${row}|`.repeat(columns)}`),
  ].join("\n");

/* 解析で埋めるセルの数。描画差分の予算の中で解析して数える */
const parsedCells = (text: string): number =>
  withDiffBudget(UNLIMITED, () => messageBlockEntries(text, 1)).cells;

/* 描けたときの結果。止まったら失敗させる */
const drawn = (oldText: string | null, newText: string | null, limits = UNLIMITED) => {
  const result = renderMarkdownDiff(oldText, newText, limits);
  if (result.limit) throw new Error(`描けるはず(${result.limit})`);
  return result;
};

test("予算の外では jsdiff と同じ結果を返す", () => {
  const left = [..."かきくけこ"];
  const right = [..."かきこさし"];
  expect(boundedDiff(left, right)).toEqual(diffArrays(left, right));
});

test("共通の先頭を外しても jsdiff と同じ結果を返す", () => {
  for (let seed = 1; seed <= 200; seed += 1) {
    const base = [...noise(30, seed)];
    const left = [...base.slice(0, 10), ...noise(5, seed + 1000), ...base.slice(20)];
    const right = [...base.slice(0, 12), ...noise(3, seed + 2000), ...base.slice(18)];
    expect(boundedDiff(left, right)).toEqual(diffArrays(left, right));
  }
  /* 文末の共通の字を先に確定させず、追加した文をひと続きで返す */
  const before = [..."コピーします。"];
  const after = [..."コピーします。フォルダにも使えます。"];
  expect(boundedDiff(before, after)).toEqual(diffArrays(before, after));
});

test("呼び出し側の上限を超えたら undefined を返し、予算の上限なら投げる", () => {
  const left = [...noise(200, 1)];
  const right = [...noise(200, 2)];
  expect(boundedDiff(left, right, 3)).toBeUndefined();
  expect(() =>
    withDiffBudget({ work: 1000, cells: Infinity }, () => boundedDiff(left, right)),
  ).toThrow(MarkdownDiffLimitError);
});

test("片側が空なら jsdiff を通さず、手間は両側の長さだけ", () => {
  const { value, spent } = withDiffBudget({ work: 10, cells: Infinity }, () =>
    boundedDiff([], ["a", "b"]),
  );
  expect(value).toEqual([{ value: ["a", "b"], count: 2, added: true, removed: false }]);
  expect(spent).toBe(2);
});

test("片側が空でも、残りの予算を超えたら投げる", () => {
  expect(() =>
    withDiffBudget({ work: 1, cells: Infinity }, () => boundedDiff([], ["a", "b"])),
  ).toThrow(MarkdownDiffLimitError);
  /* レビューで示された入力。描画差分の全体でも止まる */
  expect(renderMarkdownDiff(null, "x\ny", { work: 1, cells: 1 })).toMatchObject({ limit: "work" });
});

test("手間の見積もりは編集距離が短い側を超えると直線で伸びる", () => {
  expect(editWork(0, 10, 20)).toBe(1 + 20);
  expect(editWork(10, 10, 20)).toBe(121 + 20);
  expect(editWork(12, 10, 20)).toBe(121 + 2 * 21 + 20);
});

test("上限の直前は描け、1単位でも足りなければ理由を返す", () => {
  const before = `# 見出し\n\n${noise(300, 3)}\n\n- 項目\n`;
  const after = `# 見出し\n\n${noise(300, 4)}\n\n- 項目を変えた\n`;
  const { spent } = drawn(before, after);
  expect(drawn(before, after, { work: spent, cells: Infinity }).spent).toBe(spent);
  expect(renderMarkdownDiff(before, after, { work: spent - 1, cells: Infinity })).toMatchObject({
    limit: "work",
  });
});

describe("インラインSVGの比較", () => {
  const figure = (point: string) =>
    `<svg viewBox="0 0 999 999"><polyline points="${point.repeat(500)}"/></svg>`;
  const before = figure("111,222 ");
  const after = figure("777,888 ");

  test("座標を全面的に変えたら両方の図を残し、後続の本文も比較する", () => {
    const diff = drawn(`${before}\n色は red です`, `${after}\n色は blue です`, DEFAULT);
    expect(diff.blocks).toMatchObject([
      { kind: "svg", status: "removed", text: before },
      { kind: "svg", status: "added", text: after },
      { kind: "line", status: "modified" },
    ]);
    expect(diff.rows.map((row) => row.span)).toMatchObject([
      { oldLine: 1, newLine: null },
      { oldLine: null, newLine: 1 },
      { oldLine: 2, newLine: 2 },
    ]);
  });

  test("長い図の小さな変更は対にし、同じ図は変更なしのままにする", () => {
    const small = before.replace("111", "112");
    expect(drawn(`${before}\n${after}`, `${small}\n${after}`, DEFAULT).blocks).toMatchObject([
      { kind: "svg", status: "modified", before, text: small },
      { kind: "svg", status: "equal", text: after },
    ]);
  });

  test("2,500点のうち離れた100点を動かしても同じ図の変更として扱う", () => {
    const plot = (move: boolean) => {
      const points = Array.from({ length: 2500 }, (_, i) => {
        const x = (i * 13) % 997;
        return `${move && i % 25 === 0 ? 999 - x : x},${(i * 7) % 997}`;
      });
      return `<svg>\n<polyline points="${points.slice(0, 1250).join(" ")}\n${points.slice(1250).join(" ")}"/>\n</svg>`;
    };
    expect(drawn(plot(false), plot(true), DEFAULT).blocks).toMatchObject([
      { kind: "svg", status: "modified" },
    ]);
  });

  test("計測用に上限を外したときはSVGの対応付けも打ち切らない", () => {
    const text = (letter: string) =>
      `<svg><text>${letter.repeat(800)}${"c".repeat(1500)}</text></svg>`;
    const limited = drawn(text("a"), text("b"), DEFAULT);
    expect(limited.blocks.map((block) => block.status)).toEqual(["removed", "added"]);
    const full = drawn(text("a"), text("b"), UNLIMITED);
    expect(full.blocks.map((block) => block.status)).toEqual(["modified"]);
  });

  test("コールアウトの比較で図の原文を再び比較しない", () => {
    const note = (svg: string) => `> [!note] 図\n> ${svg}`;
    expect(drawn(note(before), note(after), DEFAULT).blocks).toMatchObject([
      { kind: "callout", status: "modified", blocks: [
        { kind: "svg", status: "removed", text: before },
        { kind: "svg", status: "added", text: after },
      ] },
    ]);
  });

  test("図が複数でも予算を使い切らず、本文自身の上限は保つ", () => {
    const many = (svg: string) => Array(10).fill(svg).join("\n");
    const small = before.replace("111", "112");
    const diff = drawn(`${many(before)}\n\n${before}`, `${many(after)}\n\n${small}`, DEFAULT);
    expect(diff.blocks).toHaveLength(22);
    expect(diff.blocks.at(-1)).toMatchObject({ kind: "svg", status: "modified", before, text: small });
    expect(diff.spent).toBeLessThan(MARKDOWN_DIFF_WORK / 2);
    expect(drawn(before, after, { ...DEFAULT, work: 1000 }).blocks).toHaveLength(2);
    expect(renderMarkdownDiff(`${before}\n${noise(4000, 5)}`, `${after}\n${noise(4000, 6)}`).limit)
      .toBe("work");
  });
});

test("別物に書き換えた長い段落の組は既定の予算で止まり、3,000字なら描く", () => {
  expect(renderMarkdownDiff(noise(4000, 5), noise(4000, 6))).toMatchObject({ limit: "work" });
  expect(drawn(noise(3000, 5), noise(3000, 6), DEFAULT).spent).toBeLessThanOrEqual(
    MARKDOWN_DIFF_WORK,
  );
});

/*
 * 1行が16,384字を超える本文はCoreが断る(`GitDiffContent.markdownRenderBlock`)。
 * その上限ちょうどの長い段落は、既定の予算の内側で描く
 */
test("1字だけ変えた16,384字の段落は、既定の予算で長さに比例する手間で描く", () => {
  const long = noise(16_384, 7);
  expect(long).not.toContain("\n");
  const { spent } = drawn(long, `${long.slice(0, 100)}X${long.slice(101)}`, DEFAULT);
  expect(spent).toBeLessThan(20 * 16_384);
});

test("段落ごとの手間は小さくても、文書全体の予算で止まる", () => {
  const paragraphs = (seed: number) =>
    Array.from({ length: 100 }, (_, i) => noise(1000, seed + i * 2)).join("\n\n");
  expect(renderMarkdownDiff(paragraphs(10), paragraphs(11))).toMatchObject({ limit: "work" });
});

test("frontmatterの値の差分も同じ予算に入る", () => {
  const list = (seed: number) =>
    Array.from({ length: 200 }, (_, i) => `  - ${noise(8, seed + i * 2)}`).join("\n");
  const before = `---\ntags:\n${list(8)}\n---\n本文\n`;
  const after = `---\ntags:\n${list(9)}\n---\n本文\n`;
  expect(renderMarkdownDiff(before, after).limit).toBeUndefined();
  expect(renderMarkdownDiff(before, after, { work: 1000, cells: Infinity })).toMatchObject({
    limit: "work",
  });
});

describe("長いコードブロックへの追記", () => {
  /* 約60文字の行 */
  const code = (from: number, count: number) =>
    Array.from(
      { length: count },
      (_, i) => `const value${String(from + i).padStart(4, "0")} = "${"x".repeat(40)}";`,
    );
  const block = (lines: string[]) => `# コード\n\n\`\`\`ts\n${lines.join("\n")}\n\`\`\`\n`;

  test.each([52, 53, 500])("80行に%d行を足しても、共通の先頭を外して描く", (added) => {
    const base = code(0, 80);
    const { spent } = drawn(block(base), block([...base, ...code(80, added)]), DEFAULT);
    /* 共通の部分は一度なめる分だけ。編集距離の2乗には入れない */
    expect(spent).toBeLessThan(1_000_000);
  });
});

describe("表のセル", () => {
  test("埋めた後の数で数え、上限の直前は描く", () => {
    /* 見出し1行と本体99行。100列 × 100行 = 10,000セル */
    const wide = (rows: number) =>
      `|${"a|".repeat(100)}\n|${"-|".repeat(100)}\n${Array(rows).fill("||").join("\n")}`;
    expect(wide(99).length).toBeLessThan(800);
    expect(parsedCells(wide(99))).toBe(100 * 100);
    const fits = drawn(null, wide(99), DEFAULT);
    expect([fits.cells, fits.drawn]).toEqual([10_000, 10_000]);
    /* 1行増えると、埋める前に止まる(1セルも埋めない) */
    expect(renderMarkdownDiff(null, wide(100))).toMatchObject({ limit: "cells", cells: 0 });
  });

  test("1,000列 × 1,000行の表は、100万セルを作らずに止まる", () => {
    const huge = `|${"a|".repeat(1000)}\n|${"-|".repeat(1000)}\n${Array(999).fill("||").join("\n")}`;
    expect(huge.length).toBeLessThan(8000);
    const result = renderMarkdownDiff(null, huge);
    expect(result).toMatchObject({ limit: "cells", cells: 0 });
    /* 止まるまでの手間は入力の長さ程度 */
    expect((result as { spent: number }).spent).toBeLessThan(100_000);
  });

  test("上限は新旧を合わせて数え、ちょうどなら描く", () => {
    /* 10列 × (見出し1行 + 499行) = 5,000セルずつ */
    const half = table(10, 499);
    expect(parsedCells(half)).toBe(5000);
    expect(MARKDOWN_DIFF_CELLS).toBe(10_000);
    expect(drawn(half, `${half}\n`, DEFAULT).cells).toBe(10_000);
    expect(renderMarkdownDiff(half, table(10, 500))).toMatchObject({ limit: "cells" });
  });

  test("列数の違う表は、左右に描くセルの数を行の対を作る前に数える", () => {
    /*
     * 旧1列×500行 → 新500列×2行。共通の長い見出しで新旧の表が対になり、解析では1,500セル。
     * 整列すると501行で、左右に描くセルは 501 × 500 × 2 = 501,000 になる
     */
    const head = `head${"a".repeat(1700)}`;
    const before = `|${head}|\n|-|\n${Array.from({ length: 499 }, (_, i) => `|${i % 10}|`).join("\n")}`;
    const after = `|${head}|${"b|".repeat(499)}\n|${"-|".repeat(500)}\n|${"c|".repeat(500)}`;
    expect(before.length + after.length).toBeLessThan(8500);
    expect(parsedCells(before) + parsedCells(after)).toBe(1500);
    expect(drawn(before, after).drawn).toBe(501 * 500 * 2);
    expect(renderMarkdownDiff(before, after)).toMatchObject({ limit: "cells", cells: 1500 });

    /* 小さい版で、描くセルの数がちょうどなら描き、1つ足りなければ止まる */
    const oldSmall = `|${head}|\n|-|\n${Array.from({ length: 19 }, (_, i) => `|${i % 10}|`).join("\n")}`;
    const newSmall = `|${head}|${"b|".repeat(19)}\n|${"-|".repeat(20)}\n|${"c|".repeat(20)}`;
    const cells = drawn(oldSmall, newSmall).drawn;
    expect(cells).toBe(21 * 20 * 2);
    expect(drawn(oldSmall, newSmall, { work: Infinity, cells }).drawn).toBe(cells);
    expect(
      renderMarkdownDiff(oldSmall, newSmall, { work: Infinity, cells: cells - 1 }),
    ).toMatchObject({ limit: "cells" });
  });

  test("コールアウトの中の表も数える", () => {
    const quoted = `> [!note]\n${table(5, 9)
      .split("\n")
      .map((line) => `> ${line}`)
      .join("\n")}`;
    expect(parsedCells(quoted)).toBe(50);
    expect(renderMarkdownDiff(null, quoted, { work: MARKDOWN_DIFF_WORK, cells: 49 })).toMatchObject(
      { limit: "cells" },
    );
  });

  test("脚注の表は参照の数によらず1回だけ数える", () => {
    /* 17列 × (見出し1行 + 105行) = 1,802セルの表を持つ脚注を5回参照する */
    const note = table(17, 105)
      .split("\n")
      .map((line) => `  ${line}`)
      .join("\n");
    const text = `${Array(5).fill("参照[^t]").join("\n\n")}\n\n[^t]: 表\n${note}\n`;
    expect(parsedCells(text)).toBe(1802);
    const result = drawn(null, text, DEFAULT);
    expect([result.cells, result.drawn]).toEqual([1802, 1802]);
  });
});

describe("行内の走査", () => {
  /* 写した元の正規表現。`codeSpanFinder` はこれと同じ一致を線形に返す */
  const original = /(`+)(.+?)\1(?!`)/g;

  test("コードスパンは写した元の正規表現と同じ一致を返す", () => {
    const chars = ["`", "`", "`", "a", "\r", "\n"];
    for (let seed = 1; seed <= 3000; seed += 1) {
      let state = seed;
      let line = "";
      for (let i = 0; i < 1 + (seed % 24); i += 1) {
        state = (state * 1103515245 + 12345) & 0x7fffffff;
        line += chars[state % chars.length];
      }
      const find = codeSpanFinder(line);
      for (let from = 0; from <= line.length; from += 1) {
        original.lastIndex = from;
        const expected = original.exec(line);
        const actual = find(from);
        expect(
          actual && [actual.index, actual.whole, actual.open, actual.code],
          JSON.stringify({ line, from }),
        ).toEqual(expected && [expected.index, expected[0], expected[1], expected[2]]);
      }
    }
  });

  test("括弧の中に `[` を書いた形は、内側の括弧だけをリンクにする", () => {
    expect(inlineTokens("[a [b](https://example.com/) c]")).toEqual([
      { kind: "text", text: "[a " },
      { kind: "link", text: "b", href: "https://example.com/" },
      { kind: "text", text: " c]" },
    ]);
  });

  /*
   * 閉じない記号が続く64,000字の1行。手間は行の長さに比例する分だけを数える。
   * 先頭に `x` を置くのは、バッククォートだけの行がフェンスとして読まれないようにするため。
   */
  test.each([
    ["[", "["],
    ["[a", "[a"],
    ["![", "!["],
    ["[x](", "[x]("],
    ["[^", "[^"],
    ["[[", "[["],
    ["バッククォート", "`"],
    ["長さの違うバッククォート", "`a``b```c"],
    ["装飾の中の [", "**[[[[[[[[](x**"],
  ])("%s が続く1行は、長さに比例する手間で描く", (_, unit) => {
    const line = (length: number) =>
      `x${unit.repeat(Math.ceil(length / unit.length))}`.slice(0, length);
    const once = drawn(null, line(32_000), DEFAULT).spent;
    const twice = drawn(null, line(64_000), DEFAULT).spent;
    expect(twice).toBeGreaterThanOrEqual(64_000);
    /* 入力を2倍にしても手間は2倍程度。単位の切れ目の分だけ揺れる */
    expect(twice).toBeLessThan(2.1 * once);
  });

  test("リンクの行き先にクエリの角括弧を含める", () => {
    expect(inlineTokens("[a](https://example.com/?q[]=1) b")).toEqual([
      { kind: "link", text: "a", href: "https://example.com/?q[]=1" },
      { kind: "text", text: " b" },
    ]);
    expect(inlineTokens("**[a](https://example.com/?q[]=1)**")).toEqual([
      { kind: "link", text: "a", href: "https://example.com/?q[]=1", decor: "strong" },
    ]);
  });
});

describe("装飾の中身を平文へ均す括弧の走査", () => {
  /* TSUZURA: 短い入力ではリンクの候補ごとに左から深さを数え直した結果と照らす。 */
  const reference = (text: string) => {
    const linked = text
      .replace(/\[\[([^[\]|]+)\|([^[\]]+)\]\]/g, "$2")
      .replace(/\[\[([^[\]]+)\]\]/g, "$1");
    let result = "";
    const label = /\[([^[\]]+)\]\(/g;
    let last = 0;
    for (let match = label.exec(linked); match; match = label.exec(linked)) {
      let depth = 1;
      for (let at = label.lastIndex; at < linked.length; at++) {
        if (linked[at] === "(") depth++;
        if (linked[at] !== ")" || --depth !== 0) continue;
        result += linked.slice(last, match.index) + match[1];
        last = label.lastIndex = at + 1;
        break;
      }
    }
    return result + linked.slice(last);
  };

  test("短い入力の参照実装と同じ結果を返す", () => {
    const chars = ["[", "[", "]", "]", "(", ")", "|", "a", "\n"];
    for (let seed = 1; seed <= 5000; seed += 1) {
      let state = seed;
      let text = "";
      for (let i = 0; i < 1 + (seed % 20); i += 1) {
        state = (state * 1103515245 + 12345) & 0x7fffffff;
        text += chars[state % chars.length];
      }
      expect(stripBrackets(text).text, JSON.stringify(text)).toBe(reference(text));
    }
  });

  test.each([
    ["閉じない [ が続く", (n: number) => `${"[".repeat(n)}](x`],
    ["行き先の閉じない [a]( が続く", (n: number) => "[a](".repeat(n)],
    ["閉じない [[a| が続く", (n: number) => "[[a|".repeat(n)],
  ])("%s 入力を2倍にしても、読み進める字の数は2倍に収まる", (_, input) => {
    const once = stripBrackets(input(8_000)).steps;
    const twice = stripBrackets(input(16_000)).steps;
    expect(once).toBeGreaterThan(8_000);
    expect(twice).toBeLessThanOrEqual(2 * once + 16);
  });

  test("読み進めた字の数は予算に入り、1単位足りなければ止まる", () => {
    const line = `**${"[a](".repeat(16_000)}**`;
    const { spent } = drawn(null, line, DEFAULT);
    expect(spent).toBeGreaterThan(stripBrackets(line.slice(2, -2)).steps);
    expect(drawn(null, line, { work: spent, cells: Infinity }).spent).toBe(spent);
    expect(renderMarkdownDiff(null, line, { work: spent - 1, cells: Infinity })).toMatchObject({
      limit: "work",
    });
  });
});

describe("行の長さや数で効く走査", () => {
  /*
   * レビューで示された入力(Nodeで5〜8秒)。どれも予算の内側で、二乗に戻るとテストの制限時間に掛かる。
   * 手間の上限で止まらずに描くことを確かめる。
   */
  const spaces = " ".repeat(112_000);
  test.each([
    ["見出しの末尾", `# x${spaces}a`],
    ["MkDocsのコールアウトの開き", `!!! note${spaces}a`],
    ["裸URLの末尾の句読点", `https://x/${".".repeat(112_000)}a`],
    ["複数行のHTMLリストの項目", `<ul>\n<li>x${spaces}y\nz</li>\n</ul>`],
    ["脚注の参照", `${"[^t]".repeat(112_000)}\n\n[^t]: 定義`],
  ])("%s", (_, text) => {
    expect(renderMarkdownDiff(null, text, UNLIMITED).limit).toBeUndefined();
  });

  test("見出しの明示idとMkDocsの題は写した元と同じに読む", () => {
    const heading = (text: string) => messageBlocks(text)[0];
    expect(heading("## 見出し {#id}")).toMatchObject({ kind: "heading", id: "id" });
    expect(heading("## 見出し \t {#id}  ")).toMatchObject({ kind: "heading", id: "id" });
    expect(heading("## 構文{#if}")).not.toHaveProperty("id");
    expect(heading("## 見出し {#a b}")).not.toHaveProperty("id");
    expect(heading("## {#id}")).not.toHaveProperty("id");
    const callout = (text: string) => messageBlocks(`${text}\n    本文`)[0];
    expect(callout('!!! note "題"  ')).toMatchObject({ kind: "callout", type: "note" });
    expect(callout("!!! note'題'")).toMatchObject({ kind: "callout", type: "note" });
    expect(callout("!!! note inline end")).not.toMatchObject({ kind: "callout" });
  });

  test("複数行のHTMLリストの改行と前後の空白を空白1つへ畳む", () => {
    const items = messageBlocks("<ul>\n<li>a \t\n \t b\n c</li>\n</ul>");
    expect(items).toMatchObject([{ kind: "bullet", tokens: [{ kind: "text", text: "a b c" }] }]);
  });

  test("複数行のHTMLリストで、コードスパンは項目をまたがない", () => {
    const items = messageBlocks("<ul>\n<li>`one</li>\n<li>two`</li>\n</ul>");
    expect(items.map((block) => block.kind)).toEqual(["bullet", "bullet"]);
  });

  test("コールアウトの中の大量の空行でも、引数の上限で落ちない", () => {
    const before = `!!! note${"\n".repeat(140_000)}    text`;
    expect(() => renderMarkdownDiff(before, `${before}2`, UNLIMITED)).not.toThrow();
    const quoted = `${">".repeat(40)} a\n`.repeat(140_000);
    expect(() => messageBlockEntries(quoted, 1)).not.toThrow();
  });

  test("脚注の参照の直前の `\\` は、数が奇数なら字のまま", () => {
    const tokens = (text: string) => inlineTokens(`${text}\n`).map((token) => token.kind);
    expect(tokens("a\\[^t]")).not.toContain("footnote");
    const entries = messageBlocks("a\\\\[^t] b\\[^t]\n\n[^t]: 定義");
    expect(JSON.stringify(entries[0])).toContain('"kind":"footnote"');
  });
});

describe("frontmatterのキー", () => {
  /* 写した元の組み立て(消えたキーごとに作りかけの一覧を探して差し込む) */
  const reference = (oldText: string, newText: string) => {
    const oldFields = frontmatterFields(oldText);
    const newFields = frontmatterFields(newText);
    const fields: { key: string; status: string }[] = [];
    for (const [key, value] of newFields) {
      const before = oldFields.get(key) ?? null;
      fields.push({
        key,
        status: before === null ? "added" : before === value ? "equal" : "modified",
      });
    }
    const oldKeys = [...oldFields.keys()];
    let insertedAfter: string | null = null;
    for (const [key] of oldFields) {
      if (newFields.has(key)) {
        insertedAfter = key;
        continue;
      }
      const field = { key, status: "removed" };
      if (insertedAfter !== null) {
        const at = fields.findIndex((item) => item.key === insertedAfter);
        fields.splice(at + 1, 0, field);
      } else {
        const next = oldKeys
          .slice(oldKeys.indexOf(key) + 1)
          .find((candidate) => newFields.has(candidate));
        const at = next === undefined ? 0 : fields.findIndex((item) => item.key === next);
        fields.splice(at, 0, field);
      }
      insertedAfter = key;
    }
    return fields;
  };
  const yaml = (keys: string[]) => keys.map((key) => `${key}: ${key.length}`).join("\n");

  test("消えたキーを差し込む位置は写した元と同じ", () => {
    const pool = ["a", "b", "c", "d", "e", "f", "g"];
    for (let seed = 1; seed <= 2000; seed += 1) {
      let state = seed;
      const pick = () => {
        const keys: string[] = [];
        for (const key of pool) {
          state = (state * 1103515245 + 12345) & 0x7fffffff;
          if (state % 3) keys.push(key);
        }
        state = (state * 1103515245 + 12345) & 0x7fffffff;
        return state % 2 ? keys : keys.reverse();
      };
      const before = yaml(pick());
      const after = yaml(pick());
      expect(
        frontmatterDiffFields(before, after).map(({ key, status }) => ({ key, status })),
        JSON.stringify({ before, after }),
      ).toEqual(reference(before, after));
    }
  });

  test("8万キーを消しても、キーの数に比例する手順で組み立てる", () => {
    const keys = Array.from({ length: 80_000 }, (_, i) => `k${i.toString(36)}`);
    const fields = frontmatterDiffFields(yaml(keys), null);
    expect(fields.length).toBe(80_000);
    expect(fields.every((field) => field.status === "removed")).toBe(true);
  });
});

describe("入れ子の表のセル", () => {
  /* 共通の長い見出しで新旧が対になる、1列×75行から75列×2行への変更 */
  const head = `head${"a".repeat(600)}`;
  const before = `|${head}|\n|-|\n${Array.from({ length: 74 }, (_, i) => `|${i % 10}|`).join("\n")}`;
  const after = `|${head}|${"b|".repeat(74)}\n|${"-|".repeat(75)}\n|${"c|".repeat(75)}`;
  const indent = (text: string, prefix: string) =>
    text
      .split("\n")
      .map((line) => `${prefix}${line}`)
      .join("\n");

  test.each([
    ["コールアウト", (table: string) => `> [!note]\n${indent(table, "> ")}`],
    ["脚注", (table: string) => `参照[^t]\n\n[^t]: 表\n${indent(table, "  ")}`],
  ])("%sの中の表は、片側ずつ実際に描くセルを数える", (_, wrap) => {
    const result = drawn(wrap(before), wrap(after), DEFAULT);
    expect(result.cells).toBe(75 + 150);
    /*
     * `projectBlock` で左右へ分けた後に描くセルの合計(レビューの実測と同じ299)。
     * 本文直下と同じ式では 76行 × 75列 × 2面 = 11,400 になって拒んでいた
     */
    expect(result.drawn).toBe(299);
    /* 左右の面(`projectBlock`)に現れる表のセルを数えた数と同じ */
    const aligned = alignMarkdownBlocks(
      withDiffBudget(UNLIMITED, () => messageBlockEntries(wrap(before), 1)).value,
      withDiffBudget(UNLIMITED, () => messageBlockEntries(wrap(after), 1)).value,
    );
    const faceCells = (blocks: readonly MarkdownDiffBlock[]): number =>
      blocks.reduce((sum, block) => {
        if (block.kind === "table")
          return sum + [...block.header, ...block.rows].reduce((n, row) => n + row.cells.length, 0);
        if (block.kind === "callout" || block.kind === "footnote") return sum + faceCells(block.blocks);
        if (block.kind === "quote" && block.blocks)
          return sum + faceCells(block.blocks as MarkdownDiffBlock[]);
        return sum;
      }, 0);
    const projected = (["old", "new"] as const).map((side) =>
      faceCells(aligned.blocks.flatMap((block) => projectBlock(block, side) ?? [])),
    );
    expect((projected[0] ?? 0) + (projected[1] ?? 0)).toBe(299);
  });
});

describe("行内の走査(続き)", () => {
  test("行内の走査の手間も予算に入り、直前は描けて1単位足りなければ止まる", () => {
    const line = "[".repeat(64_000);
    const { spent } = drawn(null, line);
    expect(drawn(null, line, { work: spent, cells: Infinity }).spent).toBe(spent);
    expect(renderMarkdownDiff(null, line, { work: spent - 1, cells: Infinity })).toMatchObject({
      limit: "work",
    });
  });
});

describe("普通の文書は既定の計算の予算に収まる", () => {
  const lines = (count: number, line: (i: number) => string) =>
    Array.from({ length: count }, (_, i) => line(i)).join("\n");

  test.each([
    [
      "6段の入れ子を含む箇条書き5,000行の小変更",
      lines(5000, (i) => `${"  ".repeat(i % 6)}- 項目 ${i}`),
      "- 項目 2500\n",
      "- 項目 2500 変更\n",
    ],
    [
      "入れ子のHTMLリスト10,000項目の小変更",
      `<ul>\n${lines(10_000, (i) =>
        i % 100 === 0 ? `<li>項目 ${i}<ul><li>子 ${i}</li></ul></li>` : `<li>項目 ${i}</li>`,
      )}\n</ul>`,
      "<li>項目 5001</li>",
      "<li>項目 5001 変更</li>",
    ],
    [
      "コード30,000行の1行変更",
      `\`\`\`ts\n${lines(30_000, (i) => `const value${i} = ${i};`)}\n\`\`\``,
      "const value15000 = 15000;",
      "const value15000 = 15001;",
    ],
  ])("%s", (_, before, from, to) => {
    const after = before.replace(from, to);
    expect(after).not.toBe(before);
    expect(renderMarkdownDiff(before, after, DEFAULT).limit).toBeUndefined();
    /* 畳まずに全部を描くと、描く要素の数の上限で止まる */
    expect(renderMarkdownDiff(before, after, undefined, { fold: false }).limit).toBe("elements");
  });

  test.each([
    ["6段の入れ子を含む箇条書き5,000行の小変更", "- 項目 2500\n", "- 項目 2500 変更\n",
      lines(5000, (i) => `${"  ".repeat(i % 6)}- 項目 ${i}`)],
    ["コード30,000行の1行変更", "const value15000 = 15000;", "const value15000 = 15001;",
      `\`\`\`ts\n${lines(30_000, (i) => `const value${i} = ${i};`)}\n\`\`\``],
  ])("%sは、変更の無い区間を畳んで既定の上限の内側で描く", (_, from, to, before) => {
    const result = renderMarkdownDiff(before, before.replace(from, to));
    if (result.limit !== undefined) throw new Error(result.limit);
    expect(result.elements).toBeLessThan(5_000);
  });

  /*
   * 1つの項目に入れ子のリストを持つHTMLリストは、全体を1行へつなぐ(`htmlListBlocks` の `joined`)。
   * 1つのブロックなので畳めず、上限で止まる(parliamentも1行として描く)
   */
  test("1行へつないだ入れ子のHTMLリスト10,000項目は、畳めないので上限で止まる", () => {
    const before = `<ul>\n${lines(10_000, (i) =>
      i % 100 === 0 ? `<li>項目 ${i}<ul><li>子 ${i}</li></ul></li>` : `<li>項目 ${i}</li>`,
    )}\n</ul>`;
    const after = before.replace("<li>項目 5001</li>", "<li>項目 5001 変更</li>");
    expect(renderMarkdownDiff(before, after).limit).toBe("elements");
  });

  test("frontmatterのリスト1,000行の全置換", () => {
    const note = (seed: number) =>
      `---\ntags:\n${lines(1000, (i) => `  - ${noise(8, i * 2 + seed)}`)}\n---\n本文`;
    expect(renderMarkdownDiff(note(1), note(2)).limit).toBeUndefined();
  });

  test("frontmatterの4,900キーの削除", () => {
    const before = `---\n${lines(4900, (i) => `key${i}: 値${i}`)}\n---\n本文`;
    expect(renderMarkdownDiff(before, "本文").limit).toBeUndefined();
  });
});

describe("入れ子のコンテナの比較キー", () => {
  const nest = (depth: number, body: string) =>
    body
      .split("\n")
      .map((line) => `${">".repeat(depth)} ${line}`)
      .join("\n");

  test("32段の引用でも、コンテナのキーは子の数に比例する手間で作る", () => {
    /*
     * 6周目のレビューの入力。子を整列するたびに子孫全体のキーを作り直し、延べ4.4億字のキーを
     * 作っていた。コンテナのキーは予算に入るので、使った手間の差で、キーの手間が段の数に比例することを見る
     */
    const UNLIMITED_ALL = { work: Infinity, cells: Infinity, elements: Infinity };
    const spentAt = (depth: number) => {
      const text = Array(32).fill(`${">".repeat(depth)}漢${"* *b".repeat(4085)}`).join("\n");
      const result = renderMarkdownDiff(`${text}x`, `${text}y`, UNLIMITED_ALL);
      if (result.limit !== undefined) throw new Error(result.limit);
      return result.spent;
    };
    const one = spentAt(1);
    /* 1段増えるごとの手間は、本文の長さ(片側52万字)より十分に小さい */
    expect((spentAt(32) - one) / 31).toBeLessThan(300_000);
    expect(renderMarkdownDiff(`${"> ".repeat(32)}a`, `${"> ".repeat(32)}b`).limit).toBeUndefined();
  });

  test("中身が同じ入れ子は変わらず、どこか1つが変われば変わったと出る", () => {
    const body = "> [!note] 題\n> 本文\n> > 深い本文\n\n段落";
    for (const depth of [1, 2, 8]) {
      const text = nest(depth, body);
      expect(drawn(text, text).changed).toBe(false);
      for (const [from, to] of [
        ["深い本文", "深い本文を直す"],
        ["[!note]", "[!tip]"],
        ["題", "別の題"],
      ]) {
        const result = drawn(text, text.replace(from!, to!));
        expect(result.changed).toBe(true);
        expect(result.rows.filter((row) => row.kind === "block" && row.block.status !== "equal")).toHaveLength(1);
      }
    }
  });
});

describe("CRLFの文書", () => {
  const crlf = (text: string) => text.replaceAll("\n", "\r\n");
  const before = "---\ntitle: 前\n---\n# 見出し\n\n- 項目\n- [ ] タスク\n\n> [!note] 題\n> 本文\n";
  const after = before.replace("title: 前", "title: 後").replace("- 項目", "- 項目を直す");

  test("CRLFをLFへそろえてから行へ分け、LFの文書と同じ形で描く", () => {
    const lf = drawn(before, after);
    const cr = drawn(crlf(before), crlf(after));
    expect(JSON.stringify(cr.rows)).toBe(JSON.stringify(lf.rows));
    expect(JSON.stringify(cr.metaFields)).toBe(JSON.stringify(lf.metaFields));
    const kinds = cr.rows.flatMap((row) => (row.kind === "block" ? [row.block.kind] : []));
    expect(kinds).toEqual(expect.arrayContaining(["heading", "bullet", "callout"]));
  });

  test("frontmatterの変更がCRLFでも出る", () => {
    const result = drawn(crlf(before), crlf(after));
    expect(result.metaHasChanges).toBe(true);
    expect(result.metaFields.find((field) => field.key === "title")?.status).toBe("modified");
  });

  test("行末だけをCRLFへ変えた版は、描画の上では変わっていない", () => {
    const result = drawn(before, crlf(before));
    expect(result.changed).toBe(false);
    expect(result.metaHasChanges).toBe(false);
  });

  test("改行に続かない \\r は行に残す", () => {
    const result = drawn(null, "a\rb\n");
    expect(JSON.stringify(result.rows)).toContain("a\\rb");
  });
});

/* 2段目のレビューの3: 画像自体の変更を見落として畳まない(owlery の e5b3c121 の形) */
describe("変更ファイル一覧に結ばれた画像", () => {
  const sections = (image: string) =>
    [
      "# セキュリティ",
      "",
      ...Array.from({ length: 6 }, (_, i) => `## 節 ${i}\n\n本文 ${i}\n`),
      image,
      "",
      ...Array.from({ length: 6 }, (_, i) => `## 後 ${i}\n\n本文 ${i}\n`),
    ].join("\n");
  const note = sections("![[セキュリティ.webp]]");
  const embeds = {
    files: [
      { path: "shared/images/projects/セキュリティ.webp", status: "modified" as const },
      { path: "shared/projects/セキュリティ.md", status: "modified" as const },
    ],
    oldPath: "shared/projects/セキュリティ.md",
    newPath: "shared/projects/セキュリティ.md",
  };

  test("画像の行を変更として残し、前後だけを畳む", () => {
    const plain = renderMarkdownDiff(note, note, UNLIMITED);
    const bound = renderMarkdownDiff(note, note, UNLIMITED, {}, embeds);
    if (plain.limit || bound.limit) throw new Error("描けるはず");
    // 一覧を渡さなければ、字が同じ本文は丸ごと畳む。
    expect(plain.changed).toBe(false);
    expect(bound.changed).toBe(true);
    const modified = bound.rows.filter((row) => row.kind === "block" && row.block.status === "modified");
    expect(modified).toHaveLength(1);
    expect(JSON.stringify(modified)).toContain("セキュリティ.webp");
    expect(bound.bindings.new.get("セキュリティ.webp")?.path).toBe("shared/images/projects/セキュリティ.webp");
  });

  test("表の中の画像も、その行だけを変更にする", () => {
    const table = "| 名前 | 絵 |\n| --- | --- |\n| A | ![[stand.webp]] |\n| B | なし |\n";
    const result = renderMarkdownDiff(table, table, UNLIMITED, { fold: false }, {
      files: [{ path: "images/stand.webp", status: "modified" }],
      oldPath: "a.md",
      newPath: "a.md",
    });
    if (result.limit) throw new Error("描けるはず");
    const block = result.rows.find((row) => row.kind === "block" && row.block.kind === "table");
    if (block?.kind !== "block" || block.block.kind !== "table") throw new Error("表のはず");
    expect(block.block.rows.map((row) => row.status)).toEqual(["modified", "equal"]);
  });

  /* 2段目のレビューの4: owlery の 485bcce2 の形。短縮形をフォルダの違う画像へ結ぶ */
  test("Wikiリンクの短縮形は、一覧で一意に決まる画像へ結ぶ", () => {
    const before = "# 申し送り\n\n本文\n";
    const after = "# 申し送り\n\n本文\n\n![[mimizou-handoff-2026-10-22-1.webp]]\n";
    const result = renderMarkdownDiff(before, after, UNLIMITED, {}, {
      files: [
        { path: "shared/images/mimizou-handoff/mimizou-handoff-2026-10-22-1.webp", status: "added" },
        { path: "shared/reports/申し送り.md", status: "modified" },
      ],
      oldPath: "shared/reports/申し送り.md",
      newPath: "shared/reports/申し送り.md",
    });
    if (result.limit) throw new Error("描けるはず");
    expect(result.bindings.new.get("mimizou-handoff-2026-10-22-1.webp")).toEqual({
      path: "shared/images/mimizou-handoff/mimizou-handoff-2026-10-22-1.webp",
      oldPath: null,
      status: "added",
    });
  });
});

/* 2段目のレビューの5: 画像の記法を変えたら、旧版の画像は旧版の探索規則のまま */
test("画像の探索規則が変わったら、新旧の画像を別のトークンとして残す", () => {
  const result = drawn("![[logo.png]]\n", "![](logo.png)\n");
  const block = result.rows.find((row) => row.kind === "block");
  if (block?.kind !== "block" || !("runs" in block.block)) throw new Error("段落のはず");
  const scopes = (mark: string) =>
    block.block.runs
      .filter((run) => run.mark === mark || run.mark === "equal")
      .flatMap((run) => run.tokens)
      .flatMap((token) => (token.kind === "imageEmbed" && token.source === "path" ? [token.scope] : []));
  expect(scopes("del")).toEqual(["vault"]);
  expect(scopes("ins")).toEqual(["cwd"]);
});

test("その版に無い側は空の本文と区別する", () => {
  const added = drawn(null, "");
  const same = drawn("", "");
  expect(added.rows.length).toBe(1);
  expect(added.changed).toBe(true);
  expect(same.changed).toBe(false);
});
