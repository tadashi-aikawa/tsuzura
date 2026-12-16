/*
 * TSUZURA: 描画差分の画像の行き先と、1つの文書で読む画像の数。写した元には無い。
 *
 * 画像はその版のものを表示する。左のフェイスは変更前、右は変更後の版から読む。
 * SwiftがそれぞれのMarkdownのパスを指すURL(`tsuzura-git-image://d<文書>-<世代>-<old|new>/<パス>`)を
 * 基準として渡し、ここで書かれたパスをそのURLに対して解決する。読むのはSwiftの
 * スキームのハンドラーで、ページは通信しない(CSPの `img-src` もこのスキームだけを通す)。
 *
 * - 変更ファイル一覧に結ばれた埋め込み(`diff-embed.ts`)は、結び先のパスをその版から読む。
 *   追加の旧側・削除の新側は版に無いので読まない。改名の旧側は改名前のパスから読む
 * - リモートの画像(`https://…`)は読まず、代替テキストで描く
 * - スキーム付き・`//` で始まる・`\` や制御文字を含むパスは読まない(Markdownプレビューと同じ)
 * - `~/` で始まるパスは作業ツリーの外を指すので読まない
 * - `/` で始まるパスは、結ぶ側と同じく写した元の見分け方で読む(`rootedPathOf`)。リポジトリの根の
 *   下なら根からの相対、ホームの下でリポジトリの外とファイルシステムのパスは読まない。サイトのURLは
 *   作業ツリーのルートからのパスとして読む。読み込み先は常に作業ツリーの中
 *   - `?site` を付け、そのパスに無ければ、末尾から一致する要素の多いファイルをその版から引かせる
 *     (Markdownプレビューと同じ。`/kikigaki/captures/a.webp` の実体が `site/public/captures/a.webp`)
 * - 結ばれないWikiリンクの埋め込みは書かれたパスを `?wiki=` で渡し、Markdownのフォルダに無ければ
 *   ルートからも探させる。それでも無ければ、末尾の名前でその版の同名のファイルを引かせる
 * - 相対パスのMarkdownの画像は、Markdownのフォルダからのパスだけを読む(プレビューと同じ)
 *
 * 同じ画像を何万回書いた本文でも、行き先は記法・側・基準ごとに1回だけ解く(`imageResolver`)。
 * 基準のURLはMarkdownのパスの深さだけ長く、解くたびに字を組むと、画像の数と深さの積になる。
 */
import type { ComputedRef, InjectionKey } from "vue";
import {
  type DiffEmbedSides,
  type EmbedBindContext,
  embedKeyOf,
  embedTargetOf,
  hasImageSide,
  rootedPathOf,
} from "./diff-embed";

export { decodeWrittenPath } from "./diff-embed";
import {
  keepsMark,
  keepsStatus,
  type DiffSide,
  type MarkdownDiffBlock,
  type MarkedRun,
} from "./markdown-diff";
import type { InlineToken } from "./message-tokens";

/** 版ごとの基準のURL。その版にMarkdownが無くても、Swiftはパスから作って渡す */
export type ImageBases = Partial<Record<DiffSide, string>>;

/** `/` 始まりのパスを見分けるための、作業ツリーのルートとホーム */
export type ImageRoots = Pick<EmbedBindContext, "repoRoot" | "homeDir">;

type ImageToken = Extract<InlineToken, { kind: "imageEmbed" | "imageLink" }>;

/** 画像を描くのに要るもの。読むURL(読まなければ `null`)を引く関数と、読んでよいURL(`imagePlan`) */
export type ImageContext = {
  resolve: (token: ImageToken, side: DiffSide) => string | null;
  allowed: ReadonlySet<string>;
};

export const imageContextKey: InjectionKey<ComputedRef<ImageContext | null>> = Symbol("image-context");

/**
 * 1つの文書で読む画像の数。新旧を合わせ、同じ版の同じURLは1件と数える。
 *
 * 1枚ごとにSwiftがGitか作業ツリーから読む(コミットの画像はGitを2回起動する)。
 * 本文の解析は1行に数千の画像を許すので、数を決めないと、1つの文書を開くだけで
 * 数千回Gitを起動しうる。文書の画像を並べて見比べる用途では、数十枚で足りる。
 * Swiftも同じ数で断る(`GitImageLoader`)。合計の大きさ(8 MiB)と同時に読む数(4)はSwiftが決める
 */
export const MARKDOWN_DIFF_IMAGES = 64;

const SCHEME = "tsuzura-git-image:";
const UNSAFE = /^[a-z][a-z\d+.-]*:|^\/\/|[\\\x00-\x1f\x7f]/i;

/*
 * URLの規則(Swiftの `GitImageRequest` と1組)。
 *
 * - パスはファイル名のUTF-8のバイトを、要素ごとに `encodeURIComponent` で符号化する。
 *   Swiftは `URLComponents.path` で符号化を解き、同じバイト列に戻す。空白は `%20`、`+` は `%2B`、
 *   `%` は `%25`、`#` は `%23`、`?` は `%3F` になる。NFDの名前は正規化せずにそのままのバイトで運ぶ
 * - Wikiリンクの書かれたパスは、問い合わせ `wiki=` に `encodeURIComponent` で入れる。
 *   `URLSearchParams` は空白を `+` にするが、Swiftの `queryItems` は `+` を空白へ戻さないので使わない
 *
 * 符号化する前の名前は2種類ある。
 * - **生の名前**: 変更ファイル一覧のパスと、Wikiリンクに書かれた名前。そのまま符号化する
 * - **書かれたURL**: Markdownの画像の行き先。CommonMarkではURLなので、`%20` などは符号化済みの字。
 *   先に符号化を解いて生の名前に戻してから符号化する(`%20` を `%2520` にしない)
 */
