import { createHash } from "node:crypto";
import { describe, expect, test } from "vitest";
import { changedHunks, foldRemovedBlocks } from "./diff-view";
import {
  alignMarkdownBlocks,
  cellMark,
  displayMark,
  formattingMark,
  keyIdCount,
  type DiffSide,
  type DiffTableBlock,
  type MarkdownDiffBlock,
  type MarkedRun,
  pairTableRows,
  projectBlock,
  tableColumns,
} from "./markdown-diff";
import { messageBlockEntries } from "./message-tokens";
import { alignMarkdownDiff } from "./render-diff";

/** 入力は実際のトークナイザを通す(整列の契約は `messageBlockEntries` の出力に対して成り立つ) */
const align = (oldText: string, newText: string): MarkdownDiffBlock[] =>
  alignMarkdownBlocks(messageBlockEntries(oldText), messageBlockEntries(newText)).blocks;

/** 整列した行の**原文での位置**。`blocks` と同じ添字で並ぶ */
const spans = (oldText: string, newText: string) =>
  alignMarkdownBlocks(messageBlockEntries(oldText), messageBlockEntries(newText)).spans;

/** run を `[印, 文字]` の並びへ均す */
const marks = (runs: readonly MarkedRun[]): [string, string][] =>
  runs.map((run) => [run.mark, run.tokens.map((token) => token.text).join("")]);

/** run の可視テキストを連ねる(印は落とす) */
const runsText = (runs: readonly MarkedRun[]): string =>
  runs.map((run) => run.tokens.map((token) => token.text).join("")).join("");

/** コンテナごとの行内差分を集める。入れ子も同じトークンの新旧を保持することを検証する。 */
const blockRuns = (block: MarkdownDiffBlock): MarkedRun[] => {
  switch (block.kind) {
    case "footnote":
      return block.blocks.flatMap(blockRuns);
    case "callout":
      return [...block.title, ...block.blocks.flatMap(blockRuns)];
    case "table":
      return [...block.header, ...block.rows].flatMap((row) => row.cells.flat());
    case "quote":
      return block.blocks
        ? block.blocks.flatMap(blockRuns)
        : block.lines.flatMap((line) => line.runs);
    case "code":
    case "svg":
    case "mermaid":
      return [];
    default:
      return block.runs;
  }
};

describe("入れ子の描画差分", () => {
  const tokens = (runs: MarkedRun[]) => {
    const result: MarkedRun["tokens"] = [];
    for (const token of runs.flatMap((run) => run.tokens)) {
      const last = result.at(-1);
      if (last && JSON.stringify({ ...last, text: "" }) === JSON.stringify({ ...token, text: "" }))
        result[result.length - 1] = { ...last, text: last.text + token.text };
      else result.push(token);
    }
    return result;
  };
  // 印を除いたコンテナ・本文を比較する。期待側も原文から独立に解析する。
  const tree = (block: MarkdownDiffBlock): unknown => {
    if (block.kind === "quote")
      return block.blocks
        ? ["quote", block.blocks.map(tree)]
        : ["quote", block.lines.map((line) => tokens(line.runs))];
    if (block.kind === "callout")
      return ["callout", block.type, block.titled, tokens(block.title), block.blocks.map(tree)];
    if (block.kind === "footnote") return ["footnote", block.id, block.blocks.map(tree)];
    if (block.kind === "code") return ["code", block.lines.map((line) => line.text)];
    if (block.kind === "table")
      return [
        "table",
        ...[block.header, block.rows].map((rows) => rows.map((row) => row.cells.map(tokens))),
      ];
    if (block.kind === "svg" || block.kind === "mermaid") return [block.kind, block.text];
    return [block.kind, tokens(block.runs)];
  };
  const pairs = [
    ["> a\n> b\n> c", "> a\n>> b\n> c"],
    ["> a", ">>> a"],
    [">> a", "> a"],
    [">", ">>"],
    ["> [!note] 題\n> 本文", ">> [!note] 題\n>> 本文"],
    ["> 親\n>> 本文\n> 後", "> 親\n>> [!note]\n>> 本文\n> 後"],
    ["> [!note] 外\n>> [!note] 内\n>> 共通の本文", "> [!note] 外\n>> [!warning] 内\n>> 共通の本文"],
    ["> 親\n>> [!note] 旧題\n>> 共通の本文", "> 親\n>> [!note] 新題\n>> 共通の本文"],
    ["> [!note] 外\n>> [!unknown]", "> [!note] 外\n>> [!unknown] 題"],
    ["> [!note] 外\n>> 子\n>>> 孫\n>> 後", "> [!note] 外\n>> 子\n>>> 孫\n>>> 追加\n>> 後"],
    [`${">".repeat(32)} 本文`, `${">".repeat(33)} 本文`],
    ["> 親\n>> [表示](./x.md#a)", "> 親\n>> [表示](./x.md#b)"],
    ["> 親\n>> [!note] ![[face.webp|24x24]]", "> 親\n>> [!note] ![[face.webp|48x48]]"],
    ["> 親\n>> **重要**な語", "> 親\n>> **重要**な変更語"],
    ["重要な話", "**重要**な話"],
    ["**重要**な話", "重要な話"],
    ["- **[開く](a.md)** と *斜体*", "- [開く](a.md) と ~~斜体~~"],
    ["> **太字** と 変更前", "> 太字 と 変更後"],
    ["文中の **alpha one** です", "文中の alpha two です"],
    ["文中の alpha one です", "文中の **alpha two** です"],
    ["| 列 |\n|---|\n| `コード` |", "| 列 |\n|---|\n| コード |"],
    ["<ul><li>項目</li></ul>", "<ul><li>**項目**</li></ul>"],
  ];

  test.each(pairs)("左右投影がそれぞれの原文の木を復元する: %s → %s", (before, after) => {
    const blocks = align(before, after);
    expect(blocks.some((block) => block.status !== "equal")).toBe(true);
    for (const [side, source] of [
      ["old", before],
      ["new", after],
    ] as const) {
      const projected = blocks.flatMap((block) => projectBlock(block, side) ?? []);
      expect(projected.map(tree)).toEqual(align(source, source).map(tree));
    }
  });

  test("深さだけの変更で親の前後に行内差分を付けない", () => {
    const block = align("> a\n> b\n> c", "> a\n>> b\n> c")[0];
    expect(block.status).toBe("modified");
    if (block.kind !== "quote" || !block.blocks) throw new Error("複合quote");
    expect(block.blocks.map((child) => [child.kind, child.status])).toEqual([
      ["line", "equal"],
      ["line", "removed"],
      ["quote", "added"],
      ["line", "equal"],
    ]);
  });

  test("内側の引用とcalloutの変更は、その階層で削除と追加になる", () => {
    const block = align(
      "> 親の共通本文\n>> 子\n> 後",
      "> 親の共通本文\n>> [!note]\n>> 子\n> 後",
    )[0];
    if (block.kind !== "quote" || !block.blocks) throw new Error("複合quote");
    expect(
      block.blocks
        .filter((inner) => inner.status !== "equal")
        .map((inner) => [inner.kind, inner.status]),
    ).toEqual([
      ["quote", "removed"],
      ["callout", "added"],
    ]);
  });

  test.each([
    [">> 本文", "> > 本文"],
    [
      '!!! note "外"\n    !!! caution "内"\n        本文\n    戻る',
      "> [!note] 外\n>> [!caution] 内\n>> 本文\n> 戻る",
    ],
  ])("等価な入れ子記法をequalとする: %s", (before, after) => {
    expect(align(before, after).map((block) => block.status)).toEqual(["equal"]);
  });

  test("非入れ子の固定入力の整列と左右投影は実装前のJSONを保つ", () => {
    const fixed =
      '>  空白 **太字**\n>\n> # 見出し\n> - 項目\n> ```\n> code\n> ```\n> | a |\n> |---|\n> !!! note\n\n> [!unknown]\n> ![[face.webp|24x24]] [表示](https://example.com/a#b)\n> 末尾  \n\n!!! note "題"\n    - 項目\n    ```\n    > [!caution] コード\n    ```\n    | a |\n    |---|\n\n参照[^a]\n\n[^a]: 定義\n';
    const diff = alignMarkdownBlocks(
      messageBlockEntries(fixed, 7),
      messageBlockEntries(fixed.replace("末尾", "変更後"), 7),
    );
    const json = JSON.stringify([
      diff,
      ...(["old", "new"] as const).map((side) =>
        diff.blocks.map((block) => projectBlock(block, side)),
      ),
    ]);
    expect(createHash("sha256").update(json).digest("hex")).toBe(
      "7bc016dcb7f9db419217a403ec9123e2e87823e826c507bc309d2c9d71e5fdfa",
    );
  });
});

