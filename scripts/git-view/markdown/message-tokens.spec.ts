import { createHash } from "node:crypto";
import { describe, expect, test } from "vitest";
import {
  type InlineToken,
  inlineTokenSpans,
  inlineTokens,
  MAX_CONTAINER_DEPTH,
  type MessageBlock,
  messageBlockEntries,
  messageBlocks,
  type TableRow,
} from "./message-tokens";

/** 期待の読みやすさのため、トークンを `kind:text` の列へ畳む */
const shape = (tokens: InlineToken[]): string[] => tokens.map((t) => `${t.kind}:${t.text}`);

describe("引用とcalloutの入れ子", () => {
  const line = (text: string): Extract<MessageBlock, { kind: "line" }> => ({
    kind: "line",
    tokens: text ? [{ kind: "text", text }] : [],
  });
  const quote = (text: string): Extract<MessageBlock, { kind: "quote" }> => ({
    kind: "quote",
    lines: [text ? [{ kind: "text", text }] : []],
  });
  const containers = (block: MessageBlock): number => {
    if (block.kind !== "quote" && block.kind !== "callout") return 0;
    return 1 + Math.max(0, ...(block.blocks ?? []).map(containers));
  };

  test("親の前後・子から孫・空行・浅い兄弟への復帰を残す", () => {
    expect(messageBlocks("> 前\n>> 子\n>>> 孫\n>> 戻る\n>\n>> 兄弟\n> 後")).toEqual([
      {
        kind: "quote",
        blocks: [
          line("前"),
          { kind: "quote", blocks: [line("子"), quote("孫"), line("戻る")] },
          line(""),
          quote("兄弟"),
          line("後"),
        ],
      },
    ]);
  });

  test("顔の題と子callout・外側の空行と本文を分ける", () => {
    const block = messageBlocks(
      "> [!right-bubble] ![[face-right.webp]]\n> > [!caution] 注意\n>\n> 本文",
    )[0];
    expect(block).toMatchObject({
      kind: "callout",
      type: "right-bubble",
      title: [{ kind: "imageEmbed" }],
      blocks: [{ kind: "callout", type: "caution", blocks: [] }, line(""), line("本文")],
    });
  });

  test("引用とcalloutの混在でもcallout内だけ一般ブロックを読む", () => {
    const blocks = messageBlocks(
      "> [!note] 外\n>> 引用\n>>> [!warning] 内\n>>> - 項目\n>> 引用へ戻る\n> 外へ戻る",
    );
    expect(blocks).toMatchObject([
      {
        kind: "callout",
        blocks: [
          {
            kind: "quote",
            blocks: [
              line("引用"),
              { kind: "callout", blocks: [{ kind: "bullet" }] },
              line("引用へ戻る"),
            ],
          },
          line("外へ戻る"),
        ],
      },
    ]);
  });

  test.each(["    ", "\t"])("MkDocsとObsidianの親子構造は同じ: %j", (indent) => {
    const mk = `!!! note "外"\n${indent}!!! caution "内"\n${indent}${indent}本文\n${indent}外へ戻る`;
    const obs = "> [!note] 外\n>> [!caution] 内\n>> 本文\n> 外へ戻る";
    expect(messageBlocks(mk)).toEqual(messageBlocks(obs));
    expect(messageBlocks(`> [!note] 外\n> !!! caution "内"\n>     本文\n> 外へ戻る`)).toEqual(
      messageBlocks(obs),
    );
    expect(
      messageBlocks(`!!! note "外"\n${indent}> [!caution] 内\n${indent}> 本文\n${indent}外へ戻る`),
    ).toEqual(messageBlocks(obs));
  });

  test("引用の裸の!!!と一般構文は末端でも字のまま", () => {
    const body = "# 見出し\n- 項目\n```\ncode\n```\n| a |\n|---|\n!!! note";
    const expected: Extract<MessageBlock, { kind: "quote" }> = {
      kind: "quote",
      lines: body
        .split("\n")
        .map((text) => [text === "```" ? { kind: "code", text: "`" } : { kind: "text", text }]),
    };
    expect(
      messageBlocks(
        body
          .split("\n")
          .map((text) => `>> ${text}`)
          .join("\n"),
      ),
    ).toEqual([{ kind: "quote", blocks: [expected] }]);
  });

  test.each([32, 33, 40, 1000])("深さ%dは32段まで構造化し超過記号を字で残す", (depth) => {
    const blocks = messageBlocks(`${">".repeat(depth)} **本文**`);
    expect(containers(blocks[0])).toBe(Math.min(depth, MAX_CONTAINER_DEPTH));
    let leaf = blocks[0];
    while (leaf.kind === "quote" && leaf.blocks) leaf = leaf.blocks[0];
    expect(leaf).toEqual({
      kind: "quote",
      lines: [
        [
          depth > 32
            ? { kind: "text", text: `${">".repeat(depth - 32)} **本文**` }
            : { kind: "strong", text: "本文" },
        ],
      ],
    });
  });

  test("超過引用の空行を落とさず、範囲外の浅い兄弟を解析する", () => {
    const prefix = ">".repeat(32);
    const entries = messageBlockEntries(
      `${prefix}> **原文**\n${prefix}>\n${prefix}\n> 親\n>> [!note] 兄弟\n後`,
      7,
    );
    expect(entries.map(({ line, lines }) => [line, lines])).toEqual([
      [7, 5],
      [12, 1],
    ]);
    let leaf = entries[0].block;
    if (leaf.kind !== "quote" || !leaf.blocks) throw new Error("複合quote");
    expect(leaf.blocks.at(-1)).toMatchObject({ kind: "callout", type: "note" });
    leaf = leaf.blocks[0];
    while (leaf.kind === "quote" && leaf.blocks) leaf = leaf.blocks[0];
    expect(leaf).toEqual({
      kind: "quote",
      lines: [[{ kind: "text", text: "> **原文**" }], [{ kind: "text", text: ">" }], []],
    });
  });

  test("引用とcalloutの深さを合算し、超過MkDocsの字下げと空行を保つ", () => {
    const prefix = ">".repeat(31);
    const raw = `${prefix} [!note] 外\n${prefix} !!! warning "内"\n${prefix}     !!! caution "超過"\n${prefix}         **本文**\n${prefix}     \n${prefix}         続き\n${prefix} > 浅い引用`;
    const block = messageBlocks(raw)[0];
    expect(containers(block)).toBe(32);
    let leaf = block;
    while (leaf.kind === "quote" && leaf.blocks) leaf = leaf.blocks[0];
    expect(leaf).toMatchObject({
      kind: "callout",
      blocks: [
        {
          kind: "callout",
          type: "warning",
          blocks: [line('!!! caution "超過"'), line("    **本文**"), line(""), line("    続き")],
        },
        quote("浅い引用"),
      ],
    });
  });

  test("非入れ子の固定入力は実装前のJSON出力を保つ", () => {
    const fixed =
      '>  空白 **太字**\n>\n> # 見出し\n> - 項目\n> ```\n> code\n> ```\n> | a |\n> |---|\n> !!! note\n\n> [!unknown]\n> ![[face.webp|24x24]] [表示](https://example.com/a#b)\n> 末尾  \n\n!!! note "題"\n    - 項目\n    ```\n    > [!caution] コード\n    ```\n    | a |\n    |---|\n\n参照[^a]\n\n[^a]: 定義\n';
    const json = JSON.stringify([messageBlocks(fixed), messageBlockEntries(fixed, 7)]);
    expect(createHash("sha256").update(json).digest("hex")).toBe(
      "0b3b2a192619692c9f1ad19941aa5a2760f46d1d9da1d51eafa937a06faa80f1",
    );
  });

  test("入れ子記法の検索スニペットも原文の座標を保つ", () => {
    const source = ">> **検索語** [[ノート|別名]]";
    const spans = inlineTokenSpans(source);
    const found = spans.find((span) => span.token.text === "検索語");
    expect(found).toBeDefined();
    expect(found!.from).toEqual([5, 8]);
    expect(spans.find((span) => span.token.text === "別名")?.from).toEqual([17, 19]);
  });

  test("入れ子calloutのコードとSVGの中ではコンテナを拾わない", () => {
    const block = messageBlocks(
      "> [!note]\n>> [!warning]\n>> ```\n>> > [!caution]\n>> !!! note\n>> ```\n>> <svg>\n>> > [!note]\n>> </svg>",
    )[0];
    expect(block).toMatchObject({
      kind: "callout",
      blocks: [
        {
          kind: "callout",
          blocks: [
            { kind: "code", text: "> [!caution]\n!!! note" },
            { kind: "svg", text: "<svg>\n> [!note]\n</svg>" },
          ],
        },
      ],
    });
  });

  test("エスケープした追加の引用記号と同じ深さの途中のcallout頭は字で残る", () => {
    expect(messageBlocks("> 前\n> \\> 子\n> [!note] 字\n>> 子\n>> [!warning] 字")).toMatchObject([
      {
        kind: "quote",
        blocks: [
          line("前"),
          line("\\> 子"),
          line("[!note] 字"),
          {
            kind: "quote",
            lines: [[{ kind: "text", text: "子" }], [{ kind: "text", text: "[!warning] 字" }]],
          },
        ],
      },
    ]);
  });
});

