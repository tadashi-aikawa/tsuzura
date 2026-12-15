import { expect, test } from "vitest";
import { bindEmbedImages, type DiffEmbedSides, type DiffFile } from "./diff-embed";
import {
  decodeWrittenPath,
  imagePlan,
  imageResolver,
  imageSource,
  MARKDOWN_DIFF_IMAGES,
} from "./image-source";
import cases from "./image-url-cases.json";
import { alignMarkdownBlocks } from "./markdown-diff";
import { type InlineToken, inlineTokens, messageBlockEntries } from "./message-tokens";
import { alignMarkdownDiff } from "./render-diff";

const blocksOf = (text: string) =>
  alignMarkdownBlocks(messageBlockEntries(text), messageBlockEntries(text)).blocks;

const BASE = "tsuzura-git-image://d7-0-new/docs/guide/readme.md";
const OLD_BASE = "tsuzura-git-image://d7-0-old/docs/old/readme.md";

/** 1つの画像の記法を読み、基準のURLに対するURLを返す */
const source = (markdown: string, base: string | null = BASE): string | null => {
  const token = inlineTokens(markdown).find(
    (t): t is Extract<InlineToken, { kind: "imageEmbed" }> => t.kind === "imageEmbed",
  );
  if (!token) throw new Error(`画像にならない: ${markdown}`);
  return imageSource(token, base ?? undefined);
};

test("フォルダを伴わない名前も画像として読み、Markdownのフォルダから解決する", () => {
  expect(source("![説明](logo.png)")).toBe("tsuzura-git-image://d7-0-new/docs/guide/logo.png");
  expect(source("![](./img/a.webp)")).toBe("tsuzura-git-image://d7-0-new/docs/guide/img/a.webp");
  expect(source("![](../a.svg)")).toBe("tsuzura-git-image://d7-0-new/docs/a.svg");
});

test("リンクの行き先はフォルダを伴わない名前を写した元のまま押せないリンクで読む", () => {
  expect(inlineTokens("[文](logo.png)")).toEqual([{ kind: "plainLink", text: "文", path: "logo.png" }]);
});

test("`/` で始まるパスは作業ツリーのルートから、ルートより上へは出ない", () => {
  // `/` で始まるパスは `?site` を付け、そのパスに無ければ末尾の一致でSwiftに引かせる
  expect(source("![](/assets/a.png)")).toBe("tsuzura-git-image://d7-0-new/assets/a.png?site");
  // 相対パスは付けない。Markdownプレビューと同じく、そのパスに無ければ読まない
  expect(source("![](../../../../a.png)")).toBe("tsuzura-git-image://d7-0-new/a.png");
});

/* 2段目のレビュー(2周目)の4: `/` 始まりは結ぶ側と同じ見分け方で読み、読み込み先は作業ツリーの中だけ */
test("`/` で始まるパスは、リポジトリの根・ホーム・ファイルシステムのパスを見分けて読む", () => {
  const roots = { repoRoot: "/Users/me/git/kikigaki", homeDir: "/Users/me" };
  const rooted = (markdown: string) => imageSource(embedOf(markdown), BASE, "new", null, roots);
  // リポジトリの根の下は、根からの相対で読む
  expect(rooted("![](/Users/me/git/kikigaki/docs/a.png)")).toBe("tsuzura-git-image://d7-0-new/docs/a.png?site");
  expect(rooted("![](/Users/me/git/kikigaki/x/../docs/a.png)")).toBe("tsuzura-git-image://d7-0-new/docs/a.png?site");
  // ホームの下でリポジトリの外と、根より上へ出るパスは読まない
  expect(rooted("![](/Users/me/Downloads/a.png)")).toBeNull();
  expect(rooted("![](/Users/me/git/kikigaki/../other/a.png)")).toBeNull();
  // ファイルシステムの最上位のディレクトリで始まるパスは、作業ツリーの外のファイルなので読まない
  expect(rooted("![](/tmp/a.png)")).toBeNull();
  expect(rooted("![](/private/tmp/a.png)")).toBeNull();
  // サイトのURLは、作業ツリーのルートからのパスとして読む(結ばれれば結び先から読む)
  expect(rooted("![](/assets/a.png)")).toBe("tsuzura-git-image://d7-0-new/assets/a.png?site");
  // サイトの `base` と公開フォルダを挟む形も、パスはそのまま渡し、引くのはSwift(`GitImageNames`)
  expect(rooted("![](/kikigaki/captures/earphones.webp)")).toBe(
    "tsuzura-git-image://d7-0-new/kikigaki/captures/earphones.webp?site",
  );
});

/*
 * 2段目のレビュー(2周目)の7: 同じ画像を何万回書いても、行き先は1回だけ解く。
 * 3周目の5: 時間でなく、行き先を解いた回数(基準のURLを読んだ回数)で確かめる。時間は `image-time.spec.ts`
 */