describe("アンカーと埋め込み寸法の描画差分", () => {
  const links = [
    ["plainLink", (fragment: string) => `[表示](./x.md${fragment})`],
    ["imageLink", (fragment: string) => `[表示](./x.png${fragment})`],
    ["wikilink", (fragment: string) => `[[note${fragment}|表示]]`],
  ] as const;

  test.each(links)("%s: アンカーだけの変更を丸ごと del + ins にする", (kind, source) => {
    for (const [before, after] of [
      ["#a", "#b"],
      ["", "#a"],
      ["#a", ""],
      ["", "#"],
    ]) {
      const blocks = align(source(before), source(after));
      expect(blocks).toHaveLength(1);
      expect(blocks[0].status).toBe("modified");
      const runs = blockRuns(blocks[0]);
      expect(marks(runs)).toEqual([
        ["del", "表示"],
        ["ins", "表示"],
      ]);
      expect(runs.map((run) => run.tokens[0].kind)).toEqual([kind, kind]);
      expect(changedHunks(foldRemovedBlocks(blocks, false))).toHaveLength(1);
      expect(align(source(after), source(after))[0].status).toBe("equal");
    }
  });

  test.each([
    ["幅だけ", "|100", "|200"],
    ["高さだけ", "|100x50", "|100x80"],
    ["幅の追加", "", "|100"],
    ["幅の削除", "|100", ""],
    ["高さの追加", "|100", "|100x50"],
    ["高さの削除", "|100x50", "|100"],
  ])("imageEmbed: %sの変更と左右の寸法を保持する", (_name, before, after) => {
    const oldText = `![[x.png${before}]]`;
    const newText = `![[x.png${after}]]`;
    const blocks = align(oldText, newText);
    expect(blocks).toHaveLength(1);
    expect(blocks[0].status).toBe("modified");
    expect(marks(blockRuns(blocks[0]))).toEqual([
      ["del", "x.png"],
      ["ins", "x.png"],
    ]);
    for (const [side, text] of [
      ["old", oldText],
      ["new", newText],
    ] as const) {
      const face = projectBlock(blocks[0], side);
      if (!face) throw new Error("左右とも面を持つはず");
      const original = messageBlockEntries(text)[0].block;
      if (original.kind !== "line") throw new Error("line のはず");
      expect(blockRuns(face).flatMap((run) => run.tokens)).toEqual(original.tokens);
      expect(align(text, text)[0].status).toBe("equal");
    }
    expect(changedHunks(foldRemovedBlocks(blocks, false))).toHaveLength(1);
  });

  const containers = [
    ["テーブルのセル", (text: string) => `| 項目 |\n| --- |\n| ${text.replaceAll("|", "\\|")} |`],
    ["calloutの中", (text: string) => `> [!note]\n> ${text}`],
    ["calloutの題", (text: string) => `> [!note] ${text}\n> 本文`],
    ["引用", (text: string) => `> ${text}`],
    ["箇条書き", (text: string) => `- ${text}`],
    ["脚注の定義", (text: string) => `[^a]: ${text}`],
  ] as const;
  const changes = [
    ...links.map(([kind, source]) => [kind, source("#a"), source("#b")] as const),
    ["imageEmbed", "![[x.png|100]]", "![[x.png|200x50]]"],
  ] as const;

  for (const [container, wrap] of containers) {
    test.each(changes)(
      `${container}: %sの変更を行内・左右投影・hunkへ伝える`,
      (_kind, before, after) => {
        const blocks = align(wrap(before), wrap(after));
        expect(blocks).toHaveLength(1);
        expect(blocks[0].status).toBe("modified");
        const runs = blockRuns(blocks[0]).filter((run) => run.mark !== "equal");
        expect(runs.map((run) => run.mark)).toEqual(["del", "ins"]);
        for (const [side, text, mark] of [
          ["old", before, "del"],
          ["new", after, "ins"],
        ] as const) {
          const face = projectBlock(blocks[0], side);
          if (!face) throw new Error("左右とも面を持つはず");
          const original = messageBlockEntries(text)[0].block;
          if (original.kind !== "line") throw new Error("line のはず");
          expect(
            blockRuns(face)
              .filter((run) => run.mark === mark)
              .flatMap((run) => run.tokens),
          ).toEqual(original.tokens);
        }
        expect(changedHunks(foldRemovedBlocks(blocks, false))).toHaveLength(1);
        expect(align(wrap(after), wrap(after))[0].status).toBe("equal");
      },
    );
  }
});