describe("描画差分用のアンカーと寸法", () => {
  test.each([
    ["imageLink", "./x.png", (fragment: string) => `[表示](./x.png${fragment})`],
    ["wikilink", "note", (fragment: string) => `[[note${fragment}|表示]]`],
  ] as const)("%s: fragmentをキー専用に保持し、開くパスには混ぜない", (kind, path, source) => {
    for (const fragment of ["#見出し", "#^block", "#a#b", "#", ""]) {
      const block = messageBlockEntries(source(fragment))[0].block;
      if (block.kind !== "line") throw new Error("line のはず");
      expect(block.tokens).toHaveLength(1);
      const token = block.tokens[0];
      expect(token).toMatchObject({ kind, text: "表示" });
      expect("file" in token ? token.file : "path" in token ? token.path : null).toBe(path);
      expect("anchor" in token).toBe(false);
      if (fragment === "") expect(token).not.toHaveProperty("fragment");
      else expect(token).toHaveProperty("fragment", fragment.slice(1));
    }
  });

  test.each([
    ["指定なし", "", {}],
    ["幅のみ", "|100", { width: 100 }],
    ["幅と高さ", "|100x50", { width: 100, height: 50 }],
  ] as const)("imageEmbed: %sの寸法を原文から保持する", (_name, size, dimensions) => {
    const block = messageBlockEntries(`![[x.png${size}]]`)[0].block;
    if (block.kind !== "line") throw new Error("line のはず");
    expect(block.tokens).toEqual([
      {
        kind: "imageEmbed",
        text: "x.png",
        source: "path",
        scope: "vault",
        path: "x.png",
        ...dimensions,
      },
    ]);
  });
});

describe("inlineTokens", () => {
  test("装飾の無い行は地の文1つ", () => {
    expect(shape(inlineTokens("ふつうの文章"))).toEqual(["text:ふつうの文章"]);
  });

  test("空行はトークンを作らない", () => {
    expect(inlineTokens("")).toEqual([]);
  });

  test("行頭のインデントと箇条書き記号は地の文として残る", () => {
    expect(shape(inlineTokens("    - **項目**"))).toEqual(["text:    - ", "strong:項目"]);
  });

  test("コードスパン・太字・斜体を種別ごとに割る", () => {
    expect(shape(inlineTokens("`code` と **太字** と *斜体*"))).toEqual([
      "code:code",
      "text: と ",
      "strong:太字",
      "text: と ",
      "em:斜体",
    ]);
  });

  test("装飾の入れ子は外側だけ効かせ、内側の記号は剥がす", () => {
    expect(shape(inlineTokens("**`code`を見て**"))).toEqual(["strong:codeを見て"]);
  });

  test("`~~text~~` は取り消し線トークンになる", () => {
    expect(shape(inlineTokens("~~やめた~~ 話"))).toEqual(["del:やめた", "text: 話"]);
  });

  test("取り消し線の入れ子も外側だけ効かせる", () => {
    expect(shape(inlineTokens("**~~両方~~**"))).toEqual(["strong:両方"]);
    expect(shape(inlineTokens("~~**両方**~~"))).toEqual(["del:両方"]);
  });

  test("コードスパンの中の `~~` は取り消し線にしない", () => {
    expect(shape(inlineTokens("`~~raw~~`"))).toEqual(["code:~~raw~~"]);
  });

  test("対になっていない `~` は地の文のまま", () => {
    expect(shape(inlineTokens("~1つだけ~"))).toEqual(["text:~1つだけ~"]);
  });

  test("コードスパンの中身は加工しない(記号を装飾として解釈しない)", () => {
    expect(shape(inlineTokens("`[a](b) **x**`"))).toEqual(["code:[a](b) **x**"]);
  });
});

/*
 * 写した元はコミットhashを押せるトークンにしていた。TSUZURAでは外したので、
 * コードスパンも地の文も装飾の中も、hashの形をした字は書かれたままの種別で出る。
 */
describe("コミットhashは拾わない", () => {
  test("コードスパン・地の文・装飾の中のhashは、それぞれ `code`・地の文・装飾のまま", () => {
    expect(inlineTokens("`46ca1a2` を見て")[0]).toEqual({ kind: "code", text: "46ca1a2" });
    expect(shape(inlineTokens("コミット46ca1a2で反映済み"))).toEqual([
      "text:コミット46ca1a2で反映済み",
    ]);
    expect(inlineTokens("**400c116**")).toEqual([{ kind: "strong", text: "400c116" }]);
    expect(
      inlineTokenSpans("a **400c116** b").map(({ token, from }) => [token.kind, from]),
    ).toEqual([
      ["text", [0, 2]],
      ["strong", [4, 11]],
      ["text", [13, 15]],
    ]);
  });
});

