/*
 * parliament の `packages/web/src/diff-embed.spec.ts` から、TSUZURAが写した部分を写した。
 * 画像の取得の表(`embedRequests`・`embedFacesOf`・`embedCacheKey`)はTSUZURAに無いので外し、
 * TSUZURAの規則のテストを足した。
 */
import { describe, expect, test } from "vitest";
import {
  bindEmbedImages,
  type DiffFile,
  embedKeyOf,
  markEmbedChanges,
  servedCandidateVisits,
} from "./diff-embed";
import { alignMarkdownDiff } from "./render-diff";
import { changedHunks, foldRemovedBlocks, foldUnchangedRows } from "./diff-view";
import { alignMarkdownBlocks } from "./markdown-diff";
import { inlineTokens, messageBlockEntries } from "./message-tokens";

const tokenOf = (line: string) => {
  const token = inlineTokens(line).find((candidate) => candidate.kind === "imageEmbed");
  if (!token) throw new Error(`画像の埋め込みがありません: ${line}`);
  return token;
};

/** 一覧の1件。**中身は結びの判断に効かない**ので、名前と状態だけを与える */
const changed = (
  path: string,
  status: DiffFile["status"],
  oldPath: string | null = null,
): DiffFile => ({ path, oldPath, status });

const blocksOf = (text: string) =>
  alignMarkdownBlocks(messageBlockEntries(text), messageBlockEntries(text)).blocks;

test("引用→callout→引用の画像と題の顔を結び、画像変更を外側へ集約する", () => {
  const blocks = blocksOf("> 親\n>> [!note] ![[face.webp|24x24]]\n>>> ![[body.webp]]");
  const bindings = bindEmbedImages(blocks, [
    changed("images/face.webp", "modified"),
    changed("images/body.webp", "modified"),
  ]);
  expect([...bindings.keys()]).toEqual(["face.webp", "body.webp"]);
  const marked = markEmbedChanges(blocks, bindings);
  expect(marked[0].status).toBe("modified");
  const outer = marked[0];
  if (outer.kind !== "quote" || !outer.blocks) throw new Error("複合quote");
  expect(outer.blocks.map((block) => block.status)).toEqual(["equal", "equal"]);
  const rows = foldUnchangedRows(foldRemovedBlocks(marked, true), true);
  expect(changedHunks(rows)).toEqual([{ at: 0, endAt: 0, tone: "both" }]);
});

test("入れ子の同名画像も候補が複数なら結ばない", () => {
  const blocks = blocksOf("> 親\n>> [!note]\n>>> ![[face.webp]]");
  const bindings = bindEmbedImages(blocks, [
    changed("a/face.webp", "modified"),
    changed("b/face.webp", "modified"),
  ]);
  expect(bindings.size).toBe(0);
  expect(markEmbedChanges(blocks, bindings)[0].status).toBe("equal");
});

