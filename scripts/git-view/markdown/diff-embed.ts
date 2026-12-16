/**
 * 描画差分の本文に**埋め込まれた画像**(`![[radar-mimiko.svg]]` / `![alt](path)`)を、
 * **そのコミットの変更ファイル一覧**へ結び直す純関数。parliamentの `diff-embed.ts` を写したもの。
 *
 * ## なぜ要るのか
 *
 * 本文の字が1文字も変わっていなくても、**その行に出る画像は新旧で違う**ことがある。
 * 変更として数えないと、変わったのに印の無い行になり、変更の無い区間として畳まれる。
 *
 * ## 結ぶ相手は「そのコミットの変更ファイル一覧」だけ
 *
 * 結び先の候補は変更ファイル一覧に**在るものに限る**。一覧に無い画像は、書かれたパスから
 * 探す(`image-source.ts`)── そのコミットで変わっていない以上、どちらの版でも同じ画像になる。
 *
 * ここに居るのは**通信もDOMも持たない判断だけ**:
 *
 * 1. 本文のどの埋め込みが、一覧のどのファイルに結ばれるか(`bindEmbedImages`)
 * 2. 結ばれた埋め込みを抱えるブロックを、**変更として数え直す**(`markEmbedChanges`)
 *
 * TSUZURA: 写した元の、結び先から画像を取りに行く表(`embedRequests`・`embedFacesOf`)は持たない。
 * 画像はその版から読む URL で描き(`image-source.ts`)、Swiftのスキームのハンドラーが読む。
 */
import type { MarkdownDiffBlock, MarkedRun } from "./markdown-diff";
import type { InlineToken } from "./message-tokens";
import { isImageFile } from "./shared";

/** 変更ファイル一覧の1件(Coreの `GitDiffFile` のJSONのうち、結ぶのに使う所だけ) */
export type DiffFile = {
  path: string;
  oldPath?: string | null;
  status: "added" | "deleted" | "renamed" | "modified";
};

/**
 * 埋め込み1つの結び先。画面が読むのは**本文に書かれた字面(短縮形)ではなく、一覧に在るパスそのもの**。
 *
 * TSUZURA: 旧側の版は改名前のパスから読むので、`oldPath` も持つ
 */
export type DiffEmbedBinding = {
  path: string;
  oldPath: string | null;
  status: DiffFile["status"];
};

/** 本文に書かれたパス → 結び先。**キーは書かれた字面のまま**(描く側はそれしか持たない) */
export type DiffEmbedBindings = ReadonlyMap<string, DiffEmbedBinding>;

/** 新旧それぞれの結び先。旧側の本文は旧側のMarkdownの場所を基準に結ぶ */
export type DiffEmbedSides = { old: DiffEmbedBindings; new: DiffEmbedBindings };

/** その版に画像が在るか。追加の旧側と削除の新側には無い */
export const hasImageSide = (status: string, side: "old" | "new"): boolean =>
  side === "old" ? status !== "added" : status !== "deleted";

/**
 * 本文の埋め込みが**どの書き方で何を指しているか**。
 *
 * - `wiki` … `![[radar-mimiko.svg]]`。Vault相対(短縮形はbasename)
 * - `markdown` … `![alt](path)`。相対パスは**そのノートのディレクトリ基準**
 *
 * 2つは**同じ字面でも指す先の決め方が違う**ので、キーを分けて持つ。
 */
type EmbedRef = { key: string; form: "wiki" | "markdown"; path: string };

/** UTF-8として解ける `%XX` の並び。解けない並びと、`%` に16進2桁が続かない字は、字のまま残す(markdown-itの `normalizeLink` と同じ) */
const ESCAPED = /(?:%[0-9a-f]{2})+/gi;

/**
 * TSUZURA: Markdownに書かれたURLのパスを生の名前へ。`?` と `#` から後ろは問い合わせと断片なので外す。
 * 解くと区切りの `/` になる要素があれば `null`(結ばず読まない。ファイル名は `/` を含まない)
 */