const encodeRaw = (path: string): string => path.split("/").map(encodeURIComponent).join("/");

/** ルートからの生のパスを、基準のURLの上のパスへ */
const rootURL = (path: string, base: string): string | null => {
  const url = URL.parse(`/${encodeRaw(path)}`, base);
  return url && url.protocol === SCHEME ? url.href : null;
};

/** 画像を読むURL。読まない画像は `null`(代替テキストで描く) */
export const imageSource = (
  token: ImageToken,
  base: string | undefined,
  side: DiffSide = "new",
  bindings: DiffEmbedSides | null = null,
  roots: ImageRoots = {},
): string | null => {
  if (!base || token.source !== "path") return null;
  const key = token.kind === "imageEmbed" ? embedKeyOf(token) : null;
  const bound = key === null ? undefined : bindings?.[side].get(key);
  if (bound) {
    if (!hasImageSide(bound.status, side)) return null;
    return rootURL(side === "old" ? (bound.oldPath ?? bound.path) : bound.path, base);
  }
  const written = token.path;
  if (!written.trim() || UNSAFE.test(written) || written.startsWith("~")) return null;
  const wiki = token.scope === "vault";
  // Wikiリンクの名前は生の名前、Markdownの画像の行き先は書かれたURLの符号化を解いた名前。結ぶ側と同じ入口で解く
  const path = embedTargetOf(token);
  if (path === null || !path.trim() || UNSAFE.test(path)) return null;
  if (path.startsWith("/") && !wiki) {
    const rooted = rootedPathOf(path, roots);
    if (rooted.kind === "outside") return null;
    // 先頭がファイルシステムの最上位のディレクトリなら、作業ツリーの外のファイルのパスとして読まない
    if (rooted.kind === "site" && !rooted.guessBase) return null;
    const url = rootURL(rooted.path, base);
    // そのパスに無ければ、末尾から一致する要素の多いファイルをSwiftが版のツリーから引く(`?site`)
    return url === null ? null : `${url}?site`;
  }
  const root = URL.parse(base);
  const url = URL.parse(encodeRaw(path), base);
  if (!root || !url || url.protocol !== SCHEME || url.host !== root.host) return null;
  url.hash = "";
  url.search = wiki ? `?wiki=${encodeURIComponent(path)}` : "";
  return url.href;
};

/**
 * 行き先を記法・側ごとに1回だけ解くもの。基準と結び先は文書ごとに決まるので、文書ごとに作る。
 * 結び先はキー(`embedKeyOf`)で引くので、キーが同じ記法は同じ行き先になる
 */
export const imageResolver = (
  bases: ImageBases,
  bindings: DiffEmbedSides | null,
  roots: ImageRoots = {},
): ((token: ImageToken, side: DiffSide) => string | null) => {
  const cache = new Map<string, string | null>();
  return (token, side) => {
    if (token.source !== "path") return null;
    const key = `${side}\u0000${token.kind}\u0000${token.scope}\u0000${token.path}`;
    const hit = cache.get(key);
    if (hit !== undefined || cache.has(key)) return hit ?? null;
    const url = imageSource(token, bases[side], side, bindings, roots);
    cache.set(key, url);
    return url;
  };
};

type EmbedToken = Extract<InlineToken, { kind: "imageEmbed" }>;

const runsImages = (runs: readonly MarkedRun[], side: DiffSide, out: EmbedToken[]): void => {
  for (const run of runs) {
    if (!keepsMark(run.mark, side)) continue;
    for (const token of run.tokens) if (token.kind === "imageEmbed") out.push(token);
  }
};

/** そのフェイスに出る埋め込みを、本文の順に集める(畳んだ区間も含める。開けば同じ画像を読む) */
const blockImages = (block: MarkdownDiffBlock, side: DiffSide, out: EmbedToken[]): void => {
  if (!keepsStatus(block.status, side)) return;
  switch (block.kind) {
    case "footnote":
      for (const child of block.blocks) blockImages(child, side, out);
      return;
    case "callout":
      runsImages(block.title, side, out);
      for (const child of block.blocks) blockImages(child, side, out);
      return;
    case "quote":
      if (block.blocks)
        for (const child of block.blocks) blockImages(child as MarkdownDiffBlock, side, out);
      else
        for (const line of block.lines)
          if (keepsStatus(line.status, side)) runsImages(line.runs, side, out);
      return;
    case "table":
      for (const row of [...block.header, ...block.rows])
        if (keepsStatus(row.status, side)) for (const cell of row.cells) runsImages(cell, side, out);
      return;
    case "code":
    case "svg":
    case "mermaid":
      return;
    default:
      runsImages(block.runs, side, out);
  }
};

/**
 * 読んでよい画像のURL。**描く前に**本文の順で数え、最初の `limit` 件だけを読む。
 * 残りは代替テキストで描く。新旧は行ごとに旧、新の順に数える(上から順に読める)
 */
export const imagePlan = (
  blocks: readonly MarkdownDiffBlock[],
  resolve: (token: ImageToken, side: DiffSide) => string | null,
  limit = MARKDOWN_DIFF_IMAGES,
): Set<string> => {
  const allowed = new Set<string>();
  for (const block of blocks) {
    for (const side of ["old", "new"] as const) {
      const tokens: EmbedToken[] = [];
      blockImages(block, side, tokens);
      for (const token of tokens) {
        const url = resolve(token, side);
        if (url === null || allowed.has(url)) continue;
        if (allowed.size >= limit) return allowed;
        allowed.add(url);
      }
    }
  }
  return allowed;
};