describe("リンク", () => {
  test("太字のMarkdownリンクは表示文字と行き先と装飾を保つ", () => {
    expect(inlineTokenSpans("**[更新版をプレイする](http://127.0.0.1:4197/)**")).toEqual([
      {
        token: {
          kind: "link",
          text: "更新版をプレイする",
          href: "http://127.0.0.1:4197/",
          decor: "strong",
        },
        from: [3, 12],
      },
    ]);
  });

  test("装飾の中でリンクを分け、リンクの後ろも原文の位置に合わせる", () => {
    const line = "*まず [400c116](https://a.test/#x) と [](<https://b.test/>) を 46ca1a2 で確認*";
    const spans = inlineTokenSpans(line);
    expect(spans.map(({ token }) => token)).toEqual([
      { kind: "em", text: "まず " },
      { kind: "link", text: "400c116", href: "https://a.test/#x", decor: "em" },
      { kind: "em", text: " と " },
      { kind: "link", text: "https://b.test/", href: "https://b.test/", decor: "em" },
      { kind: "em", text: " を 46ca1a2 で確認" },
    ]);
    for (const { token, from } of spans) expect(from && line.slice(...from)).toBe(token.text);
  });

  test("取り消し線の中でもコード例、画像埋め込み、HTTP(S)以外を外部リンクにしない", () => {
    const line =
      "~~`[例](https://a.test)` ![画像](https://a.test/a.png) [危険](javascript:x) [開く](https://b.test)~~";
    expect(inlineTokens(line).filter((token) => token.kind === "link")).toEqual([
      { kind: "link", text: "開く", href: "https://b.test", decor: "del" },
    ]);
  });

  test("太字の中で画像をリンクにしたとき、画像URLをリンク先にしない", () => {
    const line = "**[![画像](https://a.test/a.png)](https://b.test) [次](https://c.test)**";
    expect(inlineTokens(line).filter((token) => token.kind === "link")).toEqual([
      { kind: "link", text: "次", href: "https://c.test", decor: "strong" },
    ]);
  });

  test("裸URLはリンクになる", () => {
    expect(inlineTokens("http://localhost:4747/ を開く")[0]).toEqual({
      kind: "link",
      text: "http://localhost:4747/",
      href: "http://localhost:4747/",
    });
  });

  test("コードスパンの中身がまるごとURLなら、等幅のまま押せるurlになる", () => {
    expect(inlineTokenSpans("PRは `https://github.com/a/b/pull/42` だよ")).toEqual([
      { token: { kind: "text", text: "PRは " }, from: [0, 4] },
      {
        token: {
          kind: "url",
          text: "https://github.com/a/b/pull/42",
          href: "https://github.com/a/b/pull/42",
        },
        from: [5, 35],
      },
      { token: { kind: "text", text: " だよ" }, from: [36, 39] },
    ]);
  });

  /* 囲みが境界を決めているので、地の文と違って末尾の `)` や `.` を切らない */
  test("コードスパンのURLは末尾の記号まで行き先に含める", () => {
    expect(shape(inlineTokens("`https://ja.wikipedia.org/wiki/Vim_(エディタ)`"))).toEqual([
      "url:https://ja.wikipedia.org/wiki/Vim_(エディタ)",
    ]);
  });

  test("アポストロフィ入りのURLもurlになる", () => {
    expect(shape(inlineTokens("`https://en.wikipedia.org/wiki/Schrödinger's_cat?q='a'`"))).toEqual([
      "url:https://en.wikipedia.org/wiki/Schrödinger's_cat?q='a'",
    ]);
  });

  test("行番号の付いたURLもソース参照ではなくurlになる", () => {
    expect(shape(inlineTokens("`https://example.com/a.ts:12`"))).toEqual([
      "url:https://example.com/a.ts:12",
    ]);
  });

  test.each([
    ["コマンドの一部", "`curl https://example.com/api`"],
    ["雛形の山括弧", "`https://example.com/tags/<version>`"],
    ["雛形の波括弧", "`https://example.com/{id}`"],
    ["途中を省いたURL", "`https://…/detail/7076055`"],
    ["http/https以外", "`ftp://example.com/a`"],
    ["スキームだけ", "`https://`"],
    ["ホストが無いURL", "`https://?q=abc`"],
    ["範囲外のポート", "`https://example.com:99999/a`"],
  ])("%sはコードのまま", (_, line) => {
    expect(inlineTokens(line).map((token) => token.kind)).not.toContain("url");
  });

  test("URLの末尾に食い込んだ句読点は地の文へ戻す", () => {
    expect(shape(inlineTokens("https://example.com/a。"))).toEqual([
      "link:https://example.com/a",
      "text:。",
    ]);
  });

  test("`[text](url)` はテキストをリンクにする", () => {
    expect(inlineTokens("[サンプル](https://example.com)")[0]).toEqual({
      kind: "link",
      text: "サンプル",
      href: "https://example.com",
    });
  });

  test("ローカルパスを行き先にしたMarkdownリンクは、行き先を書かれたまま持つplainLinkになる", () => {
    expect(inlineTokens("[editor.ts](/Users/a/repo/src/editor.ts:46)")).toEqual([
      { kind: "plainLink", text: "editor.ts", path: "/Users/a/repo/src/editor.ts:46" },
    ]);
    expect(inlineTokens("[guide](docs/guide.md:383)")[0]).toEqual({
      kind: "plainLink",
      text: "guide",
      path: "docs/guide.md:383",
    });
  });

  /*
   * 行き先を解決しないMarkdownリンク(`plainLink`)。
   * **原文の記法を本文に出さない**のが要点で、行き先は `tokenKey` のためだけに持つ。
   */
  test("ディレクトリを伴わない相対リンクは、押せないリンクとして描く", () => {
    expect(inlineTokens("[表示](file.md)")).toEqual([
      { kind: "plainLink", text: "表示", path: "file.md" },
    ]);
    /* Obsidianが書き出すURLエンコード済みのノート名も同じ扱い */
    expect(inlineTokens("[重複](duplicated%20note%20title.md)")[0]).toEqual({
      kind: "plainLink",
      text: "重複",
      path: "duplicated%20note%20title.md",
    });
  });

  test("TSUZURA: リンク先の丸括弧を対応する閉じ括弧まで読み、後続の字を残す", () => {
    expect(inlineTokens("[hoge](huga(ふが))[次](a(b(c))d(e).md#節)末尾")).toEqual([
      { kind: "plainLink", text: "hoge", path: "huga(ふが)" },
      { kind: "plainLink", text: "次", path: "a(b(c))d(e).md#節" },
      { kind: "text", text: "末尾" },
    ]);
    expect(inlineTokens("[外](https://example.org/a(b)/c))")).toEqual([
      { kind: "link", text: "外", href: "https://example.org/a(b)/c" },
      { kind: "text", text: ")" },
    ]);
    expect(inlineTokens("![図](a(b).png)")).toMatchObject([
      { kind: "imageEmbed", path: "a(b).png" },
    ]);
    for (const line of ["[未完](a(b).md", "[未完](a(b.md)", "[空白](a(b c).md)"]) {
      expect(inlineTokens(line)).toEqual([{ kind: "text", text: line }]);
    }
  });

  test("TSUZURA: 装飾の中でもリンク先の丸括弧を表示に残さない", () => {
    expect(shape(inlineTokens("**[hoge](huga(ふが))**"))).toEqual(["strong:hoge"]);
    expect(shape(inlineTokens("*[hoge](huga(ふが))*"))).toEqual(["em:hoge"]);
    expect(shape(inlineTokens("~~[a](b(c).md)~~"))).toEqual(["del:a"]);
    expect(shape(inlineTokens("**[a](<b) c.md>)**"))).toEqual(["strong:a"]);
    expect(shape(inlineTokens("**[a](b\\(c.md)**"))).toEqual(["strong:a"]);
    expect(shape(inlineTokens("**[a](b\\)c.md)**"))).toEqual(["strong:a"]);
  });

  test("ファイルを指すつもりが無い行き先は原文のまま残す(偽リンクを作らない)", () => {
    /* 地の文にたまたま現れる記法(Goのジェネリクス)。空白を含むものは拾わない */
    expect(inlineTokens("[T any](path string, records []T)")[0]).toMatchObject({ kind: "text" });
    /* 拡張子を持たない・数字で終わるものはファイル名ではない */
    for (const line of ["[エージェント](agent)", "[版](v0.1.0)", "[年](2023.1)"]) {
      expect(inlineTokens(line)[0]).toMatchObject({ kind: "text" });
    }
    /* スキーム付きは「解決しない」とは別の話なので、こちらでは拾わない */
    expect(inlineTokens("[連絡](mailto:toa@example.com)")[0]).toMatchObject({ kind: "text" });
  });

  test("ディレクトリを伴う相対リンクもplainLinkになる", () => {
    expect(inlineTokens("[表示](./file.md)")[0]).toEqual({
      kind: "plainLink",
      text: "表示",
      path: "./file.md",
    });
  });

  /*
   * 見出しアンカー付きのリンク。行き先から `#…` を落として拡張子の門を通すのが要点で、
   * 落とさなかった頃は記法が原文のまま本文に出ていた。
   */
  test("行き先の #見出し は落としてから判定し、行き先は書かれたまま持つ", () => {
    expect(inlineTokens("[チャネル種別](連絡先.md#contact-type)")).toEqual([
      { kind: "plainLink", text: "チャネル種別", path: "連絡先.md#contact-type" },
    ]);
    expect(inlineTokens("[表示](docs/a.md#x)")[0]).toEqual({
      kind: "plainLink",
      text: "表示",
      path: "docs/a.md#x",
    });
  });

  test("HTTP(S)のfragmentはURLの一部なので落とさない", () => {
    expect(inlineTokens("[節](https://example.com/a#b)")).toEqual([
      { kind: "link", text: "節", href: "https://example.com/a#b" },
    ]);
  });

  test("#見出し 単体は同じ本文の見出しを指すリンクになる", () => {
    expect(inlineTokens("[送信状態](#send-status)")).toEqual([
      { kind: "anchorLink", text: "送信状態", anchor: "send-status" },
    ]);
  });

  test("山括弧で囲った空白入りの絶対パスもMarkdownリンクになる", () => {
    expect(
      inlineTokens(
        "[見本の画像](</Users/a/notes/📰 Sample Notes/attachments/sample image.webp>)（1200×632）",
      ),
    ).toEqual([
      {
        kind: "imageLink",
        text: "見本の画像",
        source: "path",
        path: "/Users/a/notes/📰 Sample Notes/attachments/sample image.webp",
        scope: "absolute",
      },
      { kind: "text", text: "（1200×632）" },
    ]);
  });

  test("山括弧で囲ったHTTPリンクは囲みをhrefへ含めない", () => {
    expect(inlineTokens("[資料](<https://example.com/Weekly Report>)")[0]).toEqual({
      kind: "link",
      text: "資料",
      href: "https://example.com/Weekly Report",
    });
  });

  test("閉じていない山括弧と内側に山括弧がある形はMarkdownリンクにしない", () => {
    for (const line of ["[資料](<docs/a b.md)", "[資料](<docs/a<b>.md>)"]) {
      expect(shape(inlineTokens(line))).toEqual([`text:${line}`]);
    }
  });

  test("http/https 以外のスキームはリンクにせず原文のまま出す", () => {
    /* `obsidian://` は本文の字としては拾わない(ノート参照のトークンが別に組む行き先) */
    for (const line of [
      "[押して](javascript:alert(1))",
      "[ノート](obsidian://open?vault=notes)",
    ]) {
      expect(shape(inlineTokens(line))).toEqual([`text:${line}`]);
    }
  });

  test("カスタムスキームはMarkdownリンクでも裸でも原文のまま出す", () => {
    for (const scheme of ["example-app", "EXAMPLE-APP"]) {
      const url = `${scheme}://start?file=%2FUsers%2Fa%2F%E8%AD%B0%E4%BA%8B%E9%8C%B2.md`;
      for (const line of [`[開始](${url})`, `[開始](<${url}>)`, `${url} を押す`]) {
        expect(inlineTokens(line)).toEqual([{ kind: "text", text: line }]);
      }
    }
  });

  /* 渡すだけで済むスキームを画像の取得先にしない */
  test("カスタムスキームは画像拡張子で終わっても原文のまま出す", () => {
    for (const scheme of ["example-app", "obsidian", "unknown"]) {
      const url = `${scheme}://start/a.png`;
      for (const line of [`[絵](${url})`, `![絵](${url})`, url]) {
        expect(inlineTokens(line)).toEqual([{ kind: "text", text: line }]);
      }
    }
  });

  test("wikilinkはノート名を行き先に持ち、aliasがあれば表示はaliasになる", () => {
    expect(inlineTokens("[[ノート|別名]]と[[素のノート]]")).toEqual([
      { kind: "wikilink", text: "別名", file: "ノート" },
      { kind: "text", text: "と" },
      { kind: "wikilink", text: "素のノート", file: "素のノート" },
    ]);
  });

  test("wikilinkの `#見出し` / `#^ブロック` は行き先から落とす(表示は原文のまま)", () => {
    expect(inlineTokens("[[ノート#見出し]]")[0]).toEqual({
      kind: "wikilink",
      text: "ノート#見出し",
      file: "ノート",
      fragment: "見出し",
    });
    expect(inlineTokens("[[ノート#^abc123]]")[0]).toMatchObject({ file: "ノート" });
  });

  test("同じファイル内を指すwikilink(`[[#見出し]]`)はリンクにしない", () => {
    expect(shape(inlineTokens("[[#見出し]]"))).toEqual(["text:#見出し"]);
  });

  test("`[text](url)` のURLを裸URLとして二重に拾わない", () => {
    expect(inlineTokens("[a](https://example.com)").length).toBe(1);
  });
});