/** ブロックを `status:kind:可視テキスト` の1行へ均す */
const summary = (blocks: readonly MarkdownDiffBlock[]): string[] =>
  blocks.map((block) => {
    const body =
      block.kind === "footnote"
        ? summary(block.blocks).join("/")
        : block.kind === "callout"
          ? /* `題[中身]`。中身は同じ均し方を1段だけ潜って `/` で連ねる */
            `${block.titled ? runsText(block.title) : `!${block.type}`}[${summary(block.blocks).join("/")}]`
          : block.kind === "code"
            ? block.lines.map((line) => `${line.status[0]}${line.text}`).join("/")
            : block.kind === "table"
              ? [...block.header, ...block.rows]
                  .map(
                    (row) =>
                      `${row.status[0]}${row.cells
                        .map((cell) =>
                          cell.map((run) => run.tokens.map((t) => t.text).join("")).join(""),
                        )
                        .join("|")}`,
                  )
                  .join("/")
              : block.kind === "quote"
                ? (block.lines ?? [])
                    .map(
                      (line) =>
                        `${line.status[0]}${line.runs.map((r) => r.tokens.map((t) => t.text).join("")).join("")}`,
                    )
                    .join("/")
                : block.kind === "svg" || block.kind === "mermaid"
                  ? block.text
                  : block.runs.map((run) => run.tokens.map((t) => t.text).join("")).join("");
    return `${block.status}:${block.kind}:${body}`;
  });