test("同じ画像が50,000件あっても、行き先を側ごとに1回だけ解いて使い回す", () => {
  const base = `tsuzura-git-image://d7-0-new/${"d/".repeat(450)}readme.md`;
  const text = Array.from({ length: 50_000 }, () => "![](../a.webp)").join("\n\n");
  const aligned = alignMarkdownDiff(text, text);
  if (aligned.limit !== undefined) throw new Error("上限に当たった");
  const reads = { old: 0, new: 0 };
  const bases = {
    get old() {
      reads.old += 1;
      return base;
    },
    get new() {
      reads.new += 1;
      return base;
    },
  };
  const resolve = imageResolver(bases, aligned.bindings);
  const allowed = imagePlan(aligned.blocks, resolve);
  const token = embedOf("![](../a.webp)");
  for (let i = 0; i < 50_000; i++) resolve(token, "new");
  expect([...allowed]).toEqual([`tsuzura-git-image://d7-0-new/${"d/".repeat(449)}a.webp`]);
  expect(reads).toEqual({ old: 1, new: 1 });
});

test("Wikiリンクの埋め込みは書かれたパスを添えて、ルートからも探させる", () => {
  expect(source("![[face.webp|24x24]]")).toBe(
    "tsuzura-git-image://d7-0-new/docs/guide/face.webp?wiki=face.webp",
  );
});

test("日本語のパスは符号化して渡す", () => {
  expect(source("![](画像.png)")).toBe(
    "tsuzura-git-image://d7-0-new/docs/guide/%E7%94%BB%E5%83%8F.png",
  );
});

test("リモート・ホーム・別のスキーム・基準の無い画像は読まない", () => {
  expect(source("![](https://example.com/a.png)")).toBeNull();
  expect(source("![](~/a.png)")).toBeNull();
  expect(source("![](logo.png)", null)).toBeNull();
});

const embedOf = (markdown: string) => {
  const token = inlineTokens(markdown).find(
    (t): t is Extract<InlineToken, { kind: "imageEmbed" }> => t.kind === "imageEmbed",
  );
  if (!token) throw new Error(`画像にならない: ${markdown}`);
  return token;
};

/* 2段目のレビューの4: Wikiリンクの短縮形も、一覧で一意に決まればその版のパスから読む */
test("変更ファイル一覧に結ばれた埋め込みは、結び先のパスをその版から読む", () => {
  const bound = (status: "added" | "deleted" | "renamed" | "modified", oldPath: string | null = null) => {
    const binding = { path: "shared/images/h/a.webp", oldPath, status };
    const sides: DiffEmbedSides = {
      old: new Map([["a.webp", binding]]),
      new: new Map([["a.webp", binding]]),
    };
    const token = embedOf("![[a.webp]]");
    return [imageSource(token, OLD_BASE, "old", sides), imageSource(token, BASE, "new", sides)];
  };
  expect(bound("modified")).toEqual([
    "tsuzura-git-image://d7-0-old/shared/images/h/a.webp",
    "tsuzura-git-image://d7-0-new/shared/images/h/a.webp",
  ]);
  // 追加の旧側と削除の新側は、その版に無いので読まない。改名の旧側は改名前のパスから読む。
  expect(bound("added")).toEqual([null, "tsuzura-git-image://d7-0-new/shared/images/h/a.webp"]);
  expect(bound("deleted")).toEqual(["tsuzura-git-image://d7-0-old/shared/images/h/a.webp", null]);
  expect(bound("renamed", "img/old a.webp")).toEqual([
    "tsuzura-git-image://d7-0-old/img/old%20a.webp",
    "tsuzura-git-image://d7-0-new/shared/images/h/a.webp",
  ]);
});

test("文書で読む画像は、描く前に本文の順で数えた64件まで", () => {
  const many = Array.from({ length: 100 }, (_, i) => `![](i${i}.png)`).join("\n\n");
  const aligned = alignMarkdownDiff(many, `${many}\n\n![](i0.png)\n`);
  if (aligned.limit !== undefined) throw new Error("上限に当たった");
  const allowed = imagePlan(aligned.blocks, imageResolver({ old: OLD_BASE, new: BASE }, null));
  expect(allowed.size).toBe(MARKDOWN_DIFF_IMAGES);
  // 行ごとに旧、新の順に数える。同じ版の同じURLは1件。
  expect([...allowed].slice(0, 4)).toEqual([
    "tsuzura-git-image://d7-0-old/docs/old/i0.png",
    "tsuzura-git-image://d7-0-new/docs/guide/i0.png",
    "tsuzura-git-image://d7-0-old/docs/old/i1.png",
    "tsuzura-git-image://d7-0-new/docs/guide/i1.png",
  ]);
  expect(allowed.has("tsuzura-git-image://d7-0-new/docs/guide/i31.png")).toBe(true);
  expect(allowed.has("tsuzura-git-image://d7-0-old/docs/old/i32.png")).toBe(false);
  // リモートと基準の無い版は数えない。
  const remote = alignMarkdownDiff("![](https://e.invalid/a.png)\n", "![](a.png)\n");
  if (remote.limit !== undefined) throw new Error("上限に当たった");
  expect([...imagePlan(remote.blocks, imageResolver({ new: BASE }, null))]).toEqual([
    "tsuzura-git-image://d7-0-new/docs/guide/a.png",
  ]);
});