describe("パスのコードスパンとローカルのリンク", () => {
  /*
   * 写した元はコードスパンのパスをノート・画像・動画・ファイル・ソース参照として押せる形にしていた。
   * TSUZURAのGitビューはどこへも遷移しないので、コードスパンは書かれたまま等幅で出す。
   */
  test("コードスパンのパスは種類によらず `code` のまま", () => {
    for (const path of [
      "docs/notes/なにか.md",
      "~/notes/なにか.md",
      "/tmp/report.html",
      "/tmp/資料.pdf",
      "/tmp/a/b.png",
      "/tmp/a/b.mp4",
      "src/main.ts:76",
      "./docs/a.md",
      "[表示](./file.md)",
    ]) {
      expect(inlineTokens(`\`${path}\``)).toEqual([{ kind: "code", text: path }]);
    }
  });

  test("URLだけのコードスパンは `url` にする", () => {
    expect(inlineTokens("`https://example.com/docs/a.md`")[0]?.kind).toBe("url");
  });

  test("ローカルのパスを指すMarkdownリンクは押せない `plainLink` にし、行き先は書かれたまま持つ", () => {
    expect(inlineTokens("[レポート](docs/report.html)")[0]).toEqual({
      kind: "plainLink",
      text: "レポート",
      path: "docs/report.html",
    });
    expect(inlineTokens("[ソース](/repo/a.ts:46)")[0]).toEqual({
      kind: "plainLink",
      text: "ソース",
      path: "/repo/a.ts:46",
    });
    expect(inlineTokens("[資料](</repo/[API](draft).pdf>)")[0]).toEqual({
      kind: "plainLink",
      text: "資料",
      path: "/repo/[API](draft).pdf",
    });
  });

  test("コードスパンの外のパスは拾わない(偽リンクを本文に作らない)", () => {
    expect(shape(inlineTokens("docs/notes/なにか.md を見て"))).toEqual([
      "text:docs/notes/なにか.md を見て",
    ]);
  });
});

describe("画像の判定", () => {
  test("Markdown画像は埋め込み、画像リンクはリンク+プレビューのトークンになる", () => {
    expect(inlineTokens("![画面](docs/images/shot.png)")[0]).toEqual({
      kind: "imageEmbed",
      text: "画面",
      source: "path",
      path: "docs/images/shot.png",
      scope: "cwd",
    });
    expect(inlineTokens("[画面](docs/images/shot.png)")[0]).toEqual({
      kind: "imageLink",
      text: "画面",
      source: "path",
      path: "docs/images/shot.png",
      scope: "cwd",
    });
  });

  test("HTTP(S)画像URLはqueryを除いたパスで判定する", () => {
    expect(inlineTokens("https://example.com/shot.webp?v=2")[0]).toMatchObject({
      kind: "imageLink",
      source: "url",
      href: "https://example.com/shot.webp?v=2",
    });
  });

  test("ディレクトリつきのObsidian画像埋め込みは寸法つきの画像になる", () => {
    expect(inlineTokens("![[assets/images/logo.webp|24x24]]")[0]).toMatchObject({
      kind: "imageEmbed",
      /* `|` の後ろは寸法なので、表示文字は書かれたパスのまま */
      text: "assets/images/logo.webp",
      source: "path",
      path: "assets/images/logo.webp",
      scope: "vault",
      width: 24,
      height: 24,
    });
  });

  test("URLは画像にせずurlにする(相対パスの形に一致してしまうため)", () => {
    expect(inlineTokens("`https://example.com/a.png`")[0]?.kind).toBe("url");
  });

  test("コードスパンの外のパスは拾わない(偽リンクを本文に作らない)", () => {
    expect(shape(inlineTokens("/tmp/a/b.png を見て"))).toEqual(["text:/tmp/a/b.png を見て"]);
  });
});

describe("messageBlocks", () => {
  test("行ごとにブロックへ割り、空行も残す", () => {
    expect(messageBlocks("一行目\n\n二行目").map((b) => b.kind)).toEqual(["line", "line", "line"]);
    expect(messageBlocks("一行目\n\n二行目")[1]).toEqual({ kind: "line", tokens: [] });
  });

  test("見出しは記号を落とし、その個数をlevelとして持つ", () => {
    expect(messageBlocks("## 結論")).toEqual([
      { kind: "heading", level: 2, tokens: [{ kind: "text", text: "結論" }] },
    ]);
    expect(messageBlocks("# 章\n### 小節").map((b) => b.kind === "heading" && b.level)).toEqual([
      1, 3,
    ]);
    /* `#{1,6}` で受けているので、7個以上は見出しにならず地の文のまま残る */
    expect(messageBlocks("####### 見出しではない")[0]?.kind).toBe("line");
  });

  test("見出しの中の装飾もトークン化する", () => {
    expect(messageBlocks("# `code` の話")[0]).toEqual({
      kind: "heading",
      level: 1,
      tokens: [
        { kind: "code", text: "code" },
        { kind: "text", text: " の話" },
      ],
    });
  });

  /* `## 見出し {#hoge}` の明示id。**表示から消してidにする** */
  test("見出しの明示idは表示から落としてidとして持つ", () => {
    expect(messageBlocks("## 送信状態 {#send-status}")).toEqual([
      {
        kind: "heading",
        level: 2,
        tokens: [{ kind: "text", text: "送信状態" }],
        id: "send-status",
      },
    ]);
  });

  test("末尾に無い・形が違う `{#…}` は行き先の宣言として扱わない", () => {
    /* 説明文としての `{#…}` は字のまま残す(idを持たない) */
    for (const line of ["## `{#if}` の書き方", "## {#a} の話", "## 見出し {#a b}"]) {
      const block = messageBlocks(line)[0];
      expect(block?.kind === "heading" && block.id).toBeUndefined();
    }
  });

  /*
   * **直前の空白は必須**にしてある ── 無しまで受けると
   * `## テンプレート構文{#if}` の `{#if}` が**書かれた字なのに表示から消える**。
   */
  test("字に貼り付いた `{#…}` はidにせず、表示からも消さない", () => {
    expect(messageBlocks("## テンプレート構文{#if}")).toEqual([
      {
        kind: "heading",
        level: 2,
        tokens: [{ kind: "text", text: "テンプレート構文{#if}" }],
      },
    ]);
  });

  test("コードフェンスは記号と言語指定を落として中身だけ持つ", () => {
    expect(messageBlocks("```ts\nconst a = 1;\n```")).toEqual([
      { kind: "code", text: "const a = 1;" },
    ]);
  });

  test("コードフェンスの中はトークン化しない", () => {
    const blocks = messageBlocks("```\n**太字** https://example.com\n```");
    expect(blocks).toEqual([{ kind: "code", text: "**太字** https://example.com" }]);
  });

  test("`~~~` のフェンスも扱い、``` では閉じない", () => {
    expect(messageBlocks("~~~\na\n~~~")).toEqual([{ kind: "code", text: "a" }]);
    expect(messageBlocks("~~~\n```\n~~~")).toEqual([{ kind: "code", text: "```" }]);
  });

  test("閉じられていないフェンスは末尾までをコードブロックにする(本文を捨てない)", () => {
    expect(messageBlocks("```\n途中で切れた")).toEqual([{ kind: "code", text: "途中で切れた" }]);
  });

  test("```mermaid のフェンスは図のブロックになる(中身は原文のまま)", () => {
    expect(messageBlocks("```mermaid\ngraph TD;\n  A-->B;\n```")).toEqual([
      { kind: "mermaid", text: "graph TD;\n  A-->B;" },
    ]);
    /* 言語指定の大小と `~~~` のフェンスも同じ ── コンテナを決めるのは語であって記号ではない */
    expect(messageBlocks("~~~Mermaid\ngraph TD;\n~~~")).toEqual([
      { kind: "mermaid", text: "graph TD;" },
    ]);
  });

  test("mermaid 以外の言語指定と、語が一致しない指定は従来どおりコードブロック", () => {
    expect(messageBlocks("```mermaidjs\ngraph TD;\n```")).toEqual([
      { kind: "code", text: "graph TD;" },
    ]);
    expect(messageBlocks("```ts mermaid\nconst a = 1;\n```")).toEqual([
      { kind: "code", text: "const a = 1;" },
    ]);
  });

  test("閉じられていない ```mermaid はコードブロックへ縮退する(途中で切れた図は描けない)", () => {
    expect(messageBlocks("```mermaid\ngraph TD;\n  A-->")).toEqual([
      { kind: "code", text: "graph TD;\n  A-->" },
    ]);
  });

  test("コードスパンの中の ```mermaid は字のまま", () => {
    expect(messageBlocks("記法は `` ```mermaid `` で書く")[0]).toMatchObject({ kind: "line" });
    /* 4個で開いたフェンスの中に書かれた ```mermaid も、外側のコードブロックの中身 */
    expect(messageBlocks("````md\n```mermaid\ngraph TD;\n```\n````")).toEqual([
      { kind: "code", text: "```mermaid\ngraph TD;\n```" },
    ]);
  });

  /* 写した元が投稿のコンテナにしていた言語指定も、TSUZURAではコードブロックのまま */
  test("```slack のフェンスはコードブロックになる", () => {
    expect(messageBlocks('```slack\n{"text":"見てください"}\n```')).toEqual([
      { kind: "code", text: '{"text":"見てください"}' },
    ]);
  });

  test("フェンスの前後の行は通常行のまま", () => {
    expect(messageBlocks("前\n```\na\n```\n後").map((b) => b.kind)).toEqual([
      "line",
      "code",
      "line",
    ]);
  });

  test("箇条書きでない行頭インデントは地の文として保つ", () => {
    expect(messageBlocks("    続きの行")[0]).toEqual({
      kind: "line",
      tokens: [{ kind: "text", text: "    続きの行" }],
    });
  });
});