describe("alignMarkdownBlocks", () => {
  test("同じ本文はすべて equal", () => {
    expect(summary(align("# 見出し\n\n本文", "# 見出し\n\n本文"))).toEqual([
      "equal:heading:見出し",
      "equal:line:",
      "equal:line:本文",
    ]);
  });

  test("行の追加は added、削除は removed", () => {
    expect(summary(align("a\nc", "a\nb\nc"))).toEqual([
      "equal:line:a",
      "added:line:b",
      "equal:line:c",
    ]);
    expect(summary(align("a\nb\nc", "a\nc"))).toEqual([
      "equal:line:a",
      "removed:line:b",
      "equal:line:c",
    ]);
  });

  test("1語だけ変わった行は modified になり、行内に ins / del が付く", () => {
    const blocks = align("差分は before で見る", "差分は tsuzura で見る");
    expect(blocks).toHaveLength(1);
    const block = blocks[0];
    expect(block.status).toBe("modified");
    if (block.kind !== "line") throw new Error("line のはず");
    expect(marks(block.runs)).toEqual([
      ["equal", "差分は "],
      ["del", "before"],
      ["ins", "tsuzura"],
      ["equal", " で見る"],
    ]);
  });

  test("日本語は語の境界で割れる(空白が無くても行全体が赤緑にならない)", () => {
    const blocks = align("差分表示を内製化する", "差分表示を外注する");
    const block = blocks[0];
    if (block.kind !== "line") throw new Error("line のはず");
    const changed = marks(block.runs).filter(([mark]) => mark !== "equal");
    expect(changed.length).toBeGreaterThan(0);
    /* 行まるごとが del + ins になっていない = 共通部分が残っている */
    expect(marks(block.runs).some(([mark, text]) => mark === "equal" && text.length > 0)).toBe(
      true,
    );
  });

  test("コンテナの種別が違えば modified にしない(段落 → 見出しは消して足す)", () => {
    expect(summary(align("差分表示の内製化", "# 差分表示の内製化"))).toEqual([
      "removed:line:差分表示の内製化",
      "added:heading:差分表示の内製化",
    ]);
  });

  test("似ていない置換は対にせず、削除と追加を別々に出す", () => {
    expect(summary(align("りんごとみかん", "全然ちがう文章です"))).toEqual([
      "removed:line:りんごとみかん",
      "added:line:全然ちがう文章です",
    ]);
  });

  test("まるごと書き直された節は、削除をまとめてから追加をまとめて出す", () => {
    /* 1行ずつ互い違いに並べると、どちらが旧でどちらが新か目で追えなくなる */
    const before = ["りんご", "みかん"].join("\n");
    const after = ["全然ちがう話", "こちらも別物"].join("\n");
    expect(summary(align(before, after))).toEqual([
      "removed:line:りんご",
      "removed:line:みかん",
      "added:line:全然ちがう話",
      "added:line:こちらも別物",
    ]);
  });

  test("対になった行は位置を保ち、対にならなかったぶんはその前へ寄る", () => {
    const before = ["まったく別の行です", "差分は before で見る"].join("\n");
    const after = ["ぜんぜん違う内容", "差分は tsuzura で見る"].join("\n");
    expect(summary(align(before, after))).toEqual([
      "removed:line:まったく別の行です",
      "added:line:ぜんぜん違う内容",
      "modified:line:差分は beforetsuzura で見る",
    ]);
  });

  test("可視テキストが同じでもリンク先が変われば modified", () => {
    const blocks = align("[仕様](https://a.example/x)", "[仕様](https://b.example/x)");
    expect(blocks).toHaveLength(1);
    expect(blocks[0].status).toBe("modified");
  });

  test("装飾だけの変更も modified として拾う", () => {
    const blocks = align("**重要**な話", "重要な話");
    expect(blocks).toHaveLength(1);
    expect(blocks[0].status).toBe("modified");
  });

  test("太字のリンクは行き先だけの変更も太字の解除も拾う", () => {
    const before = "**[開く](https://a.example)**";
    expect(align(before, "**[開く](https://b.example)**")[0].status).toBe("modified");
    expect(align(before, "[開く](https://a.example)")[0].status).toBe("modified");
  });

  /*
   * 装飾の中のリンクは `decor` を持つ `link` トークンとして出るので、**装飾を外しただけの行**は
   * 種別でも行き先でも可視テキストでも差が出ない ── キーが `decor` を持たないと equal に落ちる
   * (装飾を外す側は上の「太字の解除も拾う」で確かめる)。
   */
  test("装飾が同じリンクは equal のまま(装飾をキーに入れても行が揺れない)", () => {
    const line = "**[開く](https://a.example)** を検分";
    expect(summary(align(line, line))).toEqual(["equal:line:開く を検分"]);
  });

  test("リンクの表示文字が変わったら、リンクごと del + ins で出る(印が消えない)", () => {
    /* 先頭が一致するからといってリンク全体を equal へ吸わせると、変更が1つも見えなくなる */
    const blocks = align("[foo old bar](https://x.example)", "[foo new bar](https://x.example)");
    const block = blocks[0];
    expect(block.status).toBe("modified");
    if (block.kind !== "line") throw new Error("line のはず");
    expect(marks(block.runs)).toEqual([
      ["del", "foo old bar"],
      ["ins", "foo new bar"],
    ]);
  });

  /*
   * 行き先だけが変わった行。可視テキストが1文字も動かないので
   * 語の差分には境界が無く、拾わないと**行は `modified` なのに行内に色が1つも出ない**。
   */
  test("表示が同じで行き先だけ変わったリンクは、丸ごと del + ins で出る", () => {
    const blocks = align("[表示](https://a.example)", "[表示](https://b.example)");
    const block = blocks[0];
    expect(block.status).toBe("modified");
    if (block.kind !== "line") throw new Error("line のはず");
    /* 行き先の文字列は出さない ── 出るのは書かれた表示文字だけ */
    expect(marks(block.runs)).toEqual([
      ["del", "表示"],
      ["ins", "表示"],
    ]);
  });

  test("行き先が変わったのは1つだけなら、その手前と後ろは equal のまま", () => {
    const blocks = align("前 [表示](a.md) 後", "前 [表示](b.md) 後");
    const block = blocks[0];
    if (block.kind !== "line") throw new Error("line のはず");
    expect(marks(block.runs)).toEqual([
      ["equal", "前 "],
      ["del", "表示"],
      ["ins", "表示"],
      ["equal", " 後"],
    ]);
  });

  /*
   * 行き先の**並び**だけを比べていた頃は、
   * どちらも `a.md, b.md` になるので**リンクの境界が動いただけの変更が equal へ落ちていた**
   * (`b` の字の行き先が変わっているのに、行内に色が1つも出ない)。
   */
  test("行き先の並びが同じでも、リンクの境界が動いたら del + ins で出る", () => {
    const blocks = align("[ab](a.md)[cd](b.md)", "[a](a.md)[bcd](b.md)");
    const block = blocks[0];
    expect(block.status).toBe("modified");
    if (block.kind !== "line") throw new Error("line のはず");
    expect(marks(block.runs)).toEqual([
      ["del", "abcd"],
      ["ins", "abcd"],
    ]);
  });

  test("1リンクが地の文+同じリンクへ割れたら del + ins で出る", () => {
    const blocks = align("[表示](a.md)", "表[示](a.md)");
    const block = blocks[0];
    expect(block.status).toBe("modified");
    if (block.kind !== "line") throw new Error("line のはず");
    expect(marks(block.runs)).toEqual([
      ["del", "表示"],
      ["ins", "表示"],
    ]);
  });

  test.each([
    ["**中央口**で赤い傘", "中央口で**赤い傘**", ["中央口", "赤い傘"]],
    ["集合は午前10時です", "集合は**午前10時**です", ["午前10時"]],
    ["**午前中**", "**午前**中", ["中"]],
    ["集合<br>場所は駅です", "集合<br>場所は**駅**です", ["駅"]],
    ["**[地図](https://example.org)**を見る", "[地図](https://example.org)を見る", ["地図"]],
    ["前*斜体*と~~削除~~後", "前斜体と削除後", ["斜体", "削除"]],
  ])("TSUZURA: 装飾が変わった語だけを左右と1列で強調する: %s → %s", (before, after, words) => {
    const block = align(before, after)[0];
    for (const side of ["old", "new", "unified"] as const) {
      const face = side === "unified" ? block : projectBlock(block, side);
      if (face?.kind !== "line") throw new Error("line のはず");
      const changed = face.runs.filter(run => displayMark(run) !== "equal");
      expect(changed.map(run => runsText([run]))).toEqual(words);
      expect(cellMark(face.runs)).toBe(side === "old" ? "del" : "ins");
      expect(runsText(face.runs)).toBe(runsText(blockRuns(align(after, after)[0])));
    }
  });

  test.each([
    ["`foo`.bar を呼ぶ", "`foo.bar` を呼ぶ", "foo", "foo.bar", "foo.bar"],
    ["`abc`d", "a`bcd`", "abc", "bcd", "abcd"],
    ["a`bcd`", "`abc`d", "bcd", "abc", "abcd"],
    ["前`ab`後", "前a<br>b後", "ab", "", "ab"],
  ])("TSUZURA: コードの枠を途中で分けない: %s → %s", (before, after, oldCode, newCode, word) => {
    const block = align(before, after)[0];
    for (const side of ["old", "new", "unified"] as const) {
      const face = side === "unified" ? block : projectBlock(block, side);
      if (face?.kind !== "line") throw new Error("line のはず");
      const code = side === "old" ? oldCode : newCode;
      const tokens = face.runs.flatMap(run => run.tokens);
      expect(tokens.filter(token => token.kind === "code").map(token => token.text)).toEqual(code ? [code] : []);
      expect(runsText(face.runs.filter(run => displayMark(run) !== "equal"))).toBe(word);
      expect(runsText(face.runs)).toBe(runsText(blockRuns(align(after, after)[0])));
    }
  });

  test("TSUZURA: 装飾と本文を一緒に変えた行は左右だけに背景を付ける", () => {
    const block = align("集合は**駅**の北口", "集合は駅の南口")[0];
    if (block.kind !== "line") throw new Error("line のはず");
    expect(formattingMark(block.runs)).toBeUndefined();
    for (const side of ["old", "new"] as const) {
      const face = projectBlock(block, side);
      if (face?.kind !== "line") throw new Error("line のはず");
      expect(formattingMark(face.runs)).toBe(side === "old" ? "del" : "ins");
    }
  });

  test.each([
    ["**alpha one**", "alpha two"],
    ["alpha one", "**alpha two**"],
    ["`one beta`", "two beta"],
    ["**one beta**", "two beta"],
    ["**one two**", "one three"],
  ])("TSUZURA: 装飾の中の語も変えた1列で前後の本文を重ねない: %s → %s", (before, after) => {
    const line = (word: string) => `変更のない前置き ${word} 共通の末尾`;
    const block = align(line(before), line(after))[0];
    if (block.kind !== "line") throw new Error("line のはず");
    const runs = marks(block.runs);
    expect(runs[0]).toEqual(["equal", "変更のない前置き "]);
    expect(runs.at(-1)).toEqual(["equal", " 共通の末尾"]);
    expect(runsText(block.runs).match(/変更のない前置き|共通の末尾/g)).toEqual(["変更のない前置き", "共通の末尾"]);
  });

  test("見出しの明示idだけが変わっても modified として出る", () => {
    expect(summary(align("## 送信状態 {#a}", "## 送信状態 {#b}"))).toEqual([
      "modified:heading:送信状態",
    ]);
  });

  test("行き先を持つトークンは途中で割らず丸ごと印が付く", () => {
    const blocks = align("見た [abc1234](https://a.example) を", "見た [abc1234def](https://a.example) を");
    const block = blocks[0];
    if (block.kind !== "line") throw new Error("line のはず");
    /* リンクが割れずに旧と新の1つずつで出る。割れていれば字の一部だけを持つリンクが混ざる */
    expect(
      block.runs.flatMap((run) =>
        run.tokens.filter((token) => token.kind === "link").map((token) => [run.mark, token.text]),
      ),
    ).toEqual([
      ["del", "abc1234"],
      ["ins", "abc1234def"],
    ]);
  });

  test("テーブルは行単位で整列する(ブロックまるごとの入れ替えにしない)", () => {
    const table = (rows: string[]): string => ["| a | b |", "|---|---|", ...rows].join("\n");
    const blocks = align(table(["| 1 | 2 |"]), table(["| 1 | 2 |", "| 3 | 4 |"]));
    expect(summary(blocks)).toEqual(["modified:table:ea|b/e1|2/a3|4"]);
  });

  test("テーブルの1セルだけの変更はそのセルに ins / del が付く", () => {
    const before = ["| 名前 | 状態 |", "|---|---|", "| 山田 | doing |"].join("\n");
    const after = ["| 名前 | 状態 |", "|---|---|", "| 山田 | done |"].join("\n");
    const block = align(before, after)[0];
    if (block.kind !== "table") throw new Error("table のはず");
    const row = block.rows[0];
    expect(row.status).toBe("modified");
    expect(marks(row.cells[1])).toEqual([
      ["del", "doing"],
      ["ins", "done"],
    ]);
  });

  test("コードフェンスは中の行単位。変わった行は削除+追加で出る", () => {
    const before = ["```ts", "const a = 1;", "const b = 2;", "```"].join("\n");
    const after = ["```ts", "const a = 1;", "const b = 3;", "```"].join("\n");
    const block = align(before, after)[0];
    if (block.kind !== "code") throw new Error("code のはず");
    expect(block.status).toBe("modified");
    expect(block.lines).toEqual([
      { status: "equal", text: "const a = 1;" },
      { status: "removed", text: "const b = 2;" },
      { status: "added", text: "const b = 3;" },
    ]);
  });

  test("引用は行単位で整列する(縦線を切らない)", () => {
    const block = align("> ひとつめ\n> ふたつめ", "> ひとつめ\n> ふたつめ\n> みっつめ")[0];
    if (block.kind !== "quote" || !block.lines) throw new Error("平坦なquote のはず");
    expect(block.lines.map((line) => line.status)).toEqual(["equal", "equal", "added"]);
  });

  test("箇条書きのレベルが全体でずれても modified に染まらない", () => {
    /* 深いインデントを1行足すと `depth` の順位が全行でずれる ── キーに入れていない根拠 */
    const before = ["- 親", "    - 子"].join("\n");
    const after = ["- 親", "  - 中", "    - 子"].join("\n");
    expect(summary(align(before, after))).toEqual([
      "equal:bullet:親",
      "added:bullet:中",
      "equal:bullet:子",
    ]);
  });

  test("チェックボックスの状態変化は modified(可視テキストは変わらない)", () => {
    const blocks = align("- [ ] 差分APIを書く", "- [x] 差分APIを書く");
    expect(blocks).toHaveLength(1);
    expect(blocks[0].status).toBe("modified");
    if (blocks[0].kind !== "bullet") throw new Error("bullet のはず");
    expect(blocks[0].checked).toBe(true);
  });

  test("空行と中身のある行は対にしない(片方が空なら類似度0)", () => {
    expect(summary(align("", "追加された行"))).toEqual([
      "removed:line:",
      "added:line:追加された行",
    ]);
    expect(summary(align("消える行", ""))).toEqual(["removed:line:消える行", "added:line:"]);
  });

  test("見出しのレベルだけ変わっても modified(新しい側のコンテナを採る)", () => {
    const block = align("## 内容", "### 内容")[0];
    expect(block.status).toBe("modified");
    if (block.kind !== "heading") throw new Error("heading のはず");
    expect(block.level).toBe(3);
  });
});