describe("bindEmbedImages", () => {
  test("短縮形はbasenameで一覧の1件に結ぶ", () => {
    const bindings = bindEmbedImages(blocksOf("![[radar-mimiko.svg]]"), [
      changed("agents/mimiko/radar-mimiko.svg", "modified"),
      changed("agents/mimiko/みみこ.md", "modified"),
    ]);
    expect(bindings.get("radar-mimiko.svg")).toEqual({
      path: "agents/mimiko/radar-mimiko.svg",
      oldPath: null,
      status: "modified",
    });
  });

  test("パスを伴う形はパスが完全に一致したときだけ結ぶ", () => {
    const files = [changed("shared/images/face.webp", "added")];
    expect(bindEmbedImages(blocksOf("![[shared/images/face.webp]]"), files).size).toBe(1);
    /* 末尾が同じでも別のディレクトリは別のファイル(黙って寄せない) */
    expect(bindEmbedImages(blocksOf("![[images/face.webp]]"), files).size).toBe(0);
  });

  test("一覧に無い画像は結ばない", () => {
    expect(bindEmbedImages(blocksOf("![[radar-neo.svg]]"), []).size).toBe(0);
  });

  test("同じ名前が一覧に2つあれば結ばない", () => {
    const bindings = bindEmbedImages(blocksOf("![[icon.webp]]"), [
      changed("members/icon.webp", "modified"),
      changed("projects/icon.webp", "modified"),
    ]);
    expect(bindings.size).toBe(0);
  });

  /* TSUZURA: 結び先に改名前のパスも持たせる(旧側はそこから読む) */
  test("renameは旧い名前でも結び、改名前のパスを持つ", () => {
    const files = [changed("agents/radar-new.svg", "renamed", "agents/radar-old.svg")];
    expect(bindEmbedImages(blocksOf("![[radar-old.svg]]"), files).get("radar-old.svg")).toEqual({
      path: "agents/radar-new.svg",
      oldPath: "agents/radar-old.svg",
      status: "renamed",
    });
    expect(bindEmbedImages(blocksOf("![[radar-new.svg]]"), files).size).toBe(1);
  });

  /* TSUZURA: 改名の旧名と別のファイルの新名が同じでも、同じファイルを2度数えない */
  test("改名で旧名と新名のbasenameが同じファイルは1件と数える", () => {
    const files = [changed("b/face.webp", "renamed", "a/face.webp")];
    expect(bindEmbedImages(blocksOf("![[face.webp]]"), files).size).toBe(1);
  });

  test("URLの埋め込みと画像でないファイルは結ばない", () => {
    expect(
      bindEmbedImages(blocksOf("![](https://example.com/a.png)"), [changed("a.png", "modified")])
        .size,
    ).toBe(0);
    expect(bindEmbedImages(blocksOf("![[notes.md]]"), [changed("notes.md", "modified")]).size).toBe(
      0,
    );
  });

  test("表や引用の中の埋め込みも見つける", () => {
    const table = "| 立ち絵 |\n| --- |\n| ![[stand.webp]] |";
    expect(bindEmbedImages(blocksOf(table), [changed("images/stand.webp", "modified")]).size).toBe(
      1,
    );
    expect(
      bindEmbedImages(blocksOf("> ![[stand.webp]]"), [changed("images/stand.webp", "modified")])
        .size,
    ).toBe(1);
  });
});