export const decodeWrittenPath = (path: string): string | null => {
  const end = path.search(/[?#]/);
  const segments: string[] = [];
  for (const segment of (end < 0 ? path : path.slice(0, end)).split("/")) {
    const decoded = segment.replace(ESCAPED, (run) => {
      try {
        return decodeURIComponent(run);
      } catch {
        return run;
      }
    });
    if (decoded.includes("/")) return null;
    segments.push(decoded);
  }
  return segments.join("/");
};

/**
 * TSUZURA: 画像の記法が指すパス。**復号の入口はここだけ**で、一覧との照合・結びのキー・読み込み(`image-source.ts`)が
 * 同じ値を使う。
 *
 * - Wikiリンクは書かれた名前のまま(生の名前。`![[50%20off.webp]]` は `50%20off.webp` という名前)
 * - Markdownの画像の行き先はURLなので、符号化を解いた名前(`![](a%20b.webp)` は `a b.webp`)。
 *   解けない(`%2F` を含む)ものと空は `null`
 *
 * 写した元(parliament)は、Markdownの画像の行き先を復号せずに一覧と照らす
 */
export const embedTargetOf = (token: InlineToken): string | null => {
  if ((token.kind !== "imageEmbed" && token.kind !== "imageLink") || token.source !== "path") return null;
  if (token.scope === "vault") return token.path;
  return decodeWrittenPath(token.path) || null;
};

/**
 * 埋め込みトークンが指す先。結べないものは `null`。
 *
 * - `http(s)` の画像は差分と無関係
 * - `~/` 始まりは**ホームのファイル**で、リポジトリの中を指す書き方ではない
 */
const embedRefOf = (token: InlineToken): EmbedRef | null => {
  if (token.kind !== "imageEmbed") return null;
  const path = embedTargetOf(token);
  if (path === null) return null;
  if (token.scope === "vault") return { key: path, form: "wiki", path };
  if (token.path.startsWith("~")) return null;
  /*
   * `wiki` のキーは書かれた字面のまま。`markdown` はJSONで包む
   * ── 区切り文字で前置すると、その文字で始まるファイル名と潰れうる。
   * TSUZURA: `markdown` のキーと照合には、符号化を解いた名前を使う
   */
  return { key: JSON.stringify(["markdown", path]), form: "markdown", path };
};

/** 埋め込みトークンのキー。**描く側と結ぶ側が同じ関数で引く**(`DiffEmbedBindings` のキー) */
export const embedKeyOf = (token: InlineToken): string | null => embedRefOf(token)?.key ?? null;

const basename = (path: string): string => path.slice(path.lastIndexOf("/") + 1);

const runsEmbedRefs = (runs: readonly MarkedRun[]): EmbedRef[] =>
  runs.flatMap((run) => run.tokens.flatMap((token) => embedRefOf(token) ?? []));

const runsEmbedKeys = (runs: readonly MarkedRun[]): string[] =>
  runsEmbedRefs(runs).map((ref) => ref.key);

/** そのブロックが抱える埋め込み。**コンテナの種別ごとに行内トークンの居場所が違う** */
const blockEmbedRefs = (block: MarkdownDiffBlock): EmbedRef[] => {
  if (block.kind === "footnote") return block.blocks.flatMap(blockEmbedRefs);
  /* calloutは題の行と中身の両方を辿る。引用の子のコンテナも同じ走査へ渡す */
  if (block.kind === "callout")
    return [...runsEmbedRefs(block.title), ...block.blocks.flatMap(blockEmbedRefs)];
  if (block.kind === "quote" && block.blocks)
    return block.blocks.flatMap((child) => blockEmbedRefs(child as MarkdownDiffBlock));
  const runs =
    block.kind === "quote"
      ? (block.lines ?? []).flatMap((line) => line.runs)
      : block.kind === "table"
        ? [...block.header, ...block.rows].flatMap((row) => row.cells.flat())
        : /* コード・インラインSVG・mermaidは行内トークンを持たない(埋め込みの字面が入る余地が無い) */
          block.kind === "code" || block.kind === "svg" || block.kind === "mermaid"
          ? []
          : block.runs;
  return runsEmbedRefs(runs);
};

const blockEmbedKeys = (block: MarkdownDiffBlock): string[] =>
  blockEmbedRefs(block).map((ref) => ref.key);

/**
 * `.` と `..` を畳んだリポジトリ相対のパス。**根より上へ出たら `null`**
 * (リポジトリの外を指している ── 一覧のどれとも突き合わせない)。
 */
const normalizePath = (path: string): string | null => {
  const out: string[] = [];
  for (const segment of path.split("/")) {
    if (segment === "" || segment === ".") continue;
    if (segment === "..") {
      if (!out.length) return null;
      out.pop();
    } else out.push(segment);
  }
  return out.length ? out.join("/") : null;
};

/**
 * TSUZURA: ノートのディレクトリを基準に相対パスを解くもの。写した元は埋め込みごとに
 * `normalizePath(dirOf(notePath) + path)` でノートのパスを毎回分解するので、深いフォルダのノートで
 * 埋め込みが多いと、その深さを埋め込みの数だけ数える。ディレクトリの要素と、先頭から k 個の要素を
 * つないだ字を1回だけ作り、書かれたパスの要素だけを畳む。結果は写した元の式と同じ
 */
const relativeResolver = (notePath: string): ((path: string) => string | null) => {
  /* ノートのパス自体の `..` も写した元と同じく畳む(根より上へ出るなら、どの相対パスも解けない) */
  let segments: string[] | null = [];
  for (const segment of notePath.slice(0, notePath.lastIndexOf("/") + 1).split("/")) {
    if (segment === "" || segment === ".") continue;
    if (segment !== "..") segments.push(segment);
    else if (segments.length) segments.pop();
    else {
      segments = null;
      break;
    }
  }
  const prefixes: string[] = [""];
  for (const segment of segments ?? [])
    prefixes.push(prefixes.length === 1 ? segment : `${prefixes.at(-1)}/${segment}`);
  return (path) => {
    if (segments === null) return null;
    let up = 0;
    const rest: string[] = [];
    for (const segment of path.split("/")) {
      if (segment === "" || segment === ".") continue;
      if (segment === "..") {
        if (rest.length) rest.pop();
        else up += 1;
      } else rest.push(segment);
    }
    if (up > segments.length) return null;
    const head = prefixes[segments.length - up];
    const name = head && rest.length ? `${head}/${rest.join("/")}` : head || rest.join("/");
    return name || null;
  };
};

/** サイトのビルドがルートへそのまま配るディレクトリ(Astro・Vite・Next.jsは `public`、Hugo・Docusaurusは `static`) */
const PUBLIC_DIRS = new Set(["public", "static"]);

/**
 * そのファイルがサイトのURLとして配られるときの、ルートからのパス。公開ディレクトリの下に無ければ `null`。
 * `site/public/captures/a.webp` → `captures/a.webp`
 *
 * 公開ディレクトリは**いちばん外側の1つだけ**。その下の `public` / `static` は配られる側の
 * ただのディレクトリ名(`public/captures/static/a.webp` のURLは `/captures/static/a.webp`)
 */
const publicPathOf = (path: string | null): string | null => {
  if (path === null) return null;
  const segments = path.split("/");
  const at = segments.findIndex((segment) => PUBLIC_DIRS.has(segment));
  return at < 0 || at === segments.length - 1 ? null : segments.slice(at + 1).join("/");
};

/**
 * サイトの `base` に使われることがない、ファイルシステムの最上位のディレクトリ。
 * ここで始まる `/` 始まりのパスはサイトのURLではなくファイルのパスとして読む
 */
export const FILESYSTEM_ROOTS = new Set([
  "Applications",
  "Library",
  "System",
  "Users",
  "Volumes",
  "etc",
  "home",
  "mnt",
  "nix",
  "opt",
  "private",
  "root",
  "srv",
  "tmp",
  "usr",
  "var",
]);

/**
 * TSUZURA: 一覧を名前で引く索引。写した元は埋め込みごとに一覧全体を走査していたが、本文の埋め込みと
 * 一覧の件数はどちらも数千になりうるので、名前・basename・サイトのURLの表を1回作って引く。
 * 引ける組は走査と同じ。renameは**新旧どちらの名前でも**引ける(旧側の本文には旧名が書かれている)。
 * 同じファイルを新旧の名前で2度入れないよう、1つの名前の下では1件として数える
 */
type FileIndex = {
  byName: Map<string, DiffFile[]>;
  byBase: Map<string, DiffFile[]>;
  /** 公開ディレクトリから配られるときの、ルートからのパス(`publicPathOf`) */
  byServed: Map<string, DiffFile[]>;
};

const indexFiles = (files: readonly DiffFile[]): FileIndex => {
  const byName = new Map<string, DiffFile[]>();
  const byBase = new Map<string, DiffFile[]>();
  const byServed = new Map<string, DiffFile[]>();
  const put = (table: Map<string, DiffFile[]>, names: (string | null)[], file: DiffFile) => {
    for (const name of new Set(names)) {
      if (name === null) continue;
      const list = table.get(name);
      if (list) list.push(file);
      else table.set(name, [file]);
    }
  };
  for (const file of files) {
    const names = file.oldPath ? [file.path, file.oldPath] : [file.path];
    put(byName, names, file);
    put(byBase, names.map(basename), file);
    put(byServed, names.map(publicPathOf), file);
  }
  return { byName, byBase, byServed };
};

/** その名前で一覧に在るもの */
const namedAs = (index: FileIndex, name: string): readonly DiffFile[] =>
  index.byName.get(name) ?? [];

/** `![alt](path)` を結ぶときの、差分を見ている側の文脈 */
export type EmbedBindContext = {
  /** その側のノートのリポジトリ相対パス。相対パスの基準(renameなら側ごとに違う) */
  notePath?: string | null;
  /** 差分を開いたリポジトリの根(作業ツリーのルートの絶対パス) */
  repoRoot?: string | null;
  /** ホーム */
  homeDir?: string | null;
};

export const underDir = (path: string, dir: string | null | undefined): string | null => {
  if (!dir) return null;
  const prefix = `${dir.replace(/\/+$/, "")}/`;
  return path.startsWith(prefix) ? path.slice(prefix.length) : null;
};

/**
 * `/` 始まりのパスの読み方。写した元の `bindMarkdownPath` の見分け方を、結ぶ側と画像を読む側
 * (`image-source.ts`)で共有するために切り出した(TSUZURA)。`.` と `..` を畳んでから見分ける。
 *
 * - `repo` … リポジトリの根の下のファイル。`path` は根からの相対
 * - `outside` … ホームの下でリポジトリの外のファイル、または根より上へ出るパス
 * - `site` … サイトのURL。`path` は先頭の `/` を外したもの。`base` を推測してよいかを添える
 *   (先頭がファイルシステムの最上位のディレクトリなら推測しない)
 */
export type RootedPath =
  | { kind: "repo"; path: string }
  | { kind: "outside" }
  | { kind: "site"; path: string; guessBase: boolean };

export const rootedPathOf = (
  path: string,
  context: Pick<EmbedBindContext, "repoRoot" | "homeDir">,
): RootedPath => {
  const url = normalizePath(path);
  if (url === null) return { kind: "outside" };
  const inRepo = underDir(`/${url}`, context.repoRoot);
  if (inRepo !== null) return { kind: "repo", path: inRepo };
  if (underDir(`/${url}`, context.homeDir) !== null) return { kind: "outside" };
  return { kind: "site", path: url, guessBase: !FILESYSTEM_ROOTS.has(url.split("/")[0] ?? "") };
};

/**
 * `![alt](path)` の結び先。**1つに決まったときだけ**返す(2件以上なら、別の読み方へ進まずに諦める)。
 *
 * - **相対パスはノートのディレクトリ基準だけ**(CommonMarkの解決と同じ)。完全一致だけで、
 *   リポジトリの根基準や末尾一致へは広げない ── 当たらないのは「このコミットで変わった
 *   画像ではない」からで、**一覧に無いことを別の読み方を選ぶ根拠にしない**
 *   (広げると、変わっていない本来の画像の代わりに無関係な画像が出る)
 * - **`/` 始まりはファイルシステムの絶対パスか、サイトのURL**(`.` と `..` を畳んでから見分ける):
 *     - `//` 始まりはプロトコル相対のURL(リモート)なので結ばない
 *     - リポジトリの根の下なら、根からの相対で完全一致
 *     - それ以外でホームの下なら、**リポジトリの外のファイル**なので結ばない
 *     - 残りは**サイトのURL**として読む。**公開ディレクトリ(`public` / `static`)の下のファイルだけ**を
 *       候補にし、そこからのパスか、`base` を1セグメント足した形と一致するものを、合わせて1件のときだけ結ぶ
 *       (`/kikigaki/captures/a.webp` はAstroの `base` 付きURLで、実体は `site/public/captures/a.webp`)。
 *       ただし先頭がファイルシステムの最上位のディレクトリ(`/private` `/tmp` など)なら、
 *       `base` の推測はせずリポジトリの外のファイルとみなす
 *
 * TSUZURA: 一覧は索引から引く。`base` を1セグメント足した形(写した元の `servesUnderBase`)は、
 * URLの先頭の1要素を外したパスが公開ディレクトリからのパスと一致することと同じなので、それを引く
 */
const bindMarkdownPath = (
  path: string,
  candidates: FileIndex,
  context: EmbedBindContext,
  relative: ((path: string) => string | null) | null,
): DiffFile | null => {
  const only = (matched: readonly DiffFile[]) => (matched.length === 1 ? matched[0] : null);
  if (!path.startsWith("/")) {
    if (!relative) return null;
    const name = relative(path);
    return name === null ? null : only(namedAs(candidates, name));
  }
  if (path.startsWith("//")) return null;
  const rooted = rootedPathOf(path, context);
  if (rooted.kind === "outside") return null;
  if (rooted.kind === "repo") return only(namedAs(candidates, rooted.path));
  const url = rooted.path;
  const exact = candidates.byServed.get(url) ?? [];
  const first = url.indexOf("/");
  /* `base` を推測するのは、先頭がファイルシステムの名前でないときだけ */
  const underBase =
    rooted.guessBase && first >= 0 ? (candidates.byServed.get(url.slice(first + 1)) ?? []) : [];
  /*
   * 2つの読み方を**合わせて1件**のときだけ結ぶ。`base` の有無で別々のファイルが当たったら、
   * どちらを指すかは設定を読まないと決まらない。
   * TSUZURA: どちらかが2件以上なら、その時点で1件に決まらないので候補を見ない
   * (同じ公開パスの候補が多いと、埋め込みごとに全部を見る二乗になる)
   */
  if (exact.length > 1 || underBase.length > 1) return null;
  visits += exact.length + underBase.length;
  const [byUrl] = exact;
  const [byBase] = underBase;
  if (byUrl && byBase) return byUrl === byBase ? byUrl : null;
  return byUrl ?? byBase ?? null;
};

/** 公開ディレクトリから配られる候補を、結ぶときに見た数(テスト用)。埋め込み1件につき高々2件 */
let visits = 0;
export const servedCandidateVisits = (): number => visits;

/**
 * 本文の埋め込みを、そのコミットの変更ファイルへ結ぶ。
 *
 * - **短縮形**(`![[radar-mimiko.svg]]`。ディレクトリを伴わない)は**basename一致**、
 *   パスを伴う形は**パス一致**。書かれ方の違いをそのまま突き合わせの粒度にする
 * - renameでは**新旧どちらの名前でも結ぶ**。旧側の本文には旧名が書かれているので、
 *   新パスだけで突き合わせると**変更前の側だけ結べない**
 * - **1つに決まったときだけ結ぶ** ── `members/icon.webp` と `projects/icon.webp` が
 *   同じコミットで変わっていたら、`![[icon.webp]]` がどちらを指すかは本文からは決められない
 * - `![alt](path)` も結ぶ。相対パスの基準は側ごとに違う(ノートのrename)ので、
 *   **呼ぶ側が左右それぞれの文脈で呼ぶ**
 */
export const bindEmbedImages = (
  blocks: readonly MarkdownDiffBlock[],
  files: readonly DiffFile[],
  context: EmbedBindContext = {},
): DiffEmbedBindings => {
  const bindings = new Map<string, DiffEmbedBinding>();
  const refs = new Map(blocks.flatMap(blockEmbedRefs).map((ref) => [ref.key, ref]));
  if (!refs.size) return bindings;
  /* 一覧のうち**画像として出せるものだけ**。renameで拡張子が変わる場合は両方の名前を見る */
  const candidates = indexFiles(
    files.filter((file) => isImageFile(file.path) || isImageFile(file.oldPath ?? "")),
  );
  const relative = context.notePath ? relativeResolver(context.notePath) : null;
  for (const [key, ref] of refs) {
    let only: DiffFile | null;
    if (ref.form === "markdown") only = bindMarkdownPath(ref.path, candidates, context, relative);
    else {
      const matched = ref.path.includes("/")
        ? namedAs(candidates, ref.path)
        : (candidates.byBase.get(ref.path) ?? []);
      only = matched.length === 1 ? matched[0] : null;
    }
    if (only)
      bindings.set(key, { path: only.path, oldPath: only.oldPath ?? null, status: only.status });
  }
  return bindings;
};

/**
 * 結ばれた埋め込みを抱えるブロックを、**変更として数え直す**。
 *
 * 本文の字は1文字も変わっていないので整列は `equal` と答えるが、**その行に出る画像は新旧で違う**
 * ── 変更として数えないと、変わったのに印の無い行になり、変更の無い区間へ畳まれる。
 *
 * 上書きするのは `equal` だけ。`added` / `removed` / `modified` は既に自分の状態を
 * 持っているので、画像が変わったことを理由に**より強い印へ格上げしない**。
 * ただし `modified` な表の中でも `equal` の行は画像の変更があれば格上げする。
 *
 * **rename だけで中身が同じ画像も `modified` になる**(一覧に在れば結ぶ)──
 * 「変わっていないのに印が出る」ほうが、「変わったのに印が出ない」より害が小さい。
 */
export const markEmbedChanges = (
  blocks: readonly MarkdownDiffBlock[],
  bindings: DiffEmbedBindings,
): MarkdownDiffBlock[] => {
  if (!bindings.size) return [...blocks];
  return blocks.map((block) => {
    if (block.kind === "table") {
      // 移動とガターは表内の行を読む。ブロックだけを格上げすると画像の変更が素通りする。
      const markRows = (rows: typeof block.rows) =>
        rows.map((row) =>
          row.status === "equal" && runsEmbedKeys(row.cells.flat()).some((key) => bindings.has(key))
            ? { ...row, status: "modified" as const }
            : row,
        );
      const header = markRows(block.header);
      const rows = markRows(block.rows);
      return {
        ...block,
        header,
        rows,
        status:
          block.status === "equal" && [...header, ...rows].some((row) => row.status !== "equal")
            ? ("modified" as const)
            : block.status,
      };
    }
    return block.status === "equal" && blockEmbedKeys(block).some((key) => bindings.has(key))
      ? { ...block, status: "modified" as const }
      : block;
  });
};