/**
 * 行番号(`spans`)。**旧側と新側は別々に数える**のがこの契約で、`equal` の行で
 * 新側の位置を旧側の番号として出すと**左のペインが右のペインと同じ数を名乗る**。
 */
describe("alignMarkdownBlocks(原文での位置)", () => {
  /** `旧行/新行` の1行へ均す(片側に無ければ `-`) */
  const shape = (oldText: string, newText: string): string[] =>
    spans(oldText, newText).map((span) => `${span.oldLine ?? "-"}/${span.newLine ?? "-"}`);

  test("行が増えれば、その先の旧側と新側は別の数になる", () => {
    /* 新側にだけ2行(足した段落 + 空行)が入るので、以降は旧が2つ少ない */
    expect(shape("A\n\nC", "A\n\nB\n\nC")).toEqual(["1/1", "2/2", "-/3", "-/4", "3/5"]);
  });

  test("行が消えれば、その先の新側が旧側より少ない", () => {
    expect(shape("A\n\nB\n\nC", "A\n\nC")).toEqual(["1/1", "2/2", "3/-", "4/-", "5/3"]);
  });

  test("その版に無い側は1行も持たない(空のファイルと区別する)", () => {
    /*
     * 追加されたファイルの旧側は**空配列**を渡す ── `messageBlockEntries("")` は
     * 空行1つを返すので、`null` を `""` へ潰して渡すと**存在しない旧1行目**が生えて
     * 番号まで名乗る。
     */
    expect(shape("", "A")).toEqual(["1/-", "-/1"]);
    expect(
      alignMarkdownBlocks([], messageBlockEntries("A")).spans.map(
        (span) => `${span.oldLine ?? "-"}/${span.newLine ?? "-"}`,
      ),
    ).toEqual(["-/1"]);
  });

  test("書き換えの行は両側の位置を持つ", () => {
    expect(shape("A\n\n古い行", "A\n\n新しい行")).toEqual(["1/1", "2/2", "3/3"]);
  });

  test("丈のあるブロックは、次の行の番号がその丈だけ進む", () => {
    /*
     * コードフェンスは記号込みで3行 ── 続く行は旧新とも4行目。
     * `A` と `B` は似ていないので対にならず、削除と追加の2行で出る(それぞれ片側の4行目)。
     */
    expect(shape("```\nx\n```\nA", "```\nx\n```\nB")).toEqual(["1/1", "4/-", "-/4"]);
  });
});