describe("bindEmbedImages の ![alt](path)", () => {
  const markdownKey = (path: string) => embedKeyOf(tokenOf(`![a](${path})`)) ?? "";
  const sizeOf = (line: string, files: DiffFile[], notePath: string | null = "docs/x.md") =>
    bindEmbedImages(blocksOf(line), files, { notePath }).size;

  test("ノートのディレクトリ基準で結ぶ", () => {
    const files = [changed("docs/images/a.png", "modified")];
    const bindings = bindEmbedImages(blocksOf("![a](../images/a.png)"), files, {
      notePath: "docs/guide/x.md",
    });
    expect(bindings.get(markdownKey("../images/a.png"))?.path).toBe("docs/images/a.png");
    expect(sizeOf("![a](./images/a.png)", files)).toBe(1);
  });

  test("リポジトリの根基準や末尾一致へは広げない", () => {
    const files = [changed("images/a.png", "modified")];
    expect(sizeOf("![a](./images/a.png)", files, "docs/guide.md")).toBe(0);
    expect(sizeOf("![a](images/a.png)", files, "docs/guide.md")).toBe(0);
  });

  test("同じ名前に2件当たれば結ばない", () => {
    const files = [changed("archive/a.png", "renamed", "docs/a.png"), changed("docs/a.png", "added")];
    expect(sizeOf("![a](./a.png)", files)).toBe(0);
  });

  test("ノートの場所が分からなければ結ばない", () => {
    expect(sizeOf("![a](./a.png)", [changed("a.png", "modified")], null)).toBe(0);
  });

  test("根より上へ出るパスとホームのパスは結ばない", () => {
    const files = [changed("images/a.png", "modified")];
    expect(sizeOf("![a](../../images/a.png)", files, "x.md")).toBe(0);
    expect(sizeOf("![a](~/images/a.png)", files, "x.md")).toBe(0);
  });

  describe("/ 始まり", () => {
    const CONTEXT = {
      notePath: "site/src/content/docs/docs/recording.md",
      repoRoot: "/Users/me/git/kikigaki",
      homeDir: "/Users/me",
    };
    const rootedSize = (line: string, files: DiffFile[]) =>
      bindEmbedImages(blocksOf(line), files, CONTEXT).size;

    describe("サイトのURL", () => {
      /* kikigakiの実データ。`/kikigaki` はAstroの `base` で、実体は `site/public/` の下にある */
      test("公開ディレクトリからのパスでURLの末尾が一致すれば結ぶ", () => {
        const path = "/kikigaki/captures/screen-lane-wide.webp";
        const bindings = bindEmbedImages(
          blocksOf(`![広げた画面](${path})`),
          [changed("site/public/captures/screen-lane-wide.webp", "added")],
          CONTEXT,
        );
        expect(bindings.get(markdownKey(path))).toEqual({
          path: "site/public/captures/screen-lane-wide.webp",
          oldPath: null,
          status: "added",
        });
        expect(rootedSize("![a](/a.webp)", [changed("static/a.webp", "added")])).toBe(1);
      });

      test("公開ディレクトリの下に無いファイルとは結ばない", () => {
        expect(rootedSize("![a](/kikigaki/captures/a.webp)", [changed("docs/captures/a.webp", "added")])).toBe(0);
      });

      test("公開ディレクトリはいちばん外側の1つだけ", () => {
        const files = [changed("site/public/captures/static/a.webp", "added")];
        expect(rootedSize("![a](/kikigaki/a.webp)", files)).toBe(0);
        expect(rootedSize("![a](/kikigaki/captures/static/a.webp)", files)).toBe(1);
      });

      test("先頭がファイルシステムの名前でも、base の無い一致なら結ぶ", () => {
        expect(rootedSize("![a](/home/banner.webp)", [changed("site/public/home/banner.webp", "added")])).toBe(1);
      });

      test("base の有無で別々のファイルが当たれば結ばない", () => {
        expect(
          rootedSize("![a](/assets/a.webp)", [
            changed("site/public/assets/a.webp", "modified"),
            changed("site/public/a.webp", "modified"),
          ]),
        ).toBe(0);
        expect(
          rootedSize("![a](/kikigaki/captures/a.webp)", [
            changed("site/public/captures/a.webp", "modified"),
            changed("site/public/kikigaki/captures/a.webp", "modified"),
          ]),
        ).toBe(0);
      });

      test("base は無いか1セグメントだけ認める", () => {
        const files = [changed("site/public/captures/a.webp", "added")];
        expect(rootedSize("![a](/captures/a.webp)", files)).toBe(1);
        expect(rootedSize("![a](/a/b/captures/a.webp)", files)).toBe(0);
      });

      test("候補が2つあれば結ばない", () => {
        const files = [
          changed("site/public/captures/a.webp", "added"),
          changed("app/public/captures/a.webp", "added"),
        ];
        expect(rootedSize("![a](/kikigaki/captures/a.webp)", files)).toBe(0);
      });

      test("プロトコル相対のURLは結ばない", () => {
        const files = [changed("site/public/captures/a.webp", "added")];
        expect(rootedSize("![a](//cdn.example.com/captures/a.webp)", files)).toBe(0);
      });

      /* TSUZURA: 改名は旧い名前でも公開ディレクトリからのパスを引く(旧側の本文には旧名が書かれている) */
      test("改名は旧い名前の公開ディレクトリからのパスでも結ぶ", () => {
        const files = [changed("site/public/b.webp", "renamed", "site/public/a.webp")];
        expect(rootedSize("![a](/a.webp)", files)).toBe(1);
        expect(rootedSize("![a](/b.webp)", files)).toBe(1);
      });
    });

    describe("ファイルシステムのパス", () => {
      test("リポジトリの根の下なら、根からの相対で完全一致", () => {
        const files = [changed("docs/a.webp", "modified")];
        expect(rootedSize("![a](/Users/me/git/kikigaki/docs/a.webp)", files)).toBe(1);
        expect(rootedSize("![a](/Users/me/git/kikigaki/x/docs/a.webp)", files)).toBe(0);
      });

      test("ホームの下でリポジトリの外なら結ばない", () => {
        const files = [changed("site/public/captures/a.webp", "added")];
        expect(rootedSize("![a](/Users/me/Downloads/captures/a.webp)", files)).toBe(0);
      });

      test("ファイルシステムの最上位のディレクトリで始まるなら結ばない", () => {
        const files = [changed("site/public/captures/a.webp", "added")];
        expect(rootedSize("![a](/private/tmp/captures/a.webp)", files)).toBe(0);
        expect(rootedSize("![a](/tmp/captures/a.webp)", files)).toBe(0);
      });

      test(". と .. を畳んでから見分ける", () => {
        const files = [changed("docs/a.webp", "modified")];
        expect(rootedSize("![a](/Users/me/git/kikigaki/x/../docs/a.webp)", files)).toBe(1);
        expect(
          rootedSize("![a](/Users/me/git/kikigaki/../other/captures/a.webp)", [
            changed("site/public/captures/a.webp", "added"),
          ]),
        ).toBe(0);
      });
    });

    test("結んだ ![alt](path) を抱えるブロックは変更として数え直す", () => {
      const blocks = blocksOf("![a](/kikigaki/captures/a.webp)");
      const bindings = bindEmbedImages(blocks, [changed("site/public/captures/a.webp", "modified")], CONTEXT);
      expect(markEmbedChanges(blocks, bindings)[0].status).toBe("modified");
    });

    /*
     * TSUZURA: 2段目のレビュー(2周目)の表。見出し・画像・平文2行の同じ本文で、画像の行の印を
     * 写した元(parliament 23bdd6d)と比べた
     */
    test.each([
      ["/assets/a.webp", "public/assets/a.webp", "/work/site", "modified"],
      ["/assets/a.webp", "assets/a.webp", "/work/site", "equal"],
      ["/site/assets/a.webp", "app/static/assets/a.webp", "/work/site", "modified"],
      ["/repo/assets/a.webp", "assets/a.webp", "/repo", "modified"],
    ])("%s と変更ファイル %s(根 %s)は %s", (path, file, repoRoot, status) => {
      const text = `# 見出し\n\n![a](${path})\n\n平文1\n平文2\n`;
      const aligned = alignMarkdownDiff(text, text, undefined, {
        files: [changed(file, "modified")],
        oldPath: "docs/x.md",
        newPath: "docs/x.md",
        repoRoot,
        homeDir: "/Users/me",
      });
      if (aligned.limit !== undefined) throw new Error("上限に当たった");
      /* 見出しと平文は変わらない。画像の行だけが、結ばれたら変更になる */
      const changedBlocks = aligned.blocks.filter((block) => block.status !== "equal");
      expect(changedBlocks.map((block) => block.status)).toEqual(status === "equal" ? [] : [status]);
      expect(JSON.stringify(changedBlocks)).toContain(status === "equal" ? "" : path);
    });
  });

  test("左右それぞれのノートの場所で結ぶ", () => {
    const blocks = blocksOf("![a](./image.png)");
    const files = [
      changed("new/guide.md", "renamed", "old/guide.md"),
      changed("old/image.png", "modified"),
      changed("new/image.png", "modified"),
    ];
    const key = markdownKey("./image.png");
    expect(bindEmbedImages(blocks, files, { notePath: "old/guide.md" }).get(key)?.path).toBe(
      "old/image.png",
    );
    expect(bindEmbedImages(blocks, files, { notePath: "new/guide.md" }).get(key)?.path).toBe(
      "new/image.png",
    );
  });

  test("![[…]] と同じ字面でもキーが別になり、それぞれの決め方で結ぶ", () => {
    const bindings = bindEmbedImages(
      blocksOf("![[images/a.png]]\n\n![a](images/a.png)"),
      [changed("images/a.png", "modified"), changed("notes/images/a.png", "modified")],
      { notePath: "notes/x.md" },
    );
    expect(bindings.get("images/a.png")?.path).toBe("images/a.png");
    expect(bindings.get(markdownKey("images/a.png"))?.path).toBe("notes/images/a.png");
  });
});