test("空白・`:`・`\\` を含む行き先は画像の記法にしない", () => {
  for (const markdown of ["![](a b.png)", "![](c:a.png)", "![](a\\b.png)"]) {
    expect(inlineTokens(markdown).some((t) => t.kind === "imageEmbed")).toBe(false);
  }
});

/*
 * 2段目のレビュー(3周目)の1: 空白などを含む画像名を、Webで作ったURLからSwiftが元のバイト列へ戻せる。
 * 表は `image-url-cases.json` にあり、Swiftの `GitViewTests` が同じ表のURLを解釈して `candidates` に戻ることを確かめる。
 * 名前ごとに9件を作る。
 * - Wikiリンクのルートからのパス(生の名前)
 * - 変更ファイル一覧に結ばれたWikiリンク(一覧の生の名前)
 * - `/` で始まるMarkdownの画像(書かれたURL)。サイトのURLと、作業ツリーのルートの下
 * - 相対パスのMarkdownの画像(書かれたURL)
 * - 変更ファイル一覧に結ばれたMarkdownの画像。作業ツリーのルートの下と相対パス(4周目)
 * - 名前で引く画像。結ばれないWikiリンクの短縮形と、サイトの `base` を挟む `/` で始まる画像
 */
test("画像名をURLへ符号化する規則は、Swiftと共有する表のとおり", () => {
  // 表のNFDの名前が、保存や編集でNFCへ変わっていない
  expect(cases.names.filter((name) => name !== name.normalize("NFC"))).toEqual(["café.webp"]);
  const noteDir = "shared/projects";
  const imageDir = "shared/images/projects";
  const built = cases.names.flatMap((name) => {
    const path = `${imageDir}/${name}`;
    const escaped = encodeURIComponent(name);
    const roots = { repoRoot: "/Users/me/vault", homeDir: "/Users/me" };
    // 変更ファイル一覧の名前は生の名前。結ぶのも、写した元の照合を通した結果を使う
    const files: DiffFile[] = [{ path, oldPath: null, status: "modified" }];
    const context = { notePath: `${noteDir}/note.md`, ...roots };
    const make = (written: string, bind = false) => {
      const sides: DiffEmbedSides | null = bind
        ? { old: new Map(), new: bindEmbedImages(blocksOf(written), files, context) }
        : null;
      return {
        written,
        ...(sides ? { bound: [...sides.new.values()].map((binding) => binding.path) } : {}),
        url: imageSource(embedOf(written), cases.base, "new", sides, roots),
      };
    };
    return [
      { ...make(`![[${path}]]`), candidates: [`${noteDir}/${path}`, path] },
      { ...make(`![[${name}]]`, true), candidates: [path] },
      { ...make(`![](/${imageDir}/${escaped})`), candidates: [path] },
      { ...make(`![](/Users/me/vault/${imageDir}/${escaped})`), candidates: [path] },
      { ...make(`![](../images/projects/${escaped})`), candidates: [path] },
      // 4周目: Markdownの画像も、符号化を解いた名前で一覧と照らして結ぶ
      { ...make(`![](/Users/me/vault/${imageDir}/${escaped})`, true), candidates: [path] },
      { ...make(`![](../images/projects/${escaped})`, true), candidates: [path] },
      // 名前で引く。候補のパスに無く、Swiftが版のツリーから同じ名前のファイルを引いて `found` に決まる
      // - Wikiリンクの短縮形で、変更ファイル一覧に結ばれないもの
      { ...make(`![[${name}]]`), candidates: [`${noteDir}/${name}`, name], found: path },
      // - サイトの `base` と公開フォルダを挟む `/` で始まる画像。末尾の `projects/<名前>` が一致する
      { ...make(`![](/site/projects/${escaped})`), candidates: [`site/projects/${name}`], found: path },
    ];
  });
  expect(built).toEqual(cases.cases);
});

test("書かれたURLは、解ける符号化だけを解いて生の名前に戻す", () => {
  const url = (written: string) => source(written);
  // 符号化していない日本語・絵文字はそのまま、`%` に16進2桁が続かなければ字の `%`
  expect(url("![](画像.webp)")).toBe(url("![](%E7%94%BB%E5%83%8F.webp)"));
  expect(url("![](😀.webp)")).toBe(url("![](%F0%9F%98%80.webp)"));
  expect(url("![](100%.webp)")).toBe(url("![](100%25.webp)"));
  // UTF-8として解けない並びは字のまま
  expect(url("![](a%FF.webp)")).toBe("tsuzura-git-image://d7-0-new/docs/guide/a%25FF.webp");
  // 解くと区切りになる `%2F` は読まない
  expect(url("![](a%2Fb.webp)")).toBeNull();
  expect(decodeWrittenPath("a%20b/c%2Bd.webp")).toBe("a b/c+d.webp");
  // 問い合わせと断片は外す(いまの記法の解析は `?` を行き先に許さないが、規則として持つ)
  expect(decodeWrittenPath("a%23b.webp?v=1#top")).toBe("a#b.webp");
});