/**
 * インラインSVG。**変わったのは図で、XMLの行ではない**ので、
 * 中を行で割らず**ブロックまるごと**の変更として出す。
 */
describe("インラインSVG", () => {
  const svg = (fill: string): string => `<svg>\n  <circle fill="${fill}"/>\n</svg>`;

  test("同じ画像は equal", () => {
    expect(summary(align(svg("red"), svg("red")))).toEqual([`equal:svg:${svg("red")}`]);
  });

  test("中身が変われば modified(旧側の原文を添える)", () => {
    const [block] = align(svg("red"), svg("blue"));
    expect(block?.status).toBe("modified");
    if (block?.kind !== "svg") throw new Error("svg のはず");
    expect(block.text).toBe(svg("blue"));
    expect(block.before).toBe(svg("red"));
  });

  test("左のペインは旧側の画像、右のペインは新側の画像(存在しなかった版を出さない)", () => {
    const [block] = align(svg("red"), svg("blue"));
    if (!block) throw new Error("ブロックが要る");
    const left = projectBlock(block, "old");
    const right = projectBlock(block, "new");
    if (left?.kind !== "svg" || right?.kind !== "svg") throw new Error("svg のはず");
    expect(left.text).toBe(svg("red"));
    expect(right.text).toBe(svg("blue"));
  });

  test("画像の追加・削除は片側だけに立つ", () => {
    expect(summary(align("本文", `本文\n${svg("red")}`))).toEqual([
      "equal:line:本文",
      `added:svg:${svg("red")}`,
    ]);
  });
});

/** mermaidの図。インラインSVGと同じく、中を行で割らず**図まるごと**の変更として出す */
describe("mermaidの図", () => {
  const graph = (to: string): string => `flowchart TD\n  A --> ${to}`;
  const fence = (to: string): string => `\`\`\`mermaid\n${graph(to)}\n\`\`\``;

  test("同じ図は equal", () => {
    expect(summary(align(fence("B"), fence("B")))).toEqual([`equal:mermaid:${graph("B")}`]);
  });

  test("原文が変われば modified で、左のペインは旧側、右のペインは新側の図", () => {
    const [block] = align(fence("B"), fence("C"));
    expect(block?.status).toBe("modified");
    if (block?.kind !== "mermaid") throw new Error("mermaid のはず");
    expect(block.before).toBe(graph("B"));
    const left = projectBlock(block, "old");
    const right = projectBlock(block, "new");
    if (left?.kind !== "mermaid" || right?.kind !== "mermaid") throw new Error("mermaid のはず");
    expect(left.text).toBe(graph("B"));
    expect(right.text).toBe(graph("C"));
  });

  test("同じ原文でもコードブロックとは別のブロック(コードの削除と図の追加になる)", () => {
    const blocks = align(`\`\`\`\n${graph("B")}\n\`\`\``, fence("B"));
    expect(blocks.map((block) => `${block.status}:${block.kind}`)).toEqual([
      "removed:code",
      "added:mermaid",
    ]);
    const figure = blocks[1];
    if (figure?.kind !== "mermaid") throw new Error("mermaid のはず");
    /* 左のペインに図を出さない(旧側に図は無かった) */
    expect(projectBlock(figure, "old")).toBeNull();
  });
});

/**
 * callout。**中身をブロック単位で差分にする**唯一のコンテナなので、
 * 「コンテナの中でも外と同じ判断が下る」ことと「コンテナそのものの変化を見逃さない」ことの2つを固める。
 */