describe("markEmbedChanges", () => {
  test("表内の画像の変更はその行だけを格上げし、既に別の行が変更済みでも拾う", () => {
    const before = "| 名前 | 絵 |\n| --- | --- |\n| A | ![[stand.webp]] |\n| B | なし |";
    const blocks = alignMarkdownBlocks(
      messageBlockEntries(before),
      messageBlockEntries(before.replace("B | なし", "B | あり")),
    ).blocks;
    const marked = markEmbedChanges(
      blocks,
      bindEmbedImages(blocks, [changed("stand.webp", "modified")]),
    );
    const table = marked[0];
    if (table.kind !== "table") throw new Error("table のはず");
    expect(table.header[0].status).toBe("equal");
    expect(table.rows.map((row) => row.status)).toEqual(["modified", "modified"]);
    const original = blocks[0];
    if (original.kind !== "table") throw new Error("table のはず");
    expect(original.rows[0].status).toBe("equal");
  });

  test("結ばれた埋め込みを抱えるequalのブロックをmodifiedにする", () => {
    const blocks = blocksOf("見出し\n\n![[radar-mimiko.svg]]");
    const bindings = bindEmbedImages(blocks, [changed("radar-mimiko.svg", "modified")]);
    const marked = markEmbedChanges(blocks, bindings);
    expect(marked.filter((block) => block.status === "modified")).toHaveLength(1);
    expect(blocks.every((block) => block.status === "equal")).toBe(true);
    expect(marked.at(-1)?.status).toBe("modified");
  });

  test("結ばれていなければ1つも触らない", () => {
    const blocks = blocksOf("![[radar-mimiko.svg]]");
    expect(markEmbedChanges(blocks, new Map())).toEqual(blocks);
  });

  test("added・removedはそのまま", () => {
    const blocks = alignMarkdownBlocks([], messageBlockEntries("![[radar-mimiko.svg]]")).blocks;
    const bindings = bindEmbedImages(blocks, [changed("radar-mimiko.svg", "modified")]);
    expect(markEmbedChanges(blocks, bindings).map((block) => block.status)).toEqual(
      blocks.map((block) => block.status),
    );
  });
});