describe("引用", () => {
  test("`>` を落として引用ブロックにする", () => {
    expect(messageBlocks("> 引用された文")).toEqual([
      { kind: "quote", lines: [[{ kind: "text", text: "引用された文" }]] },
    ]);
  });

  test("連続する引用行は1つのブロックにまとまる(縦線を切らない)", () => {
    const blocks = messageBlocks("> 一行目\n> 二行目");
    expect(blocks.length).toBe(1);
    expect(blocks[0]).toEqual({
      kind: "quote",
      lines: [[{ kind: "text", text: "一行目" }], [{ kind: "text", text: "二行目" }]],
    });
  });

  test("引用でない行を挟むと別のブロックへ切れる", () => {
    expect(messageBlocks("> 前\n\n> 後").map((b) => b.kind)).toEqual(["quote", "line", "quote"]);
  });

  test("ネストは書かれた深さの引用になる", () => {
    expect(messageBlocks("> > 孫引き")).toEqual([
      { kind: "quote", blocks: [{ kind: "quote", lines: [[{ kind: "text", text: "孫引き" }]] }] },
    ]);
  });

  test("空の引用行は空の行として残す(段落の切れ目を消さない)", () => {
    expect(messageBlocks("> 前\n>\n> 後")).toEqual([
      {
        kind: "quote",
        lines: [[{ kind: "text", text: "前" }], [], [{ kind: "text", text: "後" }]],
      },
    ]);
  });

  test("引用の中のインライン装飾とコードスパンは効く", () => {
    const blocks = messageBlocks("> **太字**と`46ca1a2`");
    expect(blocks[0]).toEqual({
      kind: "quote",
      lines: [
        [
          { kind: "strong", text: "太字" },
          { kind: "text", text: "と" },
          { kind: "code", text: "46ca1a2" },
        ],
      ],
    });
  });

  test("コードフェンスの中の `>` は引用にしない", () => {
    expect(messageBlocks("```\n> not a quote\n```")).toEqual([
      { kind: "code", text: "> not a quote" },
    ]);
  });

  test("引用の中の見出し・箇条書きは文字のまま(コンテナを二段に組まない)", () => {
    expect(messageBlocks("> # 見出し\n> - 項目")).toEqual([
      {
        kind: "quote",
        lines: [[{ kind: "text", text: "# 見出し" }], [{ kind: "text", text: "- 項目" }]],
      },
    ]);
  });

  test("ネストした引用はマーカー間の空白によらず同じ木になる", () => {
    const two = messageBlocks("> 外\n> > 内");
    expect(messageBlocks("> 外\n>> 内")).toEqual(two);
    expect(messageBlocks("> 外\n>  > 内")).toEqual(two);
    expect(messageBlocks("> 外\n> > > 内")).not.toEqual(two);
  });
});

/**
 * admonition / callout。**両記法が同じコンテナへ合流する**ことと、
 * **記法でない `!!!` / `[!…]` をコンテナにしない**ことの2つが契約。
 */
describe("callout", () => {
  /** `type|題|中のコンテナの並び` の1行へ均す(題が無ければ `-`) */
  const shape = (text: string): string[] =>
    messageBlocks(text).map((block) =>
      block.kind === "callout"
        ? [
            block.type,
            block.title === undefined ? "-" : block.title.map((t) => t.text).join(""),
            block.blocks.map((inner) => inner.kind).join(","),
          ].join("|")
        : block.kind,
    );

  test("Obsidianの `> [!type] 題` は callout になる(記法の字は残らない)", () => {
    expect(messageBlocks("> [!warning] 推定を含む\n> 実測ではありません。")).toEqual([
      {
        kind: "callout",
        type: "warning",
        title: [{ kind: "text", text: "推定を含む" }],
        blocks: [{ kind: "line", tokens: [{ kind: "text", text: "実測ではありません。" }] }],
      },
    ]);
  });

  test('MkDocsの `!!! type "題"` + 字下げ本文も同じコンテナになる(書かれ方の違いを出さない)', () => {
    const mkdocs = shape('!!! warning "推定を含む"\n    実測ではありません。');
    expect(mkdocs).toEqual(["warning|推定を含む|line"]);
    expect(mkdocs).toEqual(shape("> [!warning] 推定を含む\n> 実測ではありません。"));
  });

  test("題が書かれていなければ持たない(種別名を本文として運ばない)", () => {
    expect(shape("> [!note]\n> 本文")).toEqual(["note|-|line"]);
    expect(shape("!!! note\n    本文")).toEqual(["note|-|line"]);
    /* MkDocsの空題(`""`)も「書かれていない」と同じ扱い */
    expect(shape('!!! note ""\n    本文')).toEqual(["note|-|line"]);
  });

  test("種別は小文字へ揃える(書き方の揺れを色の判断へ持ち込まない)", () => {
    expect(shape("> [!WARNING] 題")).toEqual(["warning|題|"]);
  });

  test("折り畳みの指定は記号だけ落とす(畳んだ状態は再現しない)", () => {
    expect(shape("> [!note]- 題\n> 本文")).toEqual(["note|題|line"]);
    expect(shape("> [!note]+ 題\n> 本文")).toEqual(["note|題|line"]);
  });

  test("未知の種別も落とさずそのまま運ぶ(色を当てるかは描く側の判断)", () => {
    expect(shape("> [!right-bubble]\n> ![[face.webp]]")).toEqual([
      "right-bubble|-|line",
    ]);
  });

  test("中の箇条書き・コードブロック・テーブルもコンテナとして描く(引用の線をここだけ越える)", () => {
    expect(shape("> [!note] 題\n> - 項目\n> ```\n> code\n> ```\n> | a |\n> |---|")).toEqual([
      "note|題|bullet,code,table",
    ]);
    expect(shape('!!! note "題"\n    - 項目\n    ```\n    code\n    ```')).toEqual([
      "note|題|bullet,code",
    ]);
  });

  test("題の行内トークンは効く(コード・リンク・装飾)", () => {
    const block = messageBlocks("> [!note] **重要**な `46ca1a2`")[0];
    if (block.kind !== "callout") throw new Error("callout のはず");
    expect(block.title).toEqual([
      { kind: "strong", text: "重要" },
      { kind: "text", text: "な " },
      { kind: "code", text: "46ca1a2" },
    ]);
  });

  /* 両記法とも、本文内のcalloutを同じ子のコンテナにする。 */
  test("callout の中の callout もコンテナになる", () => {
    expect(shape("> [!note] 外\n> > [!warning] 内\n> > 本文")).toEqual(["note|外|callout"]);
    expect(shape('!!! note "外"\n    !!! warning "内"\n    本文')).toEqual([
      "note|外|callout,line",
    ]);
  });

  /*
   * 引用マーカーを全部剥がしていた頃は、callout の中の
   * `> > 引用` が**引用のコンテナを失って地の文**になっていた。内側へ渡すのは外側1段だけ。
   */
  test("callout の中の `> > 引用` は引用のコンテナとして残る", () => {
    expect(messageBlocks("> [!note] 題\n> 本文\n> > 引用")).toEqual([
      {
        kind: "callout",
        type: "note",
        title: [{ kind: "text", text: "題" }],
        blocks: [
          { kind: "line", tokens: [{ kind: "text", text: "本文" }] },
          { kind: "quote", lines: [[{ kind: "text", text: "引用" }]] },
        ],
      },
    ]);
  });

  /*
   * `> > [!note]` は**外側の引用を飛び越えられない**
   * (剥がす前の字に頭の判定を当てていた頃は、トップレベルの callout へ昇格していた)。
   */
  test("`> > [!note]` は外側の引用の中にcalloutを持つ", () => {
    expect(messageBlocks("> > [!note] 題\n> > 本文")).toEqual([
      {
        kind: "quote",
        blocks: [
          {
            kind: "callout",
            type: "note",
            title: [{ kind: "text", text: "題" }],
            blocks: [{ kind: "line", tokens: [{ kind: "text", text: "本文" }] }],
          },
        ],
      },
    ]);
  });

  test("`[!…]` が1行目でない引用は従来どおりの引用のまま", () => {
    expect(shape("> 本文\n> [!note] 題")).toEqual(["quote"]);
  });

  test("行頭+空白+ASCIIの種別名を満たさない `!!!` は地の文のまま", () => {
    /* 「!!!」で終わる行・4本の感嘆符・引用符のない追加クラス */
    expect(shape("すごい!!!\n!!!!\n!!! note inline end\n!!!日本語")).toEqual([
      "line",
      "line",
      "line",
      "line",
    ]);
  });

  test("MkDocsの本文は4スペースかタブの字下げだけ(浅い字下げはコンテナの外)", () => {
    expect(shape('!!! note "題"\n  浅い字下げ')).toEqual(["note|題|", "line"]);
    expect(shape('!!! note "題"\n\t本文')).toEqual(["note|題|line"]);
  });

  test("MkDocsのコンテナは字下げが切れたところで閉じる(後ろの段落を飲み込まない)", () => {
    expect(shape('!!! note "題"\n    中身\n\n次の段落')).toEqual(["note|題|line", "line", "line"]);
  });

  test("MkDocsの本文の中の空行はコンテナへ入れる(後ろにまだ字下げの行があるとき)", () => {
    const block = messageBlocks('!!! note "題"\n    前\n\n    後')[0];
    if (block.kind !== "callout") throw new Error("callout のはず");
    expect(block.blocks.map((inner) => inner.kind)).toEqual(["line", "line", "line"]);
  });

  test("コードフェンスの中の記法はコンテナにしない(「書き方」を説明したノートが化けない)", () => {
    expect(messageBlocks('```\n!!! note "題"\n```')).toEqual([
      { kind: "code", text: '!!! note "題"' },
    ]);
  });

  test("コンテナは開いた行から中身の最後の行までを占める(行番号がずれない)", () => {
    expect(
      messageBlockEntries('前\n!!! note "題"\n    中身\n    まだ中身\n\n後').map(
        (entry) => `${entry.block.kind}@${entry.line}+${entry.lines}`,
      ),
    ).toEqual(["line@1+1", "callout@2+3", "line@5+1", "line@6+1"]);
  });
});