describe("callout", () => {
  test("同じコンテナは equal(中身まで含めて)", () => {
    const note = "> [!note] 題\n> 本文";
    expect(summary(align(note, note))).toEqual(["equal:callout:題[equal:line:本文]"]);
  });

  /* 種別をキーに入れていないと、中身も題も動かないこの差分が `equal` に落ちて色だけ黙って変わる */
  test("種別だけが変わっても modified として拾う", () => {
    const blocks = align("> [!note] 題\n> 本文", "> [!warning] 題\n> 本文");
    expect(blocks).toHaveLength(1);
    expect(blocks[0].status).toBe("modified");
    if (blocks[0].kind !== "callout") throw new Error("callout のはず");
    expect(blocks[0].type).toBe("warning");
    expect(blocks[0].before).toEqual({ kind: "callout", type: "note", titled: true });
  });

  test("題だけが変わったら題の行に ins / del が付く(中身は equal のまま)", () => {
    const blocks = align("> [!note] 旧い題\n> 本文", "> [!note] 新しい題\n> 本文");
    if (blocks[0].kind !== "callout") throw new Error("callout のはず");
    expect(blocks[0].status).toBe("modified");
    expect(marks(blocks[0].title).filter(([mark]) => mark !== "equal").length).toBeGreaterThan(0);
    expect(summary(blocks[0].blocks)).toEqual(["equal:line:本文"]);
  });

  test("中の1行だけ変われば、コンテナは modified・中はその行だけ modified", () => {
    expect(
      summary(align("> [!note] 題\n> 状態は doing です", "> [!note] 題\n> 状態は done です")),
    ).toEqual(["modified:callout:題[modified:line:状態は doingdone です]"]);
  });

  test("中の箇条書きの増減は、中でだけ added / removed になる", () => {
    expect(summary(align("> [!note] 題\n> - a", "> [!note] 題\n> - a\n> - b"))).toEqual([
      "modified:callout:題[equal:bullet:a/added:bullet:b]",
    ]);
  });

  test("題が消えたら `titled` が落ち、旧側のフェイスは題を持ったままになる", () => {
    const blocks = align("> [!note] 題\n> 本文", "> [!note]\n> 本文");
    if (blocks[0].kind !== "callout") throw new Error("callout のはず");
    expect(blocks[0].titled).toBe(false);
    expect(blocks[0].before).toEqual({ kind: "callout", type: "note", titled: true });
  });

  test("コンテナごとの追加・削除では中身も同じ印で塗る", () => {
    expect(summary(align("本文", "本文\n\n> [!tip] 近道\n> はやい"))).toEqual([
      "equal:line:本文",
      "added:line:",
      "added:callout:近道[added:line:はやい]",
    ]);
  });

  /* コンテナの種別が違えば対にしない、の帰結。行内の差にはならないが、コンテナが変わったこと自体が情報 */
  test("素の引用を callout に書き換えた差分は「削除 + 追加」で出る", () => {
    expect(summary(align("> 本文", "> [!note] 題\n> 本文"))).toEqual([
      "removed:quote:r本文",
      "added:callout:題[added:line:本文]",
    ]);
  });

  test("左のペインは旧側の種別へ戻す(存在しなかった版の色を出さない)", () => {
    const [block] = align("> [!note] 題\n> 本文", "> [!warning] 題\n> 本文");
    const left = projectBlock(block, "old");
    const right = projectBlock(block, "new");
    if (left?.kind !== "callout" || right?.kind !== "callout") throw new Error("callout のはず");
    expect(left.type).toBe("note");
    expect(right.type).toBe("warning");
  });

  test("中身もペインごとに投影される(反対側にしか無い行は落ちる)", () => {
    const [block] = align("> [!note] 題\n> - a", "> [!note] 題\n> - a\n> - b");
    expect(summary([projectBlock(block, "old")!])).toEqual(["modified:callout:題[equal:bullet:a]"]);
    expect(summary([projectBlock(block, "new")!])).toEqual([
      "modified:callout:題[equal:bullet:a/added:bullet:b]",
    ]);
  });

  test("MkDocs記法とObsidian記法の書き換えは差分にならない(同じコンテナに畳まれる)", () => {
    expect(summary(align('!!! note "題"\n    本文', "> [!note] 題\n> 本文"))).toEqual([
      "equal:callout:題[equal:line:本文]",
    ]);
  });
});

describe("projectBlock(左右に並べるときの投影)", () => {
  /** 整列してから片側へ投影した結果を、`summary` と同じ形へ均す(`null` は空のペイン) */
  const project = (oldText: string, newText: string, side: DiffSide): (string | null)[] =>
    align(oldText, newText).map((block) => {
      const face = projectBlock(block, side);
      return face === null ? null : summary([face])[0];
    });

  /* 対にできない(共通の字が無い)2行。似ていると `modified` の対になってしまう */
  const gone = "アルファ";
  const born = "ブラボー";

  test("added は右だけ・removed は左だけに立ち、反対側は空の領域", () => {
    expect(project(gone, born, "old")).toEqual([`removed:line:${gone}`, null]);
    expect(project(gone, born, "new")).toEqual([null, `added:line:${born}`]);
  });

  test("equal は両側に同じものが立つ(整列行の高さが揃う根拠)", () => {
    expect(project("同じ行", "同じ行", "old")).toEqual(["equal:line:同じ行"]);
    expect(project("同じ行", "同じ行", "new")).toEqual(["equal:line:同じ行"]);
  });

  test("modified は両側に立ち、自分の側の印だけを残す", () => {
    const block = align("状態は doing です", "状態は done です")[0];
    expect(block.status).toBe("modified");
    const left = projectBlock(block, "old");
    const right = projectBlock(block, "new");
    if (left?.kind !== "line" || right?.kind !== "line") throw new Error("line のはず");
    expect(marks(left.runs).map(([mark]) => mark)).not.toContain("ins");
    expect(marks(right.runs).map(([mark]) => mark)).not.toContain("del");
    expect(left.runs.map((run) => run.tokens.map((t) => t.text).join("")).join("")).toBe(
      "状態は doing です",
    );
    expect(right.runs.map((run) => run.tokens.map((t) => t.text).join("")).join("")).toBe(
      "状態は done です",
    );
  });

  test("**投影しても `status` は動かない**(背景を敷く規則が左右で変わらない)", () => {
    const block = align("状態は doing です", "状態は done です")[0];
    expect(projectBlock(block, "old")?.status).toBe("modified");
    expect(projectBlock(block, "new")?.status).toBe("modified");
  });

  test("コードフェンスは側ごとにその行を落とす", () => {
    const before = ["```ts", "const a = 1;", "const b = 2;", "```"].join("\n");
    const after = ["```ts", "const a = 1;", "const c = 3;", "```"].join("\n");
    expect(project(before, after, "old")).toEqual(["modified:code:econst a = 1;/rconst b = 2;"]);
    expect(project(before, after, "new")).toEqual(["modified:code:econst a = 1;/aconst c = 3;"]);
  });

  test("テーブルは行を側ごとに落とし、セルの印も側ごとに残す", () => {
    const before = ["| 名前 | 状態 |", "| --- | --- |", "| A | doing |", "| B | todo |"].join("\n");
    const after = ["| 名前 | 状態 |", "| --- | --- |", "| A | done |"].join("\n");
    expect(project(before, after, "old")).toEqual(["modified:table:e名前|状態/mA|doing/rB|todo"]);
    expect(project(before, after, "new")).toEqual(["modified:table:e名前|状態/mA|done"]);
  });

  test("見出しのレベルが変わったら、左は旧のレベルで立つ(存在しなかった版を見せない)", () => {
    const block = align("## 内容", "### 内容")[0];
    const left = projectBlock(block, "old");
    const right = projectBlock(block, "new");
    if (left?.kind !== "heading" || right?.kind !== "heading") throw new Error("heading のはず");
    expect(left.level).toBe(2);
    expect(right.level).toBe(3);
  });

  test("チェックの状態が変わったら、左は旧の状態で立つ", () => {
    const block = align("- [ ] 差分APIを書く", "- [x] 差分APIを書く")[0];
    const left = projectBlock(block, "old");
    const right = projectBlock(block, "new");
    if (left?.kind !== "bullet" || right?.kind !== "bullet") throw new Error("bullet のはず");
    expect(left.checked).toBe(false);
    expect(right.checked).toBe(true);
  });

  test("コンテナが新旧で同じなら `before` を持たない(左右で同じコンテナが立つ)", () => {
    const block = align("## 内容", "## 別の内容")[0];
    if (block.kind !== "heading") throw new Error("heading のはず");
    expect(block.before).toBeUndefined();
    expect(projectBlock(block, "old")).toMatchObject({ kind: "heading", level: 2 });
  });

  test("引用は側ごとにその行を落とす(縦線は切らない)", () => {
    const before = ["> 残る行", `> ${gone}`].join("\n");
    const after = ["> 残る行", `> ${born}`].join("\n");
    expect(project(before, after, "old")).toEqual([`modified:quote:e残る行/r${gone}`]);
    expect(project(before, after, "new")).toEqual([`modified:quote:e残る行/a${born}`]);
  });
});