/*
 * 計算量は、時間でなく読んだ回数で確かめる(2段目のレビュー(3周目)の5)。時間は `image-time.spec.ts`(`npm run test:time`)
 */

/** パスと旧パスを読んだ回数を数える一覧の1件 */
const countedFile = (path: string, reads: { count: number }): DiffFile => ({
  get path() {
    reads.count += 1;
    return path;
  },
  get oldPath() {
    reads.count += 1;
    return null;
  },
  status: "modified",
});

/* TSUZURA: 変更ファイルが多いコミットでも、一覧を1度索引にしてから引く(埋め込みごとに一覧を走査しない) */
test("埋め込みと変更ファイルが多くても、一覧の各件を定数回だけ読んで結ぶ", () => {
  const reads = { count: 0 };
  const files = Array.from({ length: 20_000 }, (_, i) => countedFile(`images/${i}/a${i}.webp`, reads));
  const text = Array.from({ length: 2_000 }, (_, i) => `![[a${i * 7}.webp]]`).join("\n\n");
  const bindings = bindEmbedImages(blocksOf(text), files);
  expect(bindings.size).toBe(2_000);
  // 索引を作るときに1件あたり数回、結んだ埋め込みごとに2回。埋め込みごとに一覧を見れば4,000万回になる
  expect(reads.count).toBeLessThanOrEqual(5 * files.length + 2 * bindings.size);
});

/*
 * TSUZURA: 深いフォルダのノートでも、相対パスを解くたびにノートのパスを分解しない。
 * 2段目のレビュー(2周目)の形: `d/` を450段重ねた下のノートで、別々の画像を50,000件
 */
test("深いフォルダのノートで相対パスの画像が多くても、ノートのパスを1回だけ分解する", () => {
  const notePath = `${"d/".repeat(450)}note.md`;
  let reads = 0;
  const context = {
    get notePath() {
      reads += 1;
      return notePath;
    },
  };
  const text = Array.from({ length: 50_000 }, (_, i) => `![](../i${i}.webp)`).join("\n");
  const files = [changed(`${"d/".repeat(449)}i7.webp`, "modified")];
  const bindings = bindEmbedImages(blocksOf(text), files, context);
  expect(bindings.get(JSON.stringify(["markdown", "../i7.webp"]))?.path).toBe(`${"d/".repeat(449)}i7.webp`);
  expect(bindings.size).toBe(1);
  // 有無を確かめる1回と、分解する1回
  expect(reads).toBe(2);
});