/** 箇条書きだけを取り出した段数の列。項目でない行は -1(並びの検算に使う) */
const depths = (text: string): number[] =>
  messageBlocks(text).map((block) => (block.kind === "bullet" ? block.depth : -1));

describe("箇条書き", () => {
  test("`-` `*` `+` は中黒へ置き換える", () => {
    for (const mark of ["-", "*", "+"]) {
      const block = messageBlocks(`${mark} 項目`)[0];
      expect(block).toEqual({
        kind: "bullet",
        marker: "•",
        depth: 0,
        tokens: [{ kind: "text", text: "項目" }],
      });
      expect(block && "ordered" in block).toBe(false);
    }
  });

  test("番号付きは番号のまま残す", () => {
    expect(messageBlocks("1. 最初")[0]).toEqual({
      kind: "bullet",
      marker: "1.",
      depth: 0,
      ordered: true,
      tokens: [{ kind: "text", text: "最初" }],
    });
    expect(messageBlocks("2) 次")[0]).toEqual({
      kind: "bullet",
      marker: "2)",
      depth: 0,
      ordered: true,
      tokens: [{ kind: "text", text: "次" }],
    });
  });

  test("タスクリストはチェック状態を持ち、記号を本文から除く", () => {
    expect(messageBlocks("- [ ] 未チェック\n- [x] チェック済\n- [X] 大文字もチェック済")).toEqual([
      {
        kind: "bullet",
        marker: "•",
        depth: 0,
        checked: false,
        tokens: [{ kind: "text", text: "未チェック" }],
      },
      {
        kind: "bullet",
        marker: "•",
        depth: 0,
        checked: true,
        tokens: [{ kind: "text", text: "チェック済" }],
      },
      {
        kind: "bullet",
        marker: "•",
        depth: 0,
        checked: true,
        tokens: [{ kind: "text", text: "大文字もチェック済" }],
      },
    ]);
  });

  test("番号付きタスクリストは番号とチェック状態の両方を残す", () => {
    expect(messageBlocks("1. [ ] 手順")[0]).toEqual({
      kind: "bullet",
      marker: "1.",
      depth: 0,
      ordered: true,
      checked: false,
      tokens: [{ kind: "text", text: "手順" }],
    });
  });

  test("空白を挟まない角括弧はタスクリストにしない", () => {
    const block = messageBlocks("- [x]本文")[0];
    expect(block).toEqual({
      kind: "bullet",
      marker: "•",
      depth: 0,
      tokens: [{ kind: "text", text: "[x]本文" }],
    });
    expect(block && "checked" in block).toBe(false);
  });

  test("本文なし・タブ区切り・入れ子でもチェック状態を保つ", () => {
    expect(messageBlocks("- [x]")[0]).toMatchObject({ checked: true, tokens: [] });
    expect(messageBlocks("- [x]\t本文")[0]).toMatchObject({
      checked: true,
      tokens: [{ kind: "text", text: "本文" }],
    });
    expect(messageBlocks("- [ ] 親\n    - [x] 子")).toMatchObject([
      { checked: false, depth: 0 },
      { checked: true, depth: 1 },
    ]);
  });

  test("空・未対応文字・括弧内空白はタスクリストにしない", () => {
    for (const text of ["- [] 本文", "- [y] 本文", "- [ x] 本文"]) {
      const block = messageBlocks(text)[0];
      expect(block && "checked" in block).toBe(false);
    }
  });

  test("インデント幅は段数へ畳む(幅そのものは持たない)", () => {
    expect(depths("- 親\n    - 子\n        - 孫")).toEqual([0, 1, 2]);
  });

  test("2スペース派でも4スペース派でも同じ段数になる", () => {
    expect(depths("- 親\n  - 子")).toEqual([0, 1]);
  });

  test("記号の後ろに空白が無ければ箇条書きにしない(水平線・強調を食わない)", () => {
    expect(messageBlocks("---")[0]?.kind).toBe("line");
    expect(messageBlocks("**太字**")[0]?.kind).toBe("line");
    expect(messageBlocks("-記号")[0]?.kind).toBe("line");
  });

  test("項目の中のインライン装飾とリンクは効く", () => {
    expect(messageBlocks("- `46ca1a2` を見て")[0]).toEqual({
      kind: "bullet",
      marker: "•",
      depth: 0,
      tokens: [
        { kind: "code", text: "46ca1a2" },
        { kind: "text", text: " を見て" },
      ],
    });
  });

  test("コードフェンスの中の `- ` は箇条書きにしない", () => {
    expect(messageBlocks("```\n- ls\n```")).toEqual([{ kind: "code", text: "- ls" }]);
  });
});

/*
 * 実際の文章を通して確かめた挙動を、そのまま固定する。
 * 現れなかった形は**書かない**(想像で契約を増やさない)。
 */
describe("実際の文章で確かめた挙動", () => {
  /*
   * **ディレクトリを伴わない短縮形も画像として扱う**。`![[…]]` は画像を
   * 貼るためだけの記法なので、コードスパンのパスに要る「ディレクトリで誤爆を絞る」が要らない。
   */
  test("裸のファイル名の画像埋め込みも画像にする", () => {
    expect(shape(inlineTokens("![[radar-chart.svg]]"))).toEqual(["imageEmbed:radar-chart.svg"]);
  });

  /* `|` の後ろは**寸法**(Obsidianの埋め込みにaliasは無い)。表示文字に流用しない */
  test("埋め込みの `|24x24` は表示文字ではなく寸法として読む", () => {
    const [token] = inlineTokens("![[icon-face.webp|24x24]]");
    expect(token).toMatchObject({
      kind: "imageEmbed",
      text: "icon-face.webp",
      width: 24,
      height: 24,
    });
  });

  test("数字の形でない `|` の後ろは表示文字として残す", () => {
    expect(shape(inlineTokens("![[face.webp|顔の絵]]"))).toEqual(["imageEmbed:顔の絵"]);
  });

  test("画像でない埋め込みは原文へ戻す", () => {
    expect(shape(inlineTokens("![[ただのノート]]"))).toEqual(["text:![[ただのノート]]"]);
  });

  test("コードフェンスの言語指定は落とす", () => {
    // ```bash / ```diff / ```json など。中身は1字も失われない
    expect(messageBlocks("```bash\nls -la\n```")).toEqual([{ kind: "code", text: "ls -la" }]);
  });

  test("`diff` と `patch` のフェンスだけは描き方として言語を運ぶ", () => {
    expect(messageBlocks("```diff\n-a\n+b\n```")).toEqual([
      { kind: "code", text: "-a\n+b", lang: "diff" },
    ]);
    expect(messageBlocks("```Patch\n-a\n```")).toEqual([
      { kind: "code", text: "-a", lang: "diff" },
    ]);
  });

  test("閉じないまま尽きた `diff` のフェンスも言語を運ぶ", () => {
    expect(messageBlocks("```diff\n-a\n+b")).toEqual([
      { kind: "code", text: "-a\n+b", lang: "diff" },
    ]);
  });

  test("コードブロックの中のコードスパンはトークン化しない", () => {
    expect(messageBlocks("```\n`46ca1a2`\n```")).toEqual([{ kind: "code", text: "`46ca1a2`" }]);
  });
});

/**
 * テーブル。**誤爆対策の本体は「区切り行を含むこと」**。
 * 満たさない `|` の行が地の文のまま残ることまで、ここで固定する。
 */