describe("pairTableRows(テーブルの行を左右で揃える)", () => {
  /** 整列した先頭のブロックをテーブルとして取り出す */
  const table = (oldText: string, newText: string): DiffTableBlock => {
    const block = align(oldText, newText)[0];
    if (block.kind !== "table") throw new Error("table のはず");
    return block;
  };

  /** 対を `印:左 ↔ 右` の1行へ均す(`-` = その側にこの行が無い) */
  const pairs = (oldText: string, newText: string): string[] =>
    pairTableRows(table(oldText, newText)).map((pair) => {
      const side = (cells: MarkedRun[][] | null): string =>
        cells === null
          ? "-"
          : cells
              .map((cell) => cell.map((run) => run.tokens.map((t) => t.text).join("")).join(""))
              .join("|");
      return `${pair.status[0]}${pair.head ? "H" : ""}:${side(pair.cells.old)} ↔ ${side(pair.cells.new)}`;
    });

  const head = ["| 名前 | 状態 |", "| --- | --- |"];

  test("1列への投影も見出し・削除・追加を落とさず、左右と同じ整列位置を持つ", () => {
    const block = table(
      [...head, "| A | todo |", "| B | doing |", "| C | todo |"].join("\n"),
      [...head, "| A | done |", "| C | todo |", "| D | done |"].join("\n"),
    );
    const split = pairTableRows(block);
    const unified = pairTableRows(block, true);
    expect(unified.map(({ status, head }) => ({ status, head }))).toEqual(
      split.map(({ status, head }) => ({ status, head })),
    );
    expect(unified.every((row) => row.cells.new !== null)).toBe(true);
    expect(unified.flatMap((row) => row.cells.new?.flat().map((run) => run.mark) ?? [])).toContain(
      "del",
    );
    expect(unified.flatMap((row) => row.cells.new?.flat().map((run) => run.mark) ?? [])).toContain(
      "ins",
    );
  });

  test("**増えた行の反対側は `null`**(行を落とさない ── 落とすと下の行が上へ詰まる)", () => {
    expect(
      pairs(
        [...head, "| A | doing |", "| C | todo |"].join("\n"),
        [...head, "| A | doing |", "| B | done |", "| C | todo |"].join("\n"),
      ),
    ).toEqual([
      "eH:名前|状態 ↔ 名前|状態",
      "e:A|doing ↔ A|doing",
      "a:- ↔ B|done",
      "e:C|todo ↔ C|todo",
    ]);
  });

  test("削除された行は右側が `null`", () => {
    expect(
      pairs(
        [...head, "| A | doing |", "| B | done |"].join("\n"),
        [...head, "| A | doing |"].join("\n"),
      ),
    ).toEqual(["eH:名前|状態 ↔ 名前|状態", "e:A|doing ↔ A|doing", "r:B|done ↔ -"]);
  });

  test("**どの行も必ずどちらかの側に立つ**(空の行だけの行を作らない)", () => {
    const rows = pairTableRows(
      table(
        [...head, "| A | doing |", "| C | todo |"].join("\n"),
        [...head, "| B | done |", "| C | done |", "| D | todo |"].join("\n"),
      ),
    );
    expect(rows.length).toBeGreaterThan(0);
    expect(rows.map((pair) => pair.cells.old !== null || pair.cells.new !== null)).not.toContain(
      false,
    );
  });

  test("書き換えの行は両側に立ち、自分の側の印だけを残す", () => {
    const [, changed] = pairTableRows(
      table([...head, "| A | doing |"].join("\n"), [...head, "| A | done |"].join("\n")),
    );
    expect(changed.status).toBe("modified");
    expect(changed.cells.old?.[1]?.map((run) => run.mark)).not.toContain("ins");
    expect(changed.cells.new?.[1]?.map((run) => run.mark)).not.toContain("del");
  });

  test("**列が増えても左右の列数は揃う**(境の位置が行ごとにずれない)", () => {
    const block = table(
      ["| 名前 |", "| --- |", "| A |"].join("\n"),
      ["| 名前 | 状態 |", "| --- | --- |", "| A | done |"].join("\n"),
    );
    expect(tableColumns(block)).toBe(2);
    for (const pair of pairTableRows(block)) {
      expect(pair.cells.old?.length ?? 2).toBe(2);
      expect(pair.cells.new?.length ?? 2).toBe(2);
    }
  });
});

/* TSUZURA: 2段目のレビュー(1周目)の13・2周目の10。計算量の上限で整列の途中から抜けても、キーの番号の表を残さない */
test("整列が計算量の上限で止まっても、キーの番号の表を残さない", () => {
  const text = (changed: number) =>
    /* キーの番号は入れ子のブロック(calloutと引用の子)のキーに振る */
    Array.from({ length: 200 }, (_, i) => `> [!note] 題 ${i}\n> - ${i === changed ? "変更" : "項目"} ${i}\n> - 子 ${i}`).join("\n\n");
  const full = alignMarkdownDiff(text(-1), text(100));
  if (full.limit !== undefined) throw new Error("上限に当たった");
  expect(keyIdCount()).toBe(0);
  let limited = 0;
  // 解析を終えて整列を始めたあとで止まるよう、使い切る量の手前を何段か試す
  for (const ratio of [0.5, 0.7, 0.9, 0.99]) {
    const result = alignMarkdownDiff(text(-1), text(100), {
      work: Math.floor(full.spent * ratio),
      cells: Infinity,
      elements: Infinity,
    });
    if (result.limit !== undefined) limited += 1;
    expect(keyIdCount()).toBe(0);
  }
  expect(limited).toBeGreaterThan(0);
});