/*
 * 2段目のレビュー(3周目)の2: 同じ公開パスの候補が多くても、埋め込みごとに候補を全部見ない。
 * 2件以上の時点で1件に決まらないので、見るのは埋め込み1件につき高々2件
 */
test("同じ公開パスの候補が多くても、埋め込みごとに見る候補は2件まで", () => {
  const files = Array.from({ length: 8_000 }, (_, i) => changed(`p${i}/public/a.webp`, "modified"));
  const text = Array.from({ length: 4_000 }, (_, i) => `![](/site${i}/a.webp)`).join("\n\n");
  const site = { repoRoot: "/Users/me/git/kikigaki", homeDir: "/Users/me" };
  const before = servedCandidateVisits();
  const bindings = bindEmbedImages(blocksOf(text), files, site);
  expect(bindings.size).toBe(0);
  expect(servedCandidateVisits() - before).toBe(0);
  // 1件ずつなら両方を見て、同じファイルのときだけ結ぶ
  const one = [changed("site/public/b.webp", "renamed", "site/public/captures/b.webp")];
  const at = servedCandidateVisits();
  expect(bindEmbedImages(blocksOf("![](/captures/b.webp)"), one, site).size).toBe(1);
  expect(servedCandidateVisits() - at).toBe(2);
});

/*
 * 2段目のレビュー(4周目): Markdownの画像の行き先はURLなので、符号化を解いた名前で一覧と照らす
 * (写した元は復号せずに照らす)。Wikiリンクと一覧の名前は生の名前のまま
 */
describe("Markdownの画像は符号化を解いた名前で一覧と照らす", () => {
  const context = { notePath: "docs/n.md" };
  const bound = (line: string, files: DiffFile[]) => bindEmbedImages(blocksOf(line), files, context);

  test("`%20` は空白の名前に結び、画像の行を変更として数える", () => {
    const blocks = blocksOf("![](a%20b.webp)");
    const bindings = bindEmbedImages(blocks, [changed("docs/a b.webp", "modified")], context);
    expect([...bindings.values()].map((binding) => binding.path)).toEqual(["docs/a b.webp"]);
    expect(markEmbedChanges(blocks, bindings)[0].status).toBe("modified");
    expect([...bindings.keys()]).toEqual([embedKeyOf(tokenOf("![](a%20b.webp)"))]);
  });

  test("字の `%20` を含む名前には結ばない", () => {
    expect(bound("![](a%20b.webp)", [changed("docs/a%20b.webp", "modified")]).size).toBe(0);
    // 字の `%` は `%25` と書いた行き先だけが指す
    expect(bound("![](a%2520b.webp)", [changed("docs/a%20b.webp", "modified")]).size).toBe(1);
  });

  test("解くと区切りになる `%2F` は結ばず、キーも作らない", () => {
    expect(bound("![](a%2Fb.webp)", [changed("docs/a%2Fb.webp", "modified")]).size).toBe(0);
    expect(bound("![](a%2Fb.webp)", [changed("docs/a/b.webp", "modified")]).size).toBe(0);
    expect(embedKeyOf(tokenOf("![](a%2Fb.webp)"))).toBeNull();
  });

  test("`/` で始まる行き先も、解いた名前で見分けて照らす", () => {
    const roots = { repoRoot: "/Users/me/git/r", homeDir: "/Users/me" };
    const files = [changed("docs/a b.webp", "modified"), changed("site/public/c d.webp", "added")];
    const blocks = blocksOf("![](/Users/me/git/r/docs/a%20b.webp)\n\n![](/c%20d.webp)");
    const bindings = bindEmbedImages(blocks, files, { ...context, ...roots });
    expect([...bindings.values()].map((binding) => binding.path)).toEqual([
      "docs/a b.webp",
      "site/public/c d.webp",
    ]);
  });

  test("Wikiリンクは書かれた名前のまま照らす", () => {
    expect(bound("![[a%20b.webp]]", [changed("docs/a%20b.webp", "modified")]).size).toBe(1);
    expect(bound("![[a%20b.webp]]", [changed("docs/a b.webp", "modified")]).size).toBe(0);
  });
});