describe("テーブル", () => {
  const table = (text: string) => {
    const block = messageBlocks(text)[0];
    if (block?.kind !== "table") throw new Error(`tableにならなかった: ${text}`);
    return block;
  };

  /** セルを読みやすく畳む(トークンの中身は他のテストが見ている) */
  const texts = (rows: TableRow[]): string[][] =>
    rows.map((row) => row.map((cell) => cell.map((token) => token.text).join("")));

  test("区切り行より前がヘッダ、後がボディ", () => {
    const block = table("| 名前 | 役割 |\n|---|---|\n| 山田 | 開発 |\n| 佐藤 | 調査 |");
    expect(texts(block.header)).toEqual([["名前", "役割"]]);
    expect(texts(block.rows)).toEqual([
      ["山田", "開発"],
      ["佐藤", "調査"],
    ]);
  });

  test("セルの中身は行内トークンを通す(コード・装飾が効く)", () => {
    const block = table("| a | b |\n|---|---|\n| `4a9b5b9` | **太字** |");
    expect(block.rows[0]?.[0]?.[0]).toEqual({ kind: "code", text: "4a9b5b9" });
    expect(block.rows[0]?.[1]?.[0]).toEqual({ kind: "strong", text: "太字" });
  });

  test("エスケープしたパイプは列を分けず、表示ではエスケープを外す", () => {
    const block = table("| id | name |\n|---|---|\n| 1 | hoge\\|huga |");
    expect(texts(block.header)).toEqual([["id", "name"]]);
    expect(texts(block.rows)).toEqual([["1", "hoge|huga"]]);
  });

  test("偶数個のバックスラッシュ直後のパイプは列区切りのまま", () => {
    const block = table("| a | b | c |\n|---|---|---|\n| 1 | left\\\\|right |");
    expect(texts(block.rows)).toEqual([["1", "left\\\\", "right"]]);
  });

  test("行末のエスケープしたパイプも最終セルの中身として残す", () => {
    const block = table("| a | b |\n|---|---|\n| 1 | tail\\|");
    expect(texts(block.rows)).toEqual([["1", "tail|"]]);
  });

  test("ヘッダ・セル先頭・奇数3本のバックスラッシュでも同じ規則", () => {
    const block = table("| a\\|x | b |\n|---|---|\n| \\|head | x\\\\\\|y |");
    expect(texts(block.header)).toEqual([["a|x", "b"]]);
    expect(texts(block.rows)).toEqual([["|head", "x\\\\|y"]]);
  });

  test("コードスパン内でもエスケープしたパイプをセル区切りにしない", () => {
    const block = table("| a | b |\n|---|---|\n| `x\\|y` | 2 |");
    expect(block.rows[0]?.[0]).toEqual([{ kind: "code", text: "x|y" }]);
  });

  test("揃っていない列数は空セルで埋め、余りは捨てない", () => {
    const block = table("| a | b | c |\n|---|---|\n| 1 |\n| 1 | 2 | 3 |");
    expect(texts(block.header)).toEqual([["a", "b", "c"]]);
    expect(texts(block.rows)).toEqual([
      ["1", "", ""],
      ["1", "2", "3"],
    ]);
  });

  test("区切り行が無ければテーブルにしない(行は1つも落とさず地の文のまま)", () => {
    const blocks = messageBlocks("| a | b |\n| 1 | 2 |");
    expect(blocks.map((b) => b.kind)).toEqual(["line", "line"]);
    expect(blocks[0]).toMatchObject({ tokens: [{ kind: "text", text: "| a | b |" }] });
  });

  test("区切り行だけの行は従来どおり落とす(コンテナにする中身が無い)", () => {
    expect(messageBlocks("前\n|---|---|\n後").map((b) => b.kind)).toEqual(["line", "line"]);
  });

  test("空行や地の文で連なりが切れる", () => {
    expect(messageBlocks("| a |\n|---|\n| 1 |\n\n続き").map((b) => b.kind)).toEqual([
      "table",
      "line",
      "line",
    ]);
  });

  test("コードフェンスの中は対象外", () => {
    expect(messageBlocks("```\n| a |\n|---|\n```")).toEqual([
      { kind: "code", text: "| a |\n|---|" },
    ]);
  });

  test("引用の中のテーブルは引用のまま(コンテナを二重に組まない)", () => {
    expect(messageBlocks("> | a |\n> |---|").map((b) => b.kind)).toEqual(["quote"]);
  });

  test("ヘッダだけのテーブルもコンテナにする(ボディが無いだけ)", () => {
    const block = table("| a | b |\n|---|---|");
    expect(texts(block.header)).toEqual([["a", "b"]]);
    expect(block.rows).toEqual([]);
  });

  test("行頭が `|` でない行はテーブルの行にしない", () => {
    expect(messageBlocks("見出し | a |\n|---|---|").map((b) => b.kind)).toEqual(["line"]);
  });
});

/**
 * 本文にインラインで書かれた `<svg>`。
 * **開きは行頭だけ・閉じが来なければ地の文へ戻す**の2つが、誤爆の向きを決めている。
 */
describe("インラインSVG", () => {
  const svg = ['<svg xmlns="http://www.w3.org/2000/svg">', '  <circle r="5"/>', "</svg>"];

  test("複数行の `<svg>` を1つのブロックにする(中は原文のまま)", () => {
    expect(messageBlocks(svg.join("\n"))).toEqual([{ kind: "svg", text: svg.join("\n") }]);
  });

  test("1行で書かれたSVGも1つのブロックになる", () => {
    expect(messageBlocks("<svg><circle r='5'/></svg>")).toEqual([
      { kind: "svg", text: "<svg><circle r='5'/></svg>" },
    ]);
  });

  test("開始タグの途中で改行できる。4つの空白を付けたコードは図にしない", () => {
    for (const indent of ["", "  ", "   "]) {
      const text = indent + '<svg\n  viewBox="0 0 96 100">\n</svg>';
      expect(messageBlocks(text)).toEqual([{ kind: "svg", text }]);
    }
    for (const line of ["    <svg></svg>", "<svgfoo></svg>"]) {
      expect(messageBlocks(line).some(block => block.kind === "svg")).toBe(false);
    }
  });

  test("前後の本文は従来どおり(図の前後で切れる)", () => {
    expect(messageBlocks(`前\n${svg.join("\n")}\n後`).map((b) => b.kind)).toEqual([
      "line",
      "svg",
      "line",
    ]);
  });

  test("中の `>` や `|` をコンテナの記号として読まない(図が途中で切れる)", () => {
    const nested = ["<svg>", "> 引用に見える行", "| a | b |", "</svg>"];
    expect(messageBlocks(nested.join("\n"))).toEqual([{ kind: "svg", text: nested.join("\n") }]);
  });

  test("コードブロックの中の `<svg>` は図にしない(書き方の説明が図になる)", () => {
    expect(messageBlocks(`\`\`\`html\n${svg.join("\n")}\n\`\`\``)).toEqual([
      { kind: "code", text: svg.join("\n") },
    ]);
  });

  test("行の途中の `<svg` は拾わない(他のHTMLの中に入れ子で書かれた形)", () => {
    const line = `<img src="data:image/svg+xml;utf8,<svg viewBox='0 0 1 1'></svg>" />`;
    expect(messageBlocks(line).map((b) => b.kind)).toEqual(["line"]);
  });

  test("閉じが来なければ1行ずつ地の文へ戻す(以降の本文を飲み込まない)", () => {
    /* `<svg>` と書いただけの説明文で、残りの本文が丸ごと消えないための縮退 */
    const blocks = messageBlocks("<svg> と書く\n## 見出し\n本文");
    expect(blocks.map((b) => b.kind)).toEqual(["line", "line", "line"]);
    expect(
      blocks.map((b) => (b.kind === "line" ? b.tokens.map((t) => t.text).join("") : "")),
    ).toEqual(["<svg> と書く", "## 見出し", "本文"]);
  });

  test("原文での位置は開きの行から閉じの行まで", () => {
    const entries = messageBlockEntries(`前\n${svg.join("\n")}\n後`);
    expect(entries[1]).toMatchObject({ line: 2, lines: 3 });
    expect(entries[2]).toMatchObject({ line: 5, lines: 1 });
  });
});

/**
 * バッククォートの**長さ**を解する。
 * 崩壊の本体はフェンス側で、インライン側は根が同じなので併せて直した。
 */
describe("バッククォートの長さ", () => {
  test("4個で開いたフェンスは中の3個で閉じない(以降の本文を飲み込まない)", () => {
    const blocks = messageBlocks("````markdown\n```\nコード\n```\n````\n後の本文");
    expect(blocks.map((b) => b.kind)).toEqual(["code", "line"]);
    expect(blocks[0]).toEqual({ kind: "code", text: "```\nコード\n```" });
    expect(blocks[1]).toMatchObject({ tokens: [{ kind: "text", text: "後の本文" }] });
  });

  test("閉じは開きより長くてもよい(同じ文字であること)", () => {
    expect(messageBlocks("```\na\n`````")).toEqual([{ kind: "code", text: "a" }]);
  });

  test("`~~~` で開いたフェンスは ``` では閉じない(記号が違う)", () => {
    expect(messageBlocks("~~~\n```\na\n~~~")).toEqual([{ kind: "code", text: "```\na" }]);
  });

  test("後ろに文字が続く行は閉じフェンスにしない(コード中の ```js を食わない)", () => {
    expect(messageBlocks("````\n```js\nconst a = 1;\n```\n````")).toEqual([
      { kind: "code", text: "```js\nconst a = 1;\n```" },
    ]);
  });

  test("閉じられていないフェンスは末尾までを1ブロックにする(従来どおり)", () => {
    expect(messageBlocks("```\na\nb")).toEqual([{ kind: "code", text: "a\nb" }]);
  });

  test("二重で囲んだコードスパンは中のバッククォートごと中身になる", () => {
    expect(inlineTokens("`` `code` ``")).toEqual([{ kind: "code", text: "`code`" }]);
  });

  test("N個で開いてN個で閉じる(短い側では閉じない)", () => {
    expect(inlineTokens("``a`b``")).toEqual([{ kind: "code", text: "a`b" }]);
  });

  test("中身の前後の空白1つだけを落とす", () => {
    expect(inlineTokens("` a `")[0]).toEqual({ kind: "code", text: "a" });
    expect(inlineTokens("`  a  `")[0]).toEqual({ kind: "code", text: " a " });
  });

  test("中身が空白だけなら落とさない(書いた文字を消さない)", () => {
    expect(inlineTokens("`   `")[0]).toEqual({ kind: "code", text: "   " });
  });

  test("バッククォートを含む中身はコードのまま", () => {
    for (const line of ["`` `4a9b5b9` ``", "`` `shared/a.md` ``", "`` `/tmp/a/b.png` ``"]) {
      expect(inlineTokens(line)[0]?.kind).toBe("code");
    }
  });

  test("二重で囲んでもコードスパンが最優先(中の記号を装飾として解釈しない)", () => {
    expect(inlineTokens("`` **太字** ``")).toEqual([{ kind: "code", text: "**太字**" }]);
  });
});

describe("`<br>` を改行として描く", () => {
  test("地の文の `<br>` は改行トークンになる(字としては残らない)", () => {
    expect(shape(inlineTokens("前<br>後"))).toEqual(["text:前", "break:", "text:後"]);
  });

  test("自己閉じ・空白つき・大文字のどれも同じ改行トークン", () => {
    for (const mark of ["<br/>", "<br />", "<BR/>", "<Br>"]) {
      expect(shape(inlineTokens(`前${mark}後`))).toEqual(["text:前", "break:", "text:後"]);
    }
  });

  test("行末の `<br>` は落とす(書かれていない空行を積まない)", () => {
    expect(shape(inlineTokens("末尾<br>"))).toEqual(["text:末尾"]);
    expect(inlineTokens("<br>")).toEqual([]);
  });

  test("コードスパンの中は字のまま", () => {
    expect(inlineTokens("`a<br>b`")).toEqual([{ kind: "code", text: "a<br>b" }]);
  });

  test("コードフェンスの中は字のまま(トークン化を通らない)", () => {
    expect(messageBlocks("```\na<br>b\n```")).toEqual([{ kind: "code", text: "a<br>b" }]);
  });

  test("箇条書きの本文でも効く", () => {
    const block = messageBlocks("- 前<br>後")[0];
    expect(block?.kind).toBe("bullet");
    expect(block?.kind === "bullet" ? shape(block.tokens) : []).toEqual([
      "text:前",
      "break:",
      "text:後",
    ]);
  });

  test("テーブルのセルでも効く(Obsidianのノートで常用される)", () => {
    const block = messageBlocks("| a | b |\n|---|---|\n| 上<br>下 | c |")[0];
    expect(block?.kind).toBe("table");
    expect(block?.kind === "table" ? shape(block.rows[0]?.[0] ?? []) : []).toEqual([
      "text:上",
      "break:",
      "text:下",
    ]);
  });

  test("引用の中でも効く", () => {
    const block = messageBlocks("> 前<br>後")[0];
    expect(block?.kind).toBe("quote");
    expect(block?.kind === "quote" ? shape(block.lines?.[0] ?? []) : []).toEqual([
      "text:前",
      "break:",
      "text:後",
    ]);
  });

  test("calloutの中でも効く", () => {
    const block = messageBlocks("> [!note] 題\n> 前<br>後")[0];
    expect(block?.kind).toBe("callout");
    const inner = block?.kind === "callout" ? block.blocks[0] : undefined;
    expect(inner?.kind === "line" ? shape(inner.tokens) : []).toEqual([
      "text:前",
      "break:",
      "text:後",
    ]);
  });

  test("改行トークンは原文位置を持たない(描画差分は安全側へ倒れる)", () => {
    expect(inlineTokenSpans("前<br>後").map(({ token, from }) => `${token.kind}:${from}`)).toEqual([
      "text:0,1",
      "break:null",
      "text:5,6",
    ]);
  });
});

/**
 * トークンの表示テキストが**原文のどこから来たか**。
 *
 * 差分の行をrenderしてよいかの判定に要る ── renderは**原文の一部を画面から消す**ので、
 * 消える位置が変わった行を描くと**変わったのに変わって見えない**。
 * **`from` が `null` は「対応が取れない」という申告**で、判定側は安全側(描かない)へ倒す。
 */
describe("inlineTokenSpans", () => {
  const spans = (line: string): string[] =>
    inlineTokenSpans(line).map(
      ({ token, from }) => `${token.kind}:${token.text}@${from ? from.join("-") : "null"}`,
    );

  test("地の文と装飾は、表示に出る文字の範囲を指す", () => {
    /* `**` の内側だけが表示に出るので、太字の範囲は記号を含まない */
    expect(spans("a **b** c")).toEqual(["text:a @0-2", "strong:b@4-5", "text: c@7-9"]);
  });

  test("コードスパンは囲みの内側。前後の空白1つを落とした場合も追従する", () => {
    expect(spans("`x`")).toEqual(["code:x@1-2"]);
    /* 二重で囲んだ書き方は、落とした空白のぶん内側から始まる */
    expect(spans("`` x ``")).toEqual(["code:x@3-4"]);
  });

  test("wikilinkはaliasの位置を指す(ノート名は表示に出ない)", () => {
    expect(spans("[[docs/a|参照]]")).toEqual(["wikilink:参照@9-11"]);
    /* aliasが無ければ中身がそのまま表示に出る */
    expect(spans("[[docs/a]]")).toEqual(["wikilink:docs/a@2-8"]);
  });

  test("リンクは表示側の位置を指す(行き先は表示に出ない)", () => {
    expect(spans("[表示](https://example.com/a)")).toEqual(["link:表示@1-3"]);
  });

  test("表示が空の山括弧リンクは、囲みを除いた行き先の位置を指す", () => {
    expect(inlineTokenSpans("[](</a b>)")).toEqual([
      {
        token: { kind: "plainLink", text: "/a b", path: "/a b" },
        from: [4, 8],
      },
    ]);
  });

  test("内側の記号を剥がした装飾は対応を持たない(たまたま同じ文字列を探しに行かない)", () => {
    /* `**`code`**` は内側の記号が消えるので、原文と1文字ずつ対応しない */
    expect(spans("**`x`**")).toEqual(["strong:x@null"]);
  });

  test("畳んだ地の文は、範囲が隣り合っているときだけ繋ぐ", () => {
    /* 埋め込みは `[[` を挟んで飛ぶので、繋ぐと消えた記号まで表示に出ていることになる */
    expect(spans("![[ただのノート]]")).toEqual(["text:![[ただのノート]]@0-11"]);
  });

  /* 画像にした埋め込みは原文の一部と1対1で対応しない(記号もサイズ指定も表示に出ない) */
  test("画像の埋め込みは原文の範囲を持たない", () => {
    expect(spans("![[a.webp|24x24]]")).toEqual(["imageEmbed:a.webp@null"]);
  });
});

/**
 * 行番号(`messageBlockEntries`)。**ソースタブと同じ数**を出すのがこの契約で、
 * ずれると突き合わせた人は存在しない行を探すことになる。
 */
describe("messageBlockEntries(原文での位置)", () => {
  /** `コンテナ@開始行+行数` の1行へ均す */
  const shape = (text: string, from?: number): string[] =>
    messageBlockEntries(text, from).map(
      (entry) => `${entry.block.kind}@${entry.line}+${entry.lines}`,
    );

  test("コンテナの記号の行から数え、記号の行も丈に含める", () => {
    const note = [
      "# 見出し", // 1
      "", // 2
      "段落", // 3
      "", // 4
      "| a | b |", // 5
      "|---|---|", // 6
      "| 1 | 2 |", // 7
      "", // 8
      "```ts", // 9
      "const a = 1;", // 10
      "```", // 11
      "", // 12
      "> 引用1", // 13
      "> 引用2", // 14
      "", // 15
      "- 箇条書き", // 16
    ].join("\n");
    expect(shape(note)).toEqual([
      "heading@1+1",
      "line@2+1",
      "line@3+1",
      "line@4+1",
      /* テーブルは区切り行も込みで1ブロック(3行) */
      "table@5+3",
      "line@8+1",
      /* コードフェンスは開きと閉じの記号も込み(3行) */
      "code@9+3",
      "line@12+1",
      /* 引用は連続する `>` をまとめて1ブロック */
      "quote@13+2",
      "line@15+1",
      "bullet@16+1",
    ]);
  });

  test("範囲は隙間なく続く(前のブロックの終わりが次の始まり)", () => {
    const note = "冒頭\n\n## 節\n\n```\nx\n```\n\n> 引用\n\n最後";
    let next = 1;
    for (const entry of messageBlockEntries(note)) {
      expect(entry.line).toBe(next);
      next = entry.line + entry.lines;
    }
    /* 最後まで数え切る ── どこかで飛べば、その先の番号が全部ずれている */
    expect(next - 1).toBe(note.split("\n").length);
  });

  test("閉じていないフェンスは末尾までを1ブロックとして数える", () => {
    expect(shape("前\n```\n途中で切れた")).toEqual(["line@1+1", "code@2+2"]);
  });

  test("`from` は本文の1行目がファイルの何行目かを言う(frontmatterの丈)", () => {
    /* frontmatterが4行のノートなら、本文の1行目はファイルの5行目 */
    expect(shape("# 見出し\n本文", 5)).toEqual(["heading@5+1", "line@6+1"]);
  });
});

describe("脚注の名前", () => {
  const kinds = (text: string) => messageBlocks(text).map((block) => block.kind);

  test("参照と定義は同じ字の規則で名前を読み、参照された定義は末尾の脚注になる", () => {
    const blocks = messageBlocks("本文[^a-1]\n\n[^a-1]: 定義");
    expect(blocks.map((block) => block.kind)).toEqual(["line", "line", "footnote"]);
    const line = blocks[0] as Extract<MessageBlock, { kind: "line" }>;
    const reference = line.tokens.find((token) => token.kind === "footnote");
    expect(reference && "definition" in reference ? reference.definition?.number : null).toBe(1);
  });

  test("名前に `[` を含む行は、参照も定義も記法にしない", () => {
    expect(shape(inlineTokens("本文[^a[b]"))).toEqual(["text:本文[^a[b]"]);
    expect(kinds("本文\n\n[^a[b]: 定義")).toEqual(["line", "line", "line"]);
  });

  test("名前に `[` を含む行は、前の定義の続きを終わらせない", () => {
    const note = messageBlocks("参照[^a]\n\n[^a]: 定義\n    [^b[c]: 続き").at(-1);
    expect(note?.kind).toBe("footnote");
    expect(note && "raw" in note ? note.raw : "").toContain("[^b[c]: 続き");
  });
});
