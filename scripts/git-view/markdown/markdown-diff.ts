/**
 * Markdown描画差分の整列。**新旧の `MessageBlock[]` を並べ直す純関数**。
 *
 * 移植元は parliament の 23bdd6d93e6134d804b59e83720d1c36f6947d08 の
 * `packages/web/src/markdown-diff.ts`。図と投稿のコンテナのブロックは外した。
 *
 * ## 出す形
 *
 * **コンテナは `MessageBlock` のまま**(見出し・箇条書き・テーブル・コードの描き方を変えない)。
 * 足すのは2つだけ:
 *
 * 1. ブロックごとの `status`(`equal` / `added` / `removed` / `modified`)
 * 2. `modified` のブロックの中の**行内トークンに付いた `ins` / `del` の印**
 *
 * 行内は `MarkedRun`(同じ印が続くトークンのまとまり)で返す。`tokens` は素の
 * `InlineToken[]` なので、**既存の `MessageTokens` へそのまま渡せる** ── レンダラーを
 * 差分用にもう1本書かせないための形。
 *
 * ## 当てずっぽうを出さない
 *
 * `removed` と `added` を `modified` の対にするのは**類似度が閾値以上のときだけ**。
 * 別物同士を対にすると、行内が全消し+全追加の赤緑で埋まって「変わった1語」が読めなくなる
 * ── 対にできなければ削除行と追加行を別々に出すほうが正しい。
 */
// TSUZURA: jsdiff の `diffArrays` は計算量の予算つきの `boundedDiff` を通して呼ぶ(`diff-budget.ts`)。
import { boundedDiff, boundedSvgDiff, spendDiffWork } from "./diff-budget";
import { isListToken } from "./html-list";
import type {
  InlineToken,
  MessageBlock,
  MessageBlockEntry,
  QuoteBlock,
  QuoteChild,
  TableRow,
} from "./message-tokens";
import { mapBlockTokens } from "./message-tokens";

/** ブロック(と、テーブルの行・コードの行)の変わり方 */
export type BlockStatus = "equal" | "added" | "removed" | "modified";

/** `modified` を持たない側。対応付けが起きない単位で使う */
export type PlainStatus = "equal" | "added" | "removed";

/**
 * 行内の印。**`InlineToken` の `del`(`~~取り消し線~~`)とは別物**
 * ── あちらは原文に書かれた装飾で、こちらは差分としての消滅。
 */
export type InlineMark = "equal" | "ins" | "del";

/**
 * 同じ印が続くトークンのまとまり。`tokens` は**素の `InlineToken[]`** なので、
 * 描くときは `<ins>` / `<del>` で包んで既存の `MessageTokens` へ渡すだけでよい。
 */
export type MarkedRun = {
  mark: InlineMark;
  tokens: InlineToken[];
  /** TSUZURA: 字が同じでも装飾が違う equal 区間だけ、左に描く変更前のトークンを残す */
  before?: InlineToken[];
};

/** テーブルの1行。`cells` は列ごとの行内差分 */
export type DiffTableRow = { status: BlockStatus; cells: MarkedRun[][] };

/** 引用の1行 */
export type DiffQuoteLine = { status: BlockStatus; runs: MarkedRun[] };

export type DiffQuoteBlock = { status: BlockStatus; kind: "quote" } & (
  | { lines: DiffQuoteLine[]; blocks?: never }
  | { blocks: DiffQuoteChild[]; lines?: never }
);
type DiffQuoteChild =
  | { status: BlockStatus; kind: "line"; runs: MarkedRun[] }
  | DiffQuoteBlock
  | Extract<MarkdownDiffBlock, { kind: "callout" }>;

/**
 * コードフェンスの中の1行。**行内の語レベル差分は取らない**
 * ── コードはトークン化しない(`message-tokens.ts` の約束)ので、割る境界を持たない。
 * 変わった行は削除行と追加行の並びで出る(gitの差分と同じ読み方)。
 */
export type DiffCodeLine = {
  status: PlainStatus;
  text: string;
  /**
   * TSUZURA: 畳んだ変更の無い行のバー(`fold-code.ts`)。これを持つ行は本文を持たず、
   * `count` 行ぶんを1本のバーで名乗る。parliamentはコードブロックの中を畳まない
   */
  fold?: { key: string; count: number };
  /**
   * TSUZURA: 畳んだあとの行が、畳む前のコードブロックの何行目か。変わった行の名指し
   * (`innerRowKey`)を畳みの前後で同じにする。畳んでいない行の並びでは持たない(添字と同じ)
   */
  origin?: number;
};

/**
 * `modified` のとき、**コンテナが新旧で違っていたら旧側の値**。同じなら持たない。
 *
 * 1列(重ね書き)は新しい側のコンテナだけで描くので使わないが、**左右に並べると左は「変更前」を
 * 名乗るペイン**になる ── そこへ新しいコンテナを出すと、`## 内容` → `### 内容` が左右ともh3、
 * `- [ ]` → `- [x]` が左右ともチェック済みで出て、**存在しなかった版**を見せることになる。
 *
 * **箇条書きの `depth` は持たない**。あれは「その本文に現れたインデント幅の順位」で、`equal` のブロックは
 * 新旧どちらのペインでも新しい側の順位で出る ── 旧の順位を `modified` にだけ当てると、
 * 左のペインが自分の中で食い違う(レベルが揃わない)。
 */
export type BlockFace =
  | { kind: "heading"; level: number }
  /**
   * `depth` はHTMLのリストの項目(`html`)だけが持つ ── あちらの深さは入れ子そのもので、
   * 順位ではないので、旧の深さを左のペインへ戻しても食い違わない。
   */
  | { kind: "bullet"; marker: string; ordered?: true; checked?: boolean; depth?: number }
  /**
   * calloutのコンテナ。**種別と「題が書かれていたか」の2つ**が旧側の見た目を決める
   * ── `[!note]` → `[!warning]` で左のペインまで警告の色を出すと、**存在しなかった版**を見せる。
   *
   * 題そのものは `title` の `MarkedRun[]` が両側ぶんを抱えているので、ここには持たない。
   * 持つのは `titled` だけ ── 題が消えた callout では、左が題・右が種別名の縮退になる。
   */
  | { kind: "callout"; type: string; titled: boolean };

/**
 * 整列後のブロック。**`MessageBlock` と1対1で対応するコンテナ**に `status` が付いたもの。
 *
 * `modified` のときの `level` / `marker` / `depth` / `ordered` / `checked` は**新しい側の値**
 * ── 1本に重ねる以上、同じ行が2つの姿で出ると読み手が迷う。旧側のコンテナが違っていたときだけ、
 * 左右に並べるための `before` を添える(`BlockFace`)。
 */
export type MarkdownDiffBlock =
  | {
      status: BlockStatus;
      kind: "footnote";
      id: string;
      number: number;
      beforeNumber?: number;
      blocks: MarkdownDiffBlock[];
      rawChanged?: boolean;
    }
  | { status: BlockStatus; kind: "line"; runs: MarkedRun[] }
  | {
      status: BlockStatus;
      kind: "heading";
      level: number;
      before?: Extract<BlockFace, { kind: "heading" }>;
      runs: MarkedRun[];
    }
  | {
      status: BlockStatus;
      kind: "bullet";
      marker: string;
      depth: number;
      ordered?: true;
      checked?: boolean;
      before?: Extract<BlockFace, { kind: "bullet" }>;
      runs: MarkedRun[];
    }
  | DiffQuoteBlock
  | { status: BlockStatus; kind: "code"; lines: DiffCodeLine[] }
  /**
   * インラインSVG。**中は割らない** ── 変わったのは図で、行ではない。
   *
   * `before` は `modified` のときの**旧側の原文**。左のペインは「変更前」を名乗るので、
   * ここに新しい図を出すと**存在しなかった版**を見せることになる(`BlockFace` と同じ理由)。
   */
  | { status: BlockStatus; kind: "svg"; text: string; before?: string }
  /**
   * mermaidの図。**`svg` とまったく同じ扱い**(中は割らない・`before` に旧側の原文)。
   * 変わったのは図で、mermaidの行ではない ── 描く側だけがSVGを作る手順を持つ。
   */
  | { status: BlockStatus; kind: "mermaid"; text: string; before?: string }
  | { status: BlockStatus; kind: "table"; header: DiffTableRow[]; rows: DiffTableRow[] }
  /**
   * callout。**題は行内差分、中身はブロック単位の差分**(`MessageBlock` の入れ子が
   * `MarkdownDiffBlock` の入れ子になるだけで、コンテナも塗りの規則も外側と同じ1本)。
   *
   * **中の行は左右で揃わない**。片側にしか無い中身は反対のペインから落ちるので、
   * その下の行がぶんだけ上へ詰まる ── 引用(`DiffQuoteLine`)が既にそう振る舞っていて、
   * 揃えるためにコンテナをグリッドへ組み替えたのはテーブルだけ(`MarkdownDiffTable`)。
   * calloutの中身はコンテナが何種類も来るので、同じ手は使えない。
   */
  | {
      status: BlockStatus;
      kind: "callout";
      type: string;
      /** 題が書かれていたか。`false` なら描く側が種別名を薄く出す */
      titled: boolean;
      before?: Extract<BlockFace, { kind: "callout" }>;
      title: MarkedRun[];
      blocks: MarkdownDiffBlock[];
    };

/** 整列済みのテーブル。左右に並べるコンテナ(`MarkdownDiffTable`)が受け取る */
export type DiffTableBlock = Extract<MarkdownDiffBlock, { kind: "table" }>;

/** 整列済みのコードブロック。行を揃えるコンテナ(`MarkdownDiffCode`)が受け取る */
export type DiffCodeBlock = Extract<MarkdownDiffBlock, { kind: "code" }>;

/**
 * 整列した1行が**原文のどこに居たか**(行番号の列が読む)。
 *
 * **ブロックの中には入れない**。`projectBlock` は左右のペインごとにコンテナを組み直すので、
 * コンテナへ混ぜると**投影のたびに書き写す義務**が増え、書き写し漏れが片側の番号だけを
 * 静かに落とす ── 行番号はブロックの性質ではなく「整列した行の位置」なので、
 * 整列の添字(`MarkdownDiffRow.at`)で引く並びとして持つ。
 *
 * 片側にしか無い行は反対側が `null`(`added` の旧・`removed` の新)。
 * **0行目を作らない** ── 無いものに番号を与えると、ソースタブと突き合わせた人が
 * 存在しない行を探すことになる。
 */
export type BlockSpan = {
  /** 旧側の開始行(1始まり)。`added` は `null` */
  oldLine: number | null;
  /** 新側の開始行(1始まり)。`removed` は `null` */
  newLine: number | null;
  /** 旧側が原文で占めた行数。`added` は 0 */
  oldLines: number;
  /** 新側が原文で占めた行数。`removed` は 0 */
  newLines: number;
};

/**
 * 整列の結果。**ブロックと位置を同じ添字で並べる**(`spans[at]` が `blocks[at]` の位置)。
 *
 * 2本に分けるのは、位置を要るのが**畳みと行番号の列だけ**だから ── 本文のレンダラー
 * (`MarkdownDiffFace` / `MarkdownDiffTable`)は1つも読まない。
 */
export type MarkdownAlignment = { blocks: MarkdownDiffBlock[]; spans: BlockSpan[] };

/**
 * `removed` + `added` を `modified` の対にしてよい類似度の下限。
 *
 * **共通部分が半分以上**(`2 × 共通文字数 ÷ 新旧の文字数の和`)。半分を切る対は、
 * 行内差分を出しても全消し+全追加に近い見た目になるだけで、読む助けにならない。
 */
const SIMILARITY_THRESHOLD = 0.5;

/**
 * キーやセルを連ねるときの区切り。**本文に現れない制御文字**(US)を使う
 * ── 字面の区切り(`|` やタブ)にすると、本文にその文字が入った瞬間にキーが衝突する。
 * 文字そのものをソースへ書かないのは git collector の `GIT_LOG_FORMAT` と同じ作法。
 */
const UNIT = String.fromCharCode(0x1f);

/** ブロック全体の印。`equal` / `added` / `removed` のブロックはこの1色で塗る */
const markOf = (status: PlainStatus): InlineMark =>
  status === "added" ? "ins" : status === "removed" ? "del" : "equal";

/**
 * 語の境界。**日本語は空白で切れない**ので `Intl.Segmenter` を使う。
 *
 * jsdiff の `diffWords` にも `intlSegmenter` オプションがあるが、あちらは空白の扱いを
 * 後処理で寄せるため**出力の文字数が入力と1対1に対応しない** ── こちらはトークン列の
 * オフセットを辿って `InlineToken` を割るので、**足して元に戻ることが要る**。
 * だから語に切るところだけ自前でやり、差分そのものは jsdiff(`diffArrays`)に任せる。
 */
const segmenter = new Intl.Segmenter("ja", { granularity: "word" });

/** 文字列を語へ切る。**連結すると必ず元に戻る**(空白・記号も1語として残す) */
const words = (text: string): string[] => [...segmenter.segment(text)].map((part) => part.segment);

/** 行内トークンの可視テキスト。**装飾記号は元から入っていない**(`text` がそのまま画面の文字) */
const tokensText = (tokens: readonly InlineToken[]): string =>
  tokens.map((token) => token.text).join("");

const rowText = (row: TableRow): string => row.map(tokensText).join(UNIT);

/**
 * トークンが指す**行き先**。持ち方が種別ごとに違うので、ここで1つの文字列へ均す
 * (`anchorLink` の `anchor` も同じ扱い ── あれも「押した先」を決める値)。
 */
const tokenTarget = (token: InlineToken): string => {
  /*
   * HTMLのリストの印は**構造を行き先として名乗る**(深さと番号付きか)。字を持たないので、
   * 名乗らないと `<li>AB</li>` → `<li>A</li><li>B</li>` が可視テキストの一致で `equal` に落ち、
   * 左のペインに**存在しなかった版**(新しい側の項目の割り方)を出す。番号は描く側が数えるので入れない。
   */
  if (token.kind === "listItem")
    return `li${UNIT}${token.depth}${UNIT}${token.ordered ? "ol" : "ul"}`;
  if (token.kind === "listEnd") return "/list";
  const target =
    "href" in token
      ? token.href
      : "target" in token
        ? token.target
        : "file" in token
          ? token.file
          : "path" in token
            ? token.path
            : "anchor" in token
              ? token.anchor
              : "";
  return `${target}${"fragment" in token ? `#${token.fragment}` : ""}`;
};

/**
 * 寸法の有無も描画の違い。ブロック整列と行内の del / ins で同じキーを使う。
 *
 * TSUZURA: 画像の探索規則(`scope`)もキーに入れる。TSUZURAは画像をその版から読み、`![[logo.png]]` は
 * Markdownのフォルダとルート、`![](logo.png)` はMarkdownのフォルダだけを探す(`image-source.ts`)。
 * 同じパスでも書き方が変われば出る画像が変わりうるので、`equal` にして新しい側のトークンを
 * 旧側のフェイスでも使うと、旧側に存在しなかった探し方で読む
 */
const tokenSizeKey = (token: InlineToken): string =>
  token.kind === "imageEmbed"
    ? `${UNIT}${token.width ?? ""}${UNIT}${token.height ?? ""}${token.source === "path" ? `${UNIT}${token.scope}` : ""}`
    : "";

/**
 * トークン1つの**同一性**。字面(`text`)だけでなく**行き先**まで含める。
 *
 * これが無いと `[同じ表示](URL-A)` → `[同じ表示](URL-B)` や、`**重要**` → `重要` が
 * **可視テキストが同じという理由で「変わっていない」に落ちる** ── ここが見たいのは
 * ソースの差分ではなく**描画の意味の差分**で、リンク先と装飾は意味のうち。
 *
 * **リンクの装飾(`decor`)もキーに入れる**。`**[開く](https://a)**` → `[開く](https://a)` は
 * 種別も行き先も同じリンクなので、これが無いと**太字を外しただけの行が「変わっていない」へ落ちる**
 */
const tokenKey = (token: InlineToken): string => {
  const decor = "decor" in token ? (token.decor ?? "") : "";
  return `${token.kind}${UNIT}${token.text}${UNIT}${tokenTarget(token)}${UNIT}${decor}${tokenSizeKey(token)}`;
};

/**
 * トークンの**行き先と埋め込み寸法**を見るキー(`ins` / `del` を付けるかの判定用)。
 *
 * TSUZURA: 装飾だけの変更は1列で同じ字を2回出さずに強調するため、行き先とは分けて比べる。
 */
const targetKey = (token: InlineToken): string => {
  const to = tokenTarget(token);
  return to === "" ? "" : `${token.kind}${UNIT}${to}${tokenSizeKey(token)}`;
};

/**
 * トークン列のキー。**行き先の並びだけでなく、各行き先が覆う字の範囲**(先頭からの位置と丈)を持つ。
 *
 * 範囲を入れていなかった頃は、**リンクの境界が動いただけの変更が `equal` へ落ちていた**。
 * `[ab](A)[cd](B)` → `[a](A)[bcd](B)` は
 * 行き先の並びがどちらも `A,B` なので、並びだけを比べると**`b` の行き先が変わった事実が消える**。
 * `[表示](a.md)` → `表[示](a.md)`(1リンク → 地の文+同じリンク)も同じ形で落ちていた。
 *
 * 位置は**そのかたまりの先頭から**数える。`alignByText` が両側を同じ字数のかたまりへ割ってから
 * 渡すので、相対位置のままで左右を突き合わせられる。
 */
const targetsKey = (tokens: readonly InlineToken[]): string => {
  const keys: string[] = [];
  let at = 0;
  for (const token of tokens) {
    const key = targetKey(token);
    if (key !== "") keys.push(`${at}${UNIT}${token.text.length}${UNIT}${key}`);
    at += token.text.length;
  }
  return keys.join(UNIT);
};

const tokensKey = (tokens: readonly InlineToken[]): string => tokens.map(tokenKey).join(UNIT);

const rowKey = (row: TableRow): string => row.map(tokensKey).join(UNIT);

/** ブロックの可視テキスト。**類似度の分母**(キーではない ── キーは `blockKey`) */
const blockText = (block: MessageBlock): string => {
  switch (block.kind) {
    case "footnote":
      return block.blocks.map(blockText).join("\n");
    case "line":
    case "heading":
    case "bullet":
      return tokensText(block.tokens);
    case "quote":
      return block.blocks
        ? block.blocks.map(blockText).join("\n")
        : block.lines.map(tokensText).join("\n");
    case "code":
      return block.text;
    case "svg":
      // TSUZURA: 親の類似度では図を1文字と数える。原文を各階層で比較すると、
      // 図そのものの比較を制限しても、外側のcalloutで先に予算を使い切ってしまう。
      return "\uFFFC";
    /* mermaidは原文の近さで同じ図の描き直しかを判定する。 */
    case "mermaid":
      return block.text;
    case "table":
      return [...block.header, ...block.rows].map(rowText).join("\n");
    /*
     * calloutは**題と中身をまとめて1つの分母**にする。中身だけが書き換わったコンテナを
     * 対にできる(= 中をブロック単位で差分にできる)ようにするため ── 題だけを分母にすると、
     * 長い中身の1語を直しただけのコンテナが「別物」になって丸ごと削除+追加で出る。
     */
    case "callout":
      return [tokensText(block.title ?? []), ...block.blocks.map(blockText)].join("\n");
  }
};

/**
 * LCSで突き合わせるキー。**コンテナの種別と、字面に出る属性と、トークンの同一性**から作る。
 *
 * **箇条書きの `depth` はキーに入れない**。`messageBlocks` の `depth` は
 * 「その本文に現れたインデント幅を昇順に並べた順位」なので、**どこか1行に新しい幅が
 * 増えるだけで、無関係な行の `depth` まで一斉にずれる** ── キーに入れると、
 * 1行の追加でノート全体が `modified` に染まる。レベルの付け替えを見逃す代わりに、
 * 差分が読める側を採る。
 *
 * 逆に**リンク先・装飾はキーに入れる**(`tokenKey`)。見た目が同じでも行き先が違えば
 * それは変更で、**押した先が変わったことに気づけないほうが害が大きい**。
 *
 * 行内の `ins` / `del` は可視テキストの差から作るが、**行き先だけが変わったトークンは
 * `equalRuns` が丸ごと拾う**。TSUZURAでは装飾だけの変更もそこで区間に分ける。
 */
const blockKey = (block: MessageBlock): string => {
  const cached = blockKeys.get(block);
  if (cached !== undefined) return cached;
  const key = blockKeyOf(block);
  /*
   * TSUZURA: コンテナのキーを作る手間を予算へ入れる。子のキーは番号で並べ、ブロックごとに1回だけ作るので、
   * 合計は子の数に比例する。行や見出しのキーは写した元のとおり予算の外(トークンの数に比例し、1回だけ作る)
   */
  if (block.kind === "quote" || block.kind === "callout") spendDiffWork(key.length);
  blockKeys.set(block, key);
  return key;
};

/*
 * TSUZURA: 入れ子のコンテナのキーを、子のキーの番号で作る。
 *
 * 写した元は引用の木を配列にして `JSON.stringify` し、calloutは子のキーをつないでいた。どちらも
 * 子孫全体の字を毎段で作り直すので、32段の引用では1回の描画で延べ4.4億字のキーを作っていた。
 * ここでは子のキーを整列ごとの表で番号へ畳み、ブロックごとのキーも1回だけ作る(`blockKeys`)。
 * 番号は同じキーなら同じ番号なので、2つのコンテナのキーが等しいのは、写した元のキーが等しいときと同じ
 * (種別・属性・子の並びがすべて等しいとき)。出方は変わらない。
 *
 * 表とキーの控えは整列ごと(`alignMarkdownBlocks`)に作り直す。番号は表ごとに振るので、
 * 別の整列で作ったキーと混ぜない。
 */
let blockKeys = new WeakMap<MessageBlock, string>();
let keyIds = new Map<string, number>();
/** 入れ子の木のキーの頭。葉のキー(`line` などの種別名で始まる)と重ならない字 */
const TREE = String.fromCharCode(0x2);

/** TSUZURA: 整列のあとに残っているキーの番号の数。整列を終えたら、例外で抜けても0(テスト用) */
export const keyIdCount = (): number => keyIds.size;

const keyId = (key: string): number => {
  let id = keyIds.get(key);
  if (id === undefined) {
    id = keyIds.size;
    keyIds.set(key, id);
  }
  return id;
};

const blockKeyOf = (block: MessageBlock): string => {
  switch (block.kind) {
    case "footnote":
      return `footnote${UNIT}${block.id}${UNIT}${block.raw}`;
    case "line":
      return `line${UNIT}${tokensKey(block.tokens)}`;
    /*
     * **明示idもキーに入れる**(`## 見出し {#hoge}`)。表示からは消える字なので、
     * 入れないと `{#a}` → `{#b}` が「変わっていない」に落ちる ── 行内に色は出ないが、
     * 行が `modified` と出れば**ソースへ切り替えて確かめられる**(装飾・行き先と同じ扱い)。
     */
    case "heading":
      return `heading${UNIT}${block.level}${UNIT}${block.id ?? ""}${UNIT}${tokensKey(block.tokens)}`;
    /*
     * HTMLのリストの項目は逆で、**深さをキーに入れ、番号を外す**。深さは入れ子そのもの(順位ではない)で、
     * 階層を変えただけの差分を `equal` に落とすと、左のペインに新しい側の階層が出る。番号は項目の並びから
     * 振った値なので、`<ol>` の先頭に1つ足しただけで後ろの項目が全部変わって見えるのを避ける
     * (旧の番号は左のペインへ `before` で戻す ── `equalBlock`)。
     */
    case "bullet":
      if (block.html)
        return ["html-li", block.depth, block.ordered ? "1" : "", tokensKey(block.tokens)].join(
          UNIT,
        );
      return [
        "bullet",
        block.marker,
        block.ordered ? "1" : "",
        block.checked === undefined ? "" : String(block.checked),
        tokensKey(block.tokens),
      ].join(UNIT);
    case "quote":
      return block.blocks
        ? quoteTreeKey(block)
        : `quote${UNIT}${block.lines.map(tokensKey).join("\n")}`;
    case "code":
      return `code${UNIT}${block.text}`;
    /* 1文字でも違えば違う図。**原文をそのままキーにする**(図の同一性は原文でしか測れない) */
    case "svg":
      return `svg${UNIT}${block.text}`;
    /* 1文字でも違えば違う図。コンテナの種類ごとキーに入れる(同じ原文のコードと同じキーにしない) */
    case "mermaid":
      return `${block.kind}${UNIT}${block.text}`;
    case "table":
      return [
        "table",
        block.header.length,
        [...block.header, ...block.rows].map(rowKey).join("\n"),
      ].join(UNIT);
    /*
     * **種別と「題が書かれていたか」もキーに入れる**。`[!note]` → `[!warning]` は
     * 中身も題も1文字も動かないので、入れないと `equal` に落ちて**コンテナの色だけが黙って変わる**。
     * `titled` を入れるのは、題を消して種別名の縮退になったコンテナを同じ理由で拾うため。
     */
    /* TSUZURA: 子のキーは番号で並べる(`keyId`) */
    case "callout":
      return [
        "callout",
        block.type,
        block.title === undefined ? "" : "1",
        tokensKey(block.title ?? []),
        block.blocks.map((child) => keyId(childKey(child))).join(","),
      ].join(UNIT);
  }
};

/**
 * コンテナ(引用・callout)の中身のキー。HTMLのリストの項目は**番号も入れる**。
 *
 * 項目のキーから番号を外したのは、外側の整列で `<ol>` の先頭に足した項目だけを追加と出すため
 * (`blockKey`)。コンテナのキーにまで外したままだと、番号だけが変わった中身(2つの `<ol>` を
 * 1つにまとめたなど)でコンテナが `equal` に落ち、**中を整列し直さないまま新しい番号を左にも出す**。
 * 番号を入れれば、コンテナは `modified` になり、中身は `alignChildBlocks` で項目ごとに並べ直される。
 */
const childKey = (block: MessageBlock): string =>
  block.kind === "bullet" && block.html
    ? `${blockKey(block)}${UNIT}${block.marker}`
    : blockKey(block);

/**
 * 入れ子の引用の木のキー。子のキーを番号で並べて木の境界を保つ(子のキーを字のまま埋めると、
 * 深さごとに子孫全体の字を作り直す)。
 *
 * TSUZURA: 写した元は木を配列にして `JSON.stringify` していた。木の中のcalloutは、外のcallout
 * (`blockKey`)と違う形のキーを持つので、`TREE` の頭で分ける。
 */
const quoteTreeKey = (block: MessageBlock): string => {
  if (block.kind === "quote" && block.blocks)
    return `${TREE}quote${UNIT}${block.blocks.map((child) => keyId(treeChildKey(child))).join(",")}`;
  return childKey(block);
};

/** 木の中の子のキー。引用はその木のキー、calloutは木の中の形、それ以外はコンテナの中身のキー */
const treeChildKey = (block: MessageBlock): string => {
  if (block.kind !== "callout") return block.kind === "quote" && block.blocks ? blockKey(block) : childKey(block);
  const cached = treeCalloutKeys.get(block);
  if (cached !== undefined) return cached;
  const key = [
    `${TREE}callout`,
    block.type,
    block.title !== undefined ? "1" : "",
    tokensKey(block.title ?? []),
    block.blocks.map((child) => keyId(treeChildKey(child))).join(","),
  ].join(UNIT);
  spendDiffWork(key.length);
  treeCalloutKeys.set(block, key);
  return key;
};
let treeCalloutKeys = new WeakMap<MessageBlock, string>();

/** 平坦な引用も、入れ子との比較中だけ行ブロック列へ写す。再トークン化しない。 */
const quoteChildren = (block: QuoteBlock): QuoteChild[] =>
  block.blocks ?? block.lines.map((tokens) => ({ kind: "line", tokens }));

/**
 * 新旧の可視テキストの近さ(0〜1)。式は **`2 × 共通文字数 ÷ (旧の文字数 + 新の文字数)`**。
 *
 * **語ではなく文字で測る**。語で測ると `doing` → `done` のような1語の書き換えが
 * 「共通ゼロ」になり、短い行(テーブルのセル・箇条書きの1項目)がことごとく閾値を割る
 * ── そこは対にできて当然の変更で、削除+追加に落とすと1行の中の差が読めなくなる。
 * 共通部分の測り方だけの話なので、行内の `ins` / `del` は従来どおり語の境界で割る。
 *
 * 両方とも空なら1(同じ空行同士は対にしてよい)。片方だけ空なら0になる。
 *
 * TSUZURA: 編集距離が `(1 - 閾値) × 両方の文字数` を超えると閾値を割ることが決まるので、
 * そこで打ち切って0を返す(呼び出し側は閾値との比較にしか使わない)。長い段落どうしの計算を
 * 閾値の分だけで止めるため。
 */
const similarity = (left: string, right: string, svg = false): number => {
  if (!left && !right) return 1;
  const leftChars = [...left];
  const rightChars = [...right];
  const total = leftChars.length + rightChars.length;
  // TSUZURA: SVGだけは文書全体の上限より手前で打ち切り、対にせず両方の図を残す。
  const threshold = Math.floor((1 - SIMILARITY_THRESHOLD) * total);
  const changes = svg
    ? boundedSvgDiff(leftChars, rightChars, threshold)
    : boundedDiff(leftChars, rightChars, threshold);
  if (!changes) return 0;
  let common = 0;
  for (const change of changes) {
    if (!change.added && !change.removed) common += change.value.length;
  }
  return (2 * common) / (leftChars.length + rightChars.length);
};

/**
 * トークン列を可視テキストのオフセットで切り出す読み手。
 *
 * **割ってよいのは `text` トークンだけ**。`link` や `wikilink` を途中で切ると、
 * 行き先を持ったトークンが半分に割れて**押せる範囲が字面とずれる**ので、
 * 一部でも触れたら**丸ごと**そちらの印へ入れる。
 *
 * ## 触れたら丸ごと ── ただし `equal` には渡さない
 *
 * 素朴に「先に来た印へ丸ごと渡す」と、**変更の手前に一致部分があるトークンで印が消える**。
 * 例: `[foo old bar](url)` → `[foo new bar](url)` はリンク1つで、先頭の `foo ` が一致するため
 * リンク全体が `equal` へ吸われ、**`ins`/`del` が1つも出ない**。
 *
 * だから**変更に触れるトークン(`changed`)は `equal` の取り分にしない**。`equal` はその手前で
 * 止まり、続く `del` / `ins` がそのトークンを丸ごと取る。行が「消えた版」と「足した版」の
 * 2つで出るぶん字数は増えるが、**変わったことが見えないよりよい**。
 *
 * ## 帳尻
 *
 * `owed` は符号つきの貸し借り。**正なら先に食い過ぎた文字数**(次の `take` から差し引く)、
 * **負なら手前で止めて残した文字数**(次の `take` で余分に取る)。どちらも位置の会計は
 * 合い続けるので、トークンを1つも失わず、重複もしない。
 */
class TokenReader {
  private index = 0;
  private offset = 0;
  /** 正 = 先に食い過ぎた文字数 / 負 = 手前で止めて残した文字数 */
  private owed = 0;

  /** TSUZURA: 分割しないトークンを直前の変更へ渡した分だけ、一致区間の先頭を読み終えている */
  get ahead(): number {
    return Math.max(0, this.owed);
  }

  /**
   * @param changed 変更に触れるトークンの位置。**`equal` の取り分にしない**印
   */
  constructor(
    private readonly tokens: readonly InlineToken[],
    private readonly changed: ReadonlySet<number> = new Set(),
  ) {}

  take(count: number, mark: InlineMark): InlineToken[] {
    let need = count - this.owed;
    this.owed = 0;
    if (need <= 0) {
      this.owed = -need;
      return [];
    }
    const taken: InlineToken[] = [];
    while (need > 0 && this.index < this.tokens.length) {
      const token = this.tokens[this.index];
      const splittable = token.kind === "text";
      /* 変更に触れる分割禁止トークンは、手前で止めて次の `del` / `ins` へ渡す */
      if (!splittable && mark === "equal" && this.changed.has(this.index)) break;
      const rest = token.text.length - this.offset;
      if (rest <= 0) {
        /* 可視テキストを持たないトークン。**捨てずに**この印へ入れて先へ進む */
        taken.push(token);
        this.index += 1;
        this.offset = 0;
        continue;
      }
      if (splittable) {
        const size = Math.min(need, rest);
        taken.push({ kind: "text", text: token.text.slice(this.offset, this.offset + size) });
        this.offset += size;
        need -= size;
        if (this.offset >= token.text.length) {
          this.index += 1;
          this.offset = 0;
        }
        continue;
      }
      taken.push(token);
      need -= rest;
      this.index += 1;
      this.offset = 0;
    }
    this.owed = -need;
    return taken;
  }

  /**
   * 読み残し。可視テキストを読み終えた後に残るのは**字を持たないトークン**だけ
   * `take` は字数で止まるので、ここで拾わないと落ちる。
   */
  rest(): InlineToken[] {
    return this.offset === 0 ? this.tokens.slice(this.index) : [];
  }
}

/**
 * 変更(`added` / `removed`)に触れるトークンの位置。**分割禁止トークンの印を守る**ために使う。
 *
 * `ranges` はその側の可視テキスト上の変更区間。トークンの占める区間と1文字でも重なれば
 * 「触れている」と数える。
 *
 * TSUZURA: 写した元はトークンごとに `ranges.some()` を先頭から回し、トークン数×変更区間数の手間だった。
 * 変更区間は語の差分を前から積んだもので、位置の順に並び重ならない。トークンも位置の順に来るので、
 * 今のトークンより前で終わった区間を読み飛ばし、残りの先頭の区間だけを見る。後ろの区間は始まりが
 * もっと後ろなので、先頭の区間が届かなければどれも届かない。歩みはトークン数+区間数で、予算へ入れる。
 */
export const changedTokens = (
  tokens: readonly InlineToken[],
  ranges: readonly (readonly [number, number])[],
): Set<number> => {
  spendDiffWork(tokens.length + ranges.length);
  const changed = new Set<number>();
  let at = 0;
  let next = 0;
  tokens.forEach((token, index) => {
    const end = at + token.text.length;
    while (next < ranges.length && ranges[next][1] <= at) next += 1;
    if (next < ranges.length && ranges[next][0] < end && at < ranges[next][1]) changed.add(index);
    at = end;
  });
  return changed;
};

/** 空の run を捨て、隣り合う同じ印をまとめる(描くときに無意味な入れ子を作らせない) */
const mergeRuns = (runs: readonly MarkedRun[]): MarkedRun[] => {
  const merged: MarkedRun[] = [];
  for (const run of runs) {
    if (run.tokens.length === 0) continue;
    const last = merged.at(-1);
    /* TSUZURA: 引数へ展開しない。1つの run のトークンは本文の長さに比例し、引数の数の上限で落ちる */
    // TSUZURA: 装飾が変わった区間と前後の地の文は、どちらも equal だが強調の範囲が違う。
    if (last && last.mark === run.mark && !!last.before === !!run.before) {
      if (last.before && run.before) for (const token of run.before) last.before.push(token);
      for (const token of run.tokens) last.tokens.push(token);
    } else {
      const copy: MarkedRun = { mark: run.mark, tokens: [...run.tokens] };
      if (run.before) copy.before = [...run.before];
      merged.push(copy);
    }
  }
  return merged;
};

/** 印を1つだけ付けた run 列(`equal` / `added` / `removed` のブロックで使う) */
const plainRuns = (tokens: readonly InlineToken[], mark: InlineMark): MarkedRun[] =>
  mergeRuns([{ mark, tokens: [...tokens] }]);

/**
 * TSUZURA: 同じ本文を新旧どちらかの装飾が切り替わるたびに区切る。
 * 「**中央口**で赤い傘」→「中央口で**赤い傘**」では中央の「で」に色を付けない。
 * 行き先と範囲は比較済みなので、リンクは途中で切れない。
 */
const formattingRuns = (old: InlineToken[], fresh: InlineToken[]): MarkedRun[] => {
  const runs: MarkedRun[] = [];
  let oldIndex = 0, newIndex = 0;
  let oldOffset = 0, newOffset = 0;
  let left: InlineToken[] = [], right: InlineToken[] = [];
  while (oldIndex < old.length && newIndex < fresh.length) {
    const a = old[oldIndex];
    const b = fresh[newIndex];
    // <br> は字数に入らない。隣の字の装飾とは別に比較し、改行をまたいで強調しない。
    if (!a.text || !b.text) {
      if (left.length || right.length) {
        // 反対側のコードが改行をまたいでいる。改行もこの区間に残す。
        if (!a.text) left.push(a);
        if (!b.text) right.push(b);
      } else if (!a.text && !b.text && tokenKey(a) === tokenKey(b)) {
        runs.push({ mark: "equal", tokens: [b] });
      } else {
        if (!a.text) runs.push({ mark: "del", tokens: [a] });
        if (!b.text) runs.push({ mark: "ins", tokens: [b] });
      }
      if (!a.text) oldIndex++;
      if (!b.text) newIndex++;
      continue;
    }
    const size = Math.min(a.text.length - oldOffset, b.text.length - newOffset);
    // コードの途中で印を切り替えると枠が割れる。両側ともコードの外に出るまで1区間にまとめる。
    if (a.kind === "code") {
      if (!oldOffset) left.push(a);
    } else left.push(size === a.text.length ? a : { ...a, text: a.text.slice(oldOffset, oldOffset + size) });
    if (b.kind === "code") {
      if (!newOffset) right.push(b);
    } else right.push(size === b.text.length ? b : { ...b, text: b.text.slice(newOffset, newOffset + size) });
    oldOffset += size;
    newOffset += size;
    if (oldOffset === a.text.length) { oldIndex++; oldOffset = 0; }
    if (newOffset === b.text.length) { newIndex++; newOffset = 0; }
    if ((a.kind === "code" && oldOffset) || (b.kind === "code" && newOffset)) continue;
    const run: MarkedRun = { mark: "equal", tokens: right };
    if (tokensKey(left) !== tokensKey(right)) run.before = left;
    runs.push(run);
    left = [];
    right = [];
  }
  if (oldIndex < old.length) runs.push({ mark: "del", tokens: old.slice(oldIndex) });
  if (newIndex < fresh.length) runs.push({ mark: "ins", tokens: fresh.slice(newIndex) });
  return runs;
};

/**
 * 可視テキストが同じ新旧を、**両側の区切りが揃う最小のかたまり**へ割る。
 *
 * 片側が1つのリンクで、もう片側が地の文+リンクに割れていることがある
 * (`[表示](a.md)` → `表[示](a.md)`)ので、**トークンの数では対応が取れない**
 * ── 文字数が揃った位置だけを区切りにすれば、両側が同じ字を抱えたかたまりで並ぶ。
 */
const alignByText = (
  oldTokens: readonly InlineToken[],
  newTokens: readonly InlineToken[],
): { old: InlineToken[]; new: InlineToken[] }[] => {
  const groups: { old: InlineToken[]; new: InlineToken[] }[] = [];
  let oldAt = 0;
  let newAt = 0;
  let oldLen = 0;
  let newLen = 0;
  let olds: InlineToken[] = [];
  let news: InlineToken[] = [];
  while (oldAt < oldTokens.length || newAt < newTokens.length) {
    if (oldAt < oldTokens.length && (oldLen <= newLen || newAt >= newTokens.length)) {
      const token = oldTokens[oldAt];
      olds.push(token);
      oldLen += token.text.length;
      oldAt += 1;
    } else {
      const token = newTokens[newAt];
      news.push(token);
      newLen += token.text.length;
      newAt += 1;
    }
    if (oldLen === newLen && olds.length > 0 && news.length > 0) {
      groups.push({ old: olds, new: news });
      olds = [];
      news = [];
    }
  }
  if (olds.length > 0 || news.length > 0) groups.push({ old: olds, new: news });
  return groups;
};

/**
 * 一致した区間の新旧を突き合わせ、**行き先だけが変わったトークンを丸ごと `del` + `ins`** にする。
 * 行き先の文字列は出さない ── 見たければソースへ切り替える。
 *
 * ここが無いと `[表示](A)` → `[表示](B)` は、行が `modified` と出るのに
 * **行内のどこにも色が出ない**(可視テキストが同じなので語の差分に境界が無い)。
 * 「押した先が変わったことに気づけない」は `tokenKey` が行き先をキーに入れているのと同じ理由で害が大きい。
 *
 * **両側を出す**(片側を `ins` だけにしない)。左右に並べたときは
 * 左が旧・右が新のペインなので、片側だけにすると**変わったトークンが反対のペインから消える**。
 * 1列では同じ字が赤と緑で2度出るが、それは通常の語の差分と同じ見え方。
 */
const equalRuns = (
  oldTokens: readonly InlineToken[],
  newTokens: readonly InlineToken[],
): MarkedRun[] =>
  alignByText(oldTokens, newTokens).flatMap((group): MarkedRun[] => {
    // TSUZURA: 分割できないトークンが境界をまたいだときも、片側だけの字を反対側へ複製しない。
    if (targetsKey(group.old) !== targetsKey(group.new) || tokensText(group.old) !== tokensText(group.new))
      return [
        { mark: "del", tokens: group.old },
        { mark: "ins", tokens: group.new },
      ];
    if (tokensKey(group.old) === tokensKey(group.new)) return [{ mark: "equal", tokens: group.new }];
    return formattingRuns(group.old, group.new);
  });

/**
 * 行内の語レベル差分。**新旧を1本の流れに畳む**(消えた語と足された語が同じ行に並ぶ)。
 *
 * TSUZURA: 一致した部分は1列では新しい側だけを出し、左右では各版の装飾を使う。
 */
export const inlineRuns = (
  oldTokens: readonly InlineToken[],
  newTokens: readonly InlineToken[],
): MarkedRun[] =>
  oldTokens.some(isListToken) || newTokens.some(isListToken)
    ? listRuns(oldTokens, newTokens)
    : textRuns(oldTokens, newTokens);

/** HTMLのリストの印で割った1区間。`head` は区間を始めた印(先頭の区間だけ `null`) */
type ListPart = { head: InlineToken | null; body: InlineToken[] };

const listParts = (tokens: readonly InlineToken[]): ListPart[] => {
  const parts: ListPart[] = [{ head: null, body: [] }];
  for (const token of tokens) {
    if (isListToken(token)) parts.push({ head: token, body: [] });
    else parts[parts.length - 1]?.body.push(token);
  }
  return parts;
};

const partTokens = (part: ListPart): InlineToken[] =>
  part.head ? [part.head].concat(part.body) : part.body;

/**
 * 項目の整列で考える編集距離の上限。超えたら対応づけを諦め、**旧を丸ごと削除・新を丸ごと追加**として出す
 * (変わったものは変わったと出る)。
 *
 * 項目の差分(jsdiffのMyers)の手間は「項目数 × 編集距離」で増える。`<li>` が4,000ある1行のリストの
 * `<ol>` を `<ul>` へ変えるだけで全項目のキーが変わり、上限なしでは描画が約4秒止まる。
 */
const LIST_EDIT_LIMIT = 500;

/**
 * HTMLのリストを含む行内の差分。**印を整列の目印にして、項目ごとに比べる**。
 *
 * 1. 区間(印 + 中身)を丸ごとのキーで整列する
 * 2. 変わった区間の並びの中で、**印の構造**(深さ・`ul` / `ol`・区切り)が同じものを対にし、
 *    中身だけを語の差分(`textRuns`)にかける。対にならなかった区間は印ごと `del` / `ins`
 *
 * 語の差分を行全体で取ってから印を字数で配り直す形にしない ── 印は字を持たないので、
 * `<li>suffix</li>` の頭に字を足しただけで印が足した側へ取り込まれ、**記号が二重に出て
 * 変えていない語まで消えて足されたように見える**。
 */
const listRuns = (
  oldTokens: readonly InlineToken[],
  newTokens: readonly InlineToken[],
): MarkedRun[] => {
  const olds = listParts(oldTokens);
  const news = listParts(newTokens);
  const headKey = (part: ListPart): string => (part.head ? tokenKey(part.head) : "");
  const partKey = (part: ListPart): string => `${headKey(part)}\n${tokensKey(part.body)}`;
  const runs: MarkedRun[] = [];
  /** 変わった区間の並び。**次の一致の手前で**印の構造で対にする(消えた・足したの順序に頼らない) */
  let removed: ListPart[] = [];
  let added: ListPart[] = [];
  const flush = (): void => {
    let oldAt = 0;
    let newAt = 0;
    const heads = boundedDiff(removed.map(headKey), added.map(headKey), LIST_EDIT_LIMIT);
    if (!heads) {
      for (const part of removed) runs.push({ mark: "del", tokens: partTokens(part) });
      for (const part of added) runs.push({ mark: "ins", tokens: partTokens(part) });
      removed = [];
      added = [];
      return;
    }
    for (const change of heads) {
      const count = change.count ?? change.value.length;
      for (let step = 0; step < count; step += 1) {
        if (change.removed) {
          runs.push({ mark: "del", tokens: partTokens(removed[oldAt]) });
          oldAt += 1;
        } else if (change.added) {
          runs.push({ mark: "ins", tokens: partTokens(added[newAt]) });
          newAt += 1;
        } else {
          const before = removed[oldAt];
          const after = added[newAt];
          if (after.head) runs.push({ mark: "equal", tokens: [after.head] });
          for (const run of textRuns(before.body, after.body)) runs.push(run);
          oldAt += 1;
          newAt += 1;
        }
      }
    }
    removed = [];
    added = [];
  };
  const parts = boundedDiff(olds.map(partKey), news.map(partKey), LIST_EDIT_LIMIT);
  if (!parts)
    return mergeRuns(
      [
        { mark: "del" as const, tokens: [...oldTokens] },
        { mark: "ins" as const, tokens: [...newTokens] },
      ].filter((run) => run.tokens.length > 0),
    );
  let oldAt = 0;
  let newAt = 0;
  for (const change of parts) {
    const count = change.count ?? change.value.length;
    if (change.removed) {
      /* 展開(`push(...)`)しない。項目が数万あると引数の数の上限で落ちる */
      removed = removed.concat(olds.slice(oldAt, oldAt + count));
      oldAt += count;
      continue;
    }
    if (change.added) {
      added = added.concat(news.slice(newAt, newAt + count));
      newAt += count;
      continue;
    }
    flush();
    for (const part of news.slice(newAt, newAt + count))
      runs.push({ mark: "equal", tokens: partTokens(part) });
    oldAt += count;
    newAt += count;
  }
  flush();
  return mergeRuns(runs.filter((run) => run.tokens.length > 0));
};

/** 行内の語の差分。HTMLのリストの印を含まないトークン列だけが来る(`inlineRuns`) */
const textRuns = (
  oldTokens: readonly InlineToken[],
  newTokens: readonly InlineToken[],
): MarkedRun[] => {
  const changes = boundedDiff(words(tokensText(oldTokens)), words(tokensText(newTokens)))!;
  /* **先に変更区間を確定する**。分割禁止トークンの印を `equal` に吸わせないための下ごしらえ */
  const removedRanges: [number, number][] = [];
  const addedRanges: [number, number][] = [];
  let oldAt = 0;
  let newAt = 0;
  const sizes = changes.map((change) => {
    const size = change.value.join("").length;
    if (change.added) {
      addedRanges.push([newAt, newAt + size]);
      newAt += size;
    } else if (change.removed) {
      removedRanges.push([oldAt, oldAt + size]);
      oldAt += size;
    } else {
      oldAt += size;
      newAt += size;
    }
    return size;
  });

  const oldReader = new TokenReader(oldTokens, changedTokens(oldTokens, removedRanges));
  const newReader = new TokenReader(newTokens, changedTokens(newTokens, addedRanges));
  const runs: MarkedRun[] = [];
  changes.forEach((change, index) => {
    const size = sizes[index];
    if (change.added) {
      runs.push({ mark: "ins", tokens: newReader.take(size, "ins") });
      return;
    }
    if (change.removed) {
      runs.push({ mark: "del", tokens: oldReader.take(size, "del") });
      return;
    }
    // TSUZURA: 変更語を含む太字やコードは丸ごと del / ins に入る。反対側の地の文も
    // その境界で切り、装飾の外にある共通の前置きや末尾まで1列で重複させない。
    const start = Math.min(size, Math.max(oldReader.ahead, newReader.ahead));
    if (start) {
      runs.push({ mark: "del", tokens: oldReader.take(start, "equal") });
      runs.push({ mark: "ins", tokens: newReader.take(start, "equal") });
    }
    let left = oldReader.take(size - start, "equal");
    let right = newReader.take(size - start, "equal");
    const leftSize = left.reduce((sum, token) => sum + token.text.length, 0);
    const rightSize = right.reduce((sum, token) => sum + token.text.length, 0);
    let tail: MarkedRun | undefined;
    if (leftSize !== rightSize) {
      const longer = new TokenReader(leftSize > rightSize ? left : right);
      if (leftSize > rightSize) left = longer.take(rightSize, "equal");
      else right = longer.take(leftSize, "equal");
      const mark = leftSize > rightSize ? "del" : "ins";
      tail = { mark, tokens: longer.take(Math.abs(leftSize - rightSize), mark) };
    }
    /*
     * TSUZURA: 引数へ展開しない。複数行のHTMLリストは1項目の本文をつないで整列するので、
     * 1行ごとの長さの歯止めの内側でも、1つの一致に十数万のトークンが入り、引数の数の上限で落ちる
     */
    for (const run of equalRuns(left, right)) runs.push(run);
    if (tail) runs.push(tail);
  });
  const oldRest = oldReader.rest();
  const newRest = newReader.rest();
  if (tokensKey(oldRest) === tokensKey(newRest)) runs.push({ mark: "equal", tokens: newRest });
  else runs.push({ mark: "del", tokens: oldRest }, { mark: "ins", tokens: newRest });
  return mergeRuns(runs);
};

/** 整列にかける1単位。`key` で突き合わせ、対にしてよいかは `text` の近さで決める */
type Unit<T> = { key: string; text: string; value: T; svg?: boolean };

// TSUZURA: SVGの原文で類似度を測るのは、図どうしを直接比べるときだけ。
const blockUnit = <T>(block: MessageBlock, value: T): Unit<T> => ({
  key: blockKey(block),
  text: block.kind === "svg" ? block.text : blockText(block),
  svg: block.kind === "svg",
  value,
});

/**
 * 整列した1つ。`equal` だけ**両側の値を持つ**(`value` は新しい側)。
 *
 * 同じキーで並んだ以上、描くのに要るのは片側だけ ── **旧側も持つのは行番号のため**。
 * `equal` で新側の位置を旧側の番号として出すと、
 * **左のペインが右のペインと同じ数を名乗る**。
 */
type Aligned<T> =
  | { status: "equal"; value: T; old: T }
  | { status: "added" | "removed"; value: T }
  | { status: "modified"; old: T; new: T };

/**
 * LCSで整列し、**隣り合う removed + added だけ**を類似度で対にする純関数。
 *
 * jsdiff は置換を「removed の塊」と「added の塊」の並びで返す(順序はどちらが先のことも
 * ある)ので、**隣接する2つの塊を同じ位置の者同士で突き合わせる**。対にできなかった余りは
 * そのまま削除・追加として出す ── **数が合わないことを理由に対応付けを広げない**。
 */
const alignUnits = <T>(
  oldUnits: readonly Unit<T>[],
  newUnits: readonly Unit<T>[],
  pairable: (left: T, right: T) => boolean,
): Aligned<T>[] => {
  /* 呼び出し側の上限が無いので `undefined` は返らない(予算で打ち切られたら投げる) */
  const changes = boundedDiff(
    oldUnits.map((unit) => unit.key),
    newUnits.map((unit) => unit.key),
  )!;
  const aligned: Aligned<T>[] = [];
  let oldAt = 0;
  let newAt = 0;
  for (let i = 0; i < changes.length; i += 1) {
    const change = changes[i];
    const count = change.value.length;
    if (!change.added && !change.removed) {
      for (let k = 0; k < count; k += 1) {
        const fresh = newUnits[newAt + k];
        const before = oldUnits[oldAt + k];
        if (!fresh || !before) continue;
        aligned.push({ status: "equal", value: fresh.value, old: before.value });
      }
      oldAt += count;
      newAt += count;
      continue;
    }
    const next = changes[i + 1];
    const paired =
      next && ((change.removed && next.added) || (change.added && next.removed)) ? next : null;
    const pairedCount = paired ? paired.value.length : 0;
    const removedCount = change.removed ? count : pairedCount;
    const addedCount = change.added ? count : pairedCount;
    const removed = oldUnits.slice(oldAt, oldAt + removedCount);
    const added = newUnits.slice(newAt, newAt + addedCount);
    /*
     * **対にならなかったぶんは、削除をまとめてから追加をまとめて出す**(gitの差分と同じ読み方)。
     * 位置どおりに1行ずつ交互へ並べると、まるごと書き直された節が
     * 「消えた行・足した行・消えた行…」と互い違いになり、**どちらが旧でどちらが新か**を
     * 目で追えなくなる。対になったものは位置を保つので、その前で溜めたぶんを吐き出す。
     */
    const pendingRemoved: T[] = [];
    const pendingAdded: T[] = [];
    const flush = (): void => {
      for (const value of pendingRemoved) aligned.push({ status: "removed", value });
      for (const value of pendingAdded) aligned.push({ status: "added", value });
      pendingRemoved.length = 0;
      pendingAdded.length = 0;
    };
    const pairs = Math.min(removed.length, added.length);
    for (let k = 0; k < pairs; k += 1) {
      const left = removed[k];
      const right = added[k];
      if (
        pairable(left.value, right.value) &&
        similarity(left.text, right.text, left.svg) >= SIMILARITY_THRESHOLD
      ) {
        flush();
        aligned.push({ status: "modified", old: left.value, new: right.value });
        continue;
      }
      pendingRemoved.push(left.value);
      pendingAdded.push(right.value);
    }
    for (const unit of removed.slice(pairs)) pendingRemoved.push(unit.value);
    for (const unit of added.slice(pairs)) pendingAdded.push(unit.value);
    flush();
    oldAt += removedCount;
    newAt += addedCount;
    if (paired) i += 1;
  }
  return aligned;
};

/** 引用の行を整列する。**コンテナ(縦線)は保ったまま、中を行単位で塗る** */
const quoteLines = (
  oldLines: readonly InlineToken[][],
  newLines: readonly InlineToken[][],
): DiffQuoteLine[] => {
  const unit = (tokens: InlineToken[]): Unit<InlineToken[]> => ({
    key: tokensKey(tokens),
    text: tokensText(tokens),
    value: tokens,
  });
  const aligned = alignUnits(oldLines.map(unit), newLines.map(unit), () => true);
  return aligned.map((line) =>
    line.status === "modified"
      ? { status: "modified" as const, runs: inlineRuns(line.old, line.new) }
      : { status: line.status, runs: plainRuns(line.value, markOf(line.status)) },
  );
};

/** テーブルの1行を、セルごとに突き合わせる。**列数が違っても落とさない**(余りは片側の印) */
const diffCells = (oldRow: TableRow, newRow: TableRow): MarkedRun[][] => {
  const columns = Math.max(oldRow.length, newRow.length);
  const cells: MarkedRun[][] = [];
  for (let i = 0; i < columns; i += 1) {
    const left = oldRow[i];
    const right = newRow[i];
    if (left && right) cells.push(inlineRuns(left, right));
    else if (right) cells.push(plainRuns(right, "ins"));
    else if (left) cells.push(plainRuns(left, "del"));
  }
  return cells;
};

/**
 * テーブルを**行単位**で整列する(ブロックまるごとの入れ替えにしない)。
 *
 * キーもテキストも**セルを区切り文字で連ねてから**作る ── 素で連結すると
 * `["ab","c"]` と `["a","bc"]` が同じ字面になり、列の割り方の変更が消える。
 */
const tableRows = (oldRows: readonly TableRow[], newRows: readonly TableRow[]): DiffTableRow[] => {
  const unit = (row: TableRow): Unit<TableRow> => ({
    key: rowKey(row),
    text: rowText(row),
    value: row,
  });
  const aligned = alignUnits(oldRows.map(unit), newRows.map(unit), () => true);
  return aligned.map((row) =>
    row.status === "modified"
      ? { status: "modified" as const, cells: diffCells(row.old, row.new) }
      : {
          status: row.status,
          cells: row.value.map((cell) => plainRuns(cell, markOf(row.status))),
        },
  );
};

/**
 * コードフェンスの中を行単位で整列する。**対応付けはしない**(`pairable` が常に false)
 * ── コード行は割る境界を持たないので、変わった行は削除+追加の2行で出る。
 */
const codeLines = (oldText: string, newText: string): DiffCodeLine[] => {
  const unit = (text: string): Unit<string> => ({ key: text, text, value: text });
  const aligned = alignUnits(
    oldText.split("\n").map(unit),
    newText.split("\n").map(unit),
    () => false,
  );
  return aligned.flatMap((line) =>
    line.status === "modified" ? [] : [{ status: line.status, text: line.value }],
  );
};

/** 印1つだけで塗ったブロック(`equal` / `added` / `removed`) */
const plainBlock = (block: MessageBlock, status: PlainStatus): MarkdownDiffBlock => {
  const mark = markOf(status);
  switch (block.kind) {
    case "footnote":
      return {
        status,
        kind: "footnote",
        id: block.id,
        number: block.number,
        blocks: block.blocks.map((inner) => plainBlock(inner, status)),
      };
    case "line":
      return { status, kind: "line", runs: plainRuns(block.tokens, mark) };
    case "heading":
      return { status, kind: "heading", level: block.level, runs: plainRuns(block.tokens, mark) };
    case "bullet":
      return {
        status,
        kind: "bullet",
        marker: block.marker,
        depth: block.depth,
        ...(block.ordered ? { ordered: block.ordered } : {}),
        ...(block.checked === undefined ? {} : { checked: block.checked }),
        runs: plainRuns(block.tokens, mark),
      };
    case "quote":
      if (block.blocks)
        return {
          status,
          kind: "quote",
          blocks: block.blocks.map((inner) => plainBlock(inner, status) as DiffQuoteChild),
        };
      return {
        status,
        kind: "quote",
        lines: block.lines.map((line) => ({ status, runs: plainRuns(line, mark) })),
      };
    case "code":
      return {
        status,
        kind: "code",
        lines: block.text.split("\n").map((text) => ({ status, text })),
      };
    case "svg":
    case "mermaid":
      return { status, kind: block.kind, text: block.text };
    case "table":
      return {
        status,
        kind: "table",
        header: block.header.map((row) => ({
          status,
          cells: row.map((cell) => plainRuns(cell, mark)),
        })),
        rows: block.rows.map((row) => ({
          status,
          cells: row.map((cell) => plainRuns(cell, mark)),
        })),
      };
    /*
     * コンテナごと足された・消された callout。**中身も同じ印で塗る**が、背景を敷くのは
     * いちばん外の `.mdd-body` だけ(規則はコンテナの種別によらず「まるごとその状態のときだけ」)。
     */
    case "callout":
      return {
        status,
        kind: "callout",
        type: block.type,
        titled: block.title !== undefined,
        title: plainRuns(block.title ?? [], mark),
        blocks: block.blocks.map((inner) => plainBlock(inner, status)),
      };
  }
};

type BulletBlock = Extract<MessageBlock, { kind: "bullet" }>;

/**
 * 箇条書きの旧側のコンテナ。**新旧で違うときだけ**返す(`BlockFace`)。
 * 深さを比べて持つのはHTMLのリストの項目だけ(Markdownの箇条書きの深さは順位なので比べない)。
 */
const bulletBefore = (
  oldBlock: BulletBlock,
  newBlock: BulletBlock,
): Extract<BlockFace, { kind: "bullet" }> | undefined => {
  const depthChanged = oldBlock.html === true && oldBlock.depth !== newBlock.depth;
  if (
    !depthChanged &&
    oldBlock.marker === newBlock.marker &&
    oldBlock.ordered === newBlock.ordered &&
    oldBlock.checked === newBlock.checked
  )
    return undefined;
  return {
    kind: "bullet",
    marker: oldBlock.marker,
    ...(oldBlock.ordered ? { ordered: oldBlock.ordered } : {}),
    ...(oldBlock.checked === undefined ? {} : { checked: oldBlock.checked }),
    ...(oldBlock.html ? { depth: oldBlock.depth } : {}),
  };
};

/**
 * 変わっていないブロック。HTMLのリストの項目は**番号をキーに入れない**ので、`equal` でも
 * 番号だけが新旧で違うことがある ── そのときは左のペインへ旧の番号を `before` で戻す。
 */
const equalBlock = (oldBlock: MessageBlock, newBlock: MessageBlock): MarkdownDiffBlock => {
  const block = plainBlock(newBlock, "equal");
  if (block.kind !== "bullet" || oldBlock.kind !== "bullet" || newBlock.kind !== "bullet")
    return block;
  const before = bulletBefore(oldBlock, newBlock);
  return before ? { ...block, before } : block;
};

/**
 * 対になった新旧のブロックを1つに畳む。**コンテナは新しい側**、中身は行内・行単位の差分。
 *
 * `pairableBlocks` を通った対だけが来るので `old.kind === new.kind` は保証されているが、
 * 型の上ではそれを言えないので、**取り違えたら空として扱う**(落ちるより黙って全追加になる)。
 */
const modifiedBlock = (oldBlock: MessageBlock, newBlock: MessageBlock): MarkdownDiffBlock => {
  const status = "modified" as const;
  switch (newBlock.kind) {
    case "footnote": {
      const blocks = alignChildBlocks(
        oldBlock.kind === "footnote" ? oldBlock.blocks : [],
        newBlock.blocks,
      );
      return {
        status,
        kind: "footnote",
        id: newBlock.id,
        number: newBlock.number,
        beforeNumber: oldBlock.kind === "footnote" ? oldBlock.number : undefined,
        blocks,
        rawChanged: blocks.every((block) => block.status === "equal"),
      };
    }
    case "line":
      return {
        status,
        kind: "line",
        runs: inlineRuns(oldBlock.kind === "line" ? oldBlock.tokens : [], newBlock.tokens),
      };
    case "heading": {
      const changed = oldBlock.kind === "heading" && oldBlock.level !== newBlock.level;
      return {
        status,
        kind: "heading",
        level: newBlock.level,
        ...(changed && oldBlock.kind === "heading"
          ? { before: { kind: "heading" as const, level: oldBlock.level } }
          : {}),
        runs: inlineRuns(oldBlock.kind === "heading" ? oldBlock.tokens : [], newBlock.tokens),
      };
    }
    case "bullet": {
      const before = oldBlock.kind === "bullet" ? bulletBefore(oldBlock, newBlock) : undefined;
      return {
        status,
        kind: "bullet",
        marker: newBlock.marker,
        depth: newBlock.depth,
        ...(newBlock.ordered ? { ordered: newBlock.ordered } : {}),
        ...(newBlock.checked === undefined ? {} : { checked: newBlock.checked }),
        ...(before ? { before } : {}),
        runs: inlineRuns(oldBlock.kind === "bullet" ? oldBlock.tokens : [], newBlock.tokens),
      };
    }
    case "quote":
      if (newBlock.blocks || (oldBlock.kind === "quote" && oldBlock.blocks))
        return {
          status,
          kind: "quote",
          blocks: alignChildBlocks(
            oldBlock.kind === "quote" ? quoteChildren(oldBlock) : [],
            quoteChildren(newBlock),
          ) as DiffQuoteChild[],
        };
      return {
        status,
        kind: "quote",
        lines: quoteLines(
          oldBlock.kind === "quote" ? (oldBlock.lines ?? []) : [],
          newBlock.lines ?? [],
        ),
      };
    case "code":
      return {
        status,
        kind: "code",
        lines: codeLines(oldBlock.kind === "code" ? oldBlock.text : "", newBlock.text),
      };
    /*
     * 図は**丸ごと差し替わったものとして出す**(中の行は割らない)── 変わったのは図で、
     * XMLの行ではない。左のペインのために旧側の原文を添える。
     */
    case "svg":
      return {
        status,
        kind: "svg",
        text: newBlock.text,
        ...(oldBlock.kind === "svg" ? { before: oldBlock.text } : {}),
      };
    /* mermaidも同じ(図は丸ごと差し替わる)。**旧側も図だったときだけ**左のペインへ添える */
    case "mermaid":
      return {
        status,
        kind: "mermaid",
        text: newBlock.text,
        ...(oldBlock.kind === "mermaid" ? { before: oldBlock.text } : {}),
      };
    case "table":
      return {
        status,
        kind: "table",
        header: tableRows(oldBlock.kind === "table" ? oldBlock.header : [], newBlock.header),
        rows: tableRows(oldBlock.kind === "table" ? oldBlock.rows : [], newBlock.rows),
      };
    /*
     * calloutは**題を行内差分・中身をブロック単位の差分**にする。中身の整列は
     * `alignMarkdownBlocks` の中核(`alignUnits` + `blockKey` + `pairableBlocks`)を
     * そのまま呼び直すだけ ── 外と中で「何を変更と呼ぶか」の判断を2本持たない。
     */
    case "callout": {
      const before = oldBlock.kind === "callout" ? oldBlock : null;
      const titled = newBlock.title !== undefined;
      const changed =
        before !== null &&
        (before.type !== newBlock.type || (before.title !== undefined) !== titled);
      return {
        status,
        kind: "callout",
        type: newBlock.type,
        titled,
        ...(changed && before
          ? {
              before: {
                kind: "callout" as const,
                type: before.type,
                titled: before.title !== undefined,
              },
            }
          : {}),
        title: inlineRuns(before?.title ?? [], newBlock.title ?? []),
        blocks: alignChildBlocks(before?.blocks ?? [], newBlock.blocks),
      };
    }
  }
};

/** HTMLのリストの番号付きの項目の番号(`3.` → 3)。それ以外は `null` */
const htmlListNumber = (block: MessageBlock): number | null =>
  block.kind === "bullet" && block.html && block.ordered ? Number.parseInt(block.marker, 10) : null;

/**
 * 番号の変わった `equal` の項目のうち、**リストの区切りが変わったもの**を `modified` へ直す。
 *
 * HTMLのリストの項目は番号をキーに入れない(`blockKey`)ので、2つの `<ol>` を1つにまとめても
 * 両方の項目が `equal` に落ち、変更箇所が0件になる。番号が変わった理由を、その項目の
 * **1つ前の兄弟**で見分ける:
 *
 * - 新しい側は足した兄弟、旧い側は消えた兄弟を飛ばして、残った兄弟(無ければリストの先頭)を比べる
 * - 両側で同じ行の兄弟なら(または両方とも先頭なら)、番号の変化は前に足した・消した項目で説明がつく
 *   ── `<ol>` の先頭に足しただけの差分は、後ろの項目が `equal` のまま
 * - 違えば区切りが動いた(まとめた・割った)ので `modified`。左のペインは旧の番号で描く(`bulletBefore`)
 *
 * リストの先頭は番号が `1` の項目として見る(番号は入れ子のリストごとに1から振ってある)。
 * 中黒の `<ul>` は区切りが変わっても見た目が変わらないので見ない。
 */
const markListBreaks = <T>(
  rows: readonly Aligned<T>[],
  blockOf: (value: T) => MessageBlock,
): Aligned<T>[] => {
  const sideBlock = (row: Aligned<T>, side: DiffSide): MessageBlock | null => {
    if (row.status === "equal") return blockOf(side === "old" ? row.old : row.value);
    if (row.status === "modified") return blockOf(side === "old" ? row.old : row.new);
    return row.status === (side === "old" ? "removed" : "added") ? blockOf(row.value) : null;
  };
  /** 同じリストの1つ前の項目の行。リストの先頭なら -1 */
  const previousSibling = (at: number, side: DiffSide): number => {
    const block = sideBlock(rows[at] as Aligned<T>, side);
    if (block?.kind !== "bullet" || !block.html || htmlListNumber(block) === 1) return -1;
    for (let index = at - 1; index >= 0; index -= 1) {
      const previous = sideBlock(rows[index] as Aligned<T>, side);
      if (previous === null) continue;
      if (previous.kind !== "bullet" || !previous.html || previous.depth < block.depth) return -1;
      if (previous.depth === block.depth) return index;
    }
    return -1;
  };
  /** 足した(新)・消えた(旧)兄弟を飛ばした、両側に在る1つ前の兄弟 */
  const anchor = (at: number, side: DiffSide): number => {
    const skipped = side === "old" ? "removed" : "added";
    let index = previousSibling(at, side);
    while (index >= 0 && rows[index]?.status === skipped) index = previousSibling(index, side);
    return index;
  };
  return rows.map((row, at): Aligned<T> => {
    if (row.status !== "equal") return row;
    const before = htmlListNumber(blockOf(row.old));
    if (before === null || before === htmlListNumber(blockOf(row.value))) return row;
    return anchor(at, "old") === anchor(at, "new")
      ? row
      : { status: "modified", old: row.old, new: row.value };
  });
};

/**
 * 引用・callout・脚注の中身を整列する。**外側とまったく同じ整列**(キーも類似度も対にしてよい条件も同じ)を
 * コンテナの中でもう1度回すだけ ── `MessageBlockEntry` を通さないのは、**中の行番号を出さない**から
 * (行番号はガター列の外に出る番号で、コンテナの中には列そのものが無い)。
 */
const alignChildBlocks = (
  oldBlocks: readonly MessageBlock[],
  newBlocks: readonly MessageBlock[],
): MarkdownDiffBlock[] => {
  const unit = (block: MessageBlock) => blockUnit(block, block);
  return markListBreaks(
    alignUnits(oldBlocks.map(unit), newBlocks.map(unit), pairableBlocks),
    (block) => block,
  ).map((row) =>
    row.status === "modified"
      ? modifiedBlock(row.old, row.new)
      : row.status === "equal"
        ? equalBlock(row.old, row.value)
        : plainBlock(row.value, row.status),
  );
};

/**
 * 対にしてよい組み合わせか。**コンテナの種別が違えば対にしない**(段落 → 見出しは
 * 「書き換え」ではなく「消して足した」と読ませる ── コンテナが変わったことのほうが情報だから)。
 *
 * この規則の帰結として、**素の引用を callout に書き換えた差分は「削除 + 追加」で出る**
 * (`> 本文` → `> [!note] 題`)。行内の差にはならないが、**コンテナが変わったこと自体が情報**
 * という同じ判断なので例外を作らない ── 引用と callout は見た目も読み方も別のコンテナ。
 */
const pairableBlocks = (left: MessageBlock, right: MessageBlock): boolean =>
  left.kind === right.kind;

/**
 * 新旧のブロック列を整列する。**この関数が Markdown描画差分の全体**。
 *
 * 1. ブロックをキー(`blockKey`)へ畳んでLCS(jsdiff `diffArrays`)
 * 2. 隣り合う removed + added を、**コンテナが同じで類似度が閾値以上のときだけ** `modified` の対にする
 * 3. `modified` の中は、テーブルなら行単位・コードフェンスなら中の行単位・それ以外は
 *    行内の語レベル差分(`ins` / `del`)
 *
 * 入口が `MessageBlockEntry`(ブロック + 原文での位置)なのは、**整列は1回しか回せない**から
 * ── 位置だけを後から別に整列し直すと、対にする判断が2本になって食い違いうる。
 * 出口も2本に分けて返す(`MarkdownAlignment`)。
 */
const alignBodyEntries = (
  oldEntries: readonly MessageBlockEntry[],
  newEntries: readonly MessageBlockEntry[],
): MarkdownAlignment => {
  const unit = (entry: MessageBlockEntry) => blockUnit(entry.block, entry);
  const aligned = markListBreaks(
    alignUnits(oldEntries.map(unit), newEntries.map(unit), (left, right) =>
      pairableBlocks(left.block, right.block),
    ),
    (entry) => entry.block,
  );
  return {
    blocks: aligned.map((row) =>
      row.status === "modified"
        ? modifiedBlock(row.old.block, row.new.block)
        : row.status === "equal"
          ? equalBlock(row.old.block, row.value.block)
          : plainBlock(row.value.block, row.status),
    ),
    spans: aligned.map((row) => {
      /* `equal` は両側を持つ ── 旧側に新側の位置を出さないための1本(`Aligned` の注) */
      const old =
        row.status === "modified" || row.status === "equal"
          ? row.old
          : row.status === "added"
            ? null
            : row.value;
      const fresh =
        row.status === "modified" ? row.new : row.status === "removed" ? null : row.value;
      return {
        oldLine: old?.line ?? null,
        newLine: fresh?.line ?? null,
        oldLines: old?.lines ?? 0,
        newLines: fresh?.lines ?? 0,
      };
    }),
  };
};

/** 定義はIDで対にする。番号や文書内の移動を対応付けのキーにしない。 */
export const alignMarkdownBlocks = (
  oldEntries: readonly MessageBlockEntry[],
  newEntries: readonly MessageBlockEntry[],
): MarkdownAlignment => {
  type NoteEntry = MessageBlockEntry & { block: Extract<MessageBlock, { kind: "footnote" }> };
  const notes = (entries: readonly MessageBlockEntry[]) =>
    new Map(
      entries
        .filter((entry): entry is NoteEntry => entry.block.kind === "footnote")
        .map((entry) => [entry.block.id, entry]),
    );
  const oldNotes = notes(oldEntries);
  const newNotes = notes(newEntries);
  const changed = new Set(
    [...oldNotes.keys(), ...newNotes.keys()].filter(
      (id) => oldNotes.get(id)?.block.raw !== newNotes.get(id)?.block.raw,
    ),
  );
  const body = (entries: readonly MessageBlockEntry[], old: boolean) =>
    entries
      .filter((entry) => entry.block.kind !== "footnote")
      .map((entry) => ({
        ...entry,
        block: mapBlockTokens(entry.block, (tokens) =>
          tokens.map((token) =>
            token.kind !== "footnote"
              ? token
              : {
                  ...token,
                  changed: changed.has(token.id),
                  ...(!old ? { before: oldNotes.get(token.id)?.block ?? null } : {}),
                },
          ),
        ),
      }));
  /* TSUZURA: キーの番号の表と控えは整列ごとに作り直す(`keyId`) */
  blockKeys = new WeakMap();
  treeCalloutKeys = new WeakMap();
  keyIds = new Map();
  /*
   * TSUZURA: 表は次の整列まで持たない(大きな本文のキーをメモリに残さない)。計算量の上限で
   * 途中から例外が出たときも捨てる
   */
  try {
    return alignWithFootnotes(oldNotes, newNotes, changed, body(oldEntries, true), body(newEntries, false));
  } finally {
    keyIds = new Map();
  }
};

/** 本文を整列し、脚注の定義を末尾へ足す(`alignMarkdownBlocks` の本体) */
const alignWithFootnotes = (
  oldNotes: ReadonlyMap<string, MessageBlockEntry & { block: Extract<MessageBlock, { kind: "footnote" }> }>,
  newNotes: ReadonlyMap<string, MessageBlockEntry & { block: Extract<MessageBlock, { kind: "footnote" }> }>,
  changed: ReadonlySet<string>,
  oldBody: MessageBlockEntry[],
  newBody: MessageBlockEntry[],
): MarkdownAlignment => {
  const result = alignBodyEntries(oldBody, newBody);
  const ids = [...newNotes.keys(), ...[...oldNotes.keys()].filter((id) => !newNotes.has(id))];
  for (const id of ids) {
    const old = oldNotes.get(id);
    const fresh = newNotes.get(id);
    const block =
      old && fresh
        ? changed.has(id)
          ? modifiedBlock(old.block, fresh.block)
          : { ...plainBlock(fresh.block, "equal"), beforeNumber: old.block.number }
        : plainBlock((fresh ?? old)!.block, fresh ? "added" : "removed");
    result.blocks.push(block);
    result.spans.push({
      oldLine: old?.line ?? null,
      oldLines: old?.lines ?? 0,
      newLine: fresh?.line ?? null,
      newLines: fresh?.lines ?? 0,
    });
  }
  return result;
};

/** 左右に並べたときの、どちらのペインか。`old` = 左(変更前)/ `new` = 右(変更後) */
export type DiffSide = "old" | "new";

/** そのペインが引き取る行内の印。`equal` は両側が持ち、`del` は左だけ・`ins` は右だけ */
export const keepsMark = (mark: InlineMark, side: DiffSide): boolean =>
  mark === "equal" || mark === (side === "old" ? "del" : "ins");

/**
 * 片側の**画面に出る字**。装飾記号は元から入っていないので `text` がそのまま見える字になる。
 *
 * 目次(`markdown-outline.ts`)と節の切り出し(`diff-view.ts` の `markdownSections`)が
 * **同じ1つを使う** ── 見出しが字を持つかの判定が2本あると、目次に出ない見出しで
 * 畳みだけが節を切る、といったずれが**気づけない形で**入る。
 */
export const sideText = (runs: readonly MarkedRun[], side: DiffSide): string =>
  runs
    .filter((run) => keepsMark(run.mark, side))
    .flatMap((run) => run.tokens)
    .map((token) => token.text)
    .join("");

/** そのペインに立つ行(テーブル・コード・引用の中の1行)。**反対側にしか無い行を落とす** */
export const keepsStatus = (status: BlockStatus, side: DiffSide): boolean =>
  status !== (side === "old" ? "added" : "removed");

const sideRuns = (runs: readonly MarkedRun[], side: DiffSide): MarkedRun[] => {
  const kept: MarkedRun[] = [];
  // TSUZURA: 左右を分ける時点で旧側だけ装飾を戻す。表のセルも同じ経路を通る。
  for (const run of runs) {
    if (!keepsMark(run.mark, side)) continue;
    kept.push(side === "old" && run.before ? { ...run, mark: "del", tokens: run.before } : run);
  }
  return kept;
};

const sideRow = (row: DiffTableRow, side: DiffSide): DiffTableRow => ({
  ...row,
  cells: row.cells.map((cell) => sideRuns(cell, side)),
});

/**
 * 整列済みブロックを**片側のペインへ投影する**。並べる相手が居なければ `null`(空のペイン)。
 *
 * 左右に並べる形は、**同じ整列の別の見せ方**で整列そのものはやり直さない
 * ── 1列(重ね書き)と左右で「どこが変わったか」の判断が食い違わないための線。
 * だから返すのは元と同じ `MarkdownDiffBlock` で、コンテナも塗りの規則も1本のまま。
 *
 * - `added` は右だけ、`removed` は左だけに立つ(反対側は `null`)
 * - `modified` は**両側に立ち、自分の側の印だけを残す**。TSUZURAでは装飾を変更した行にも背景を付ける。
 * - `equal` は両側に同じものが立つ ── これが左右で**同じ整列行の高さが揃う**根拠でもある
 *
 * 左のペインは**コンテナも旧側に戻す**(`before`)── 見出しのレベルやチェックの状態が変わった行で
 * 新しいコンテナのまま出すと、左が「存在しなかった版」になる。
 */
export const projectBlock = (
  block: MarkdownDiffBlock,
  side: DiffSide,
): MarkdownDiffBlock | null => {
  if (block.status === "added") return side === "new" ? block : null;
  if (block.status === "removed") return side === "old" ? block : null;
  if (block.kind === "footnote")
    return {
      ...block,
      number: side === "old" ? (block.beforeNumber ?? block.number) : block.number,
      blocks: block.blocks.flatMap((inner) => projectBlock(inner, side) ?? []),
    };
  /* `equal` で `before` を持つのは、番号だけが新旧で違うHTMLのリストの項目(`equalBlock`) */
  if (block.status === "equal" && !(block.kind === "bullet" && block.before)) return block;
  switch (block.kind) {
    case "line":
      return { ...block, runs: sideRuns(block.runs, side) };
    case "heading":
      return {
        status: block.status,
        kind: "heading",
        level: (side === "old" ? block.before?.level : undefined) ?? block.level,
        runs: sideRuns(block.runs, side),
      };
    case "bullet": {
      const face = (side === "old" ? block.before : undefined) ?? block;
      return {
        status: block.status,
        kind: "bullet",
        marker: face.marker,
        depth: (side === "old" ? block.before?.depth : undefined) ?? block.depth,
        ...(face.ordered ? { ordered: face.ordered } : {}),
        ...(face.checked === undefined ? {} : { checked: face.checked }),
        runs: sideRuns(block.runs, side),
      };
    }
    case "quote":
      if (block.blocks) {
        const blocks = block.blocks.flatMap(
          (inner) => projectBlock(inner, side) ?? [],
        ) as DiffQuoteChild[];
        return blocks.every((inner) => inner.kind === "line")
          ? {
              status: block.status,
              kind: "quote",
              lines: blocks.map(({ status, runs }) => ({ status, runs })),
            }
          : { status: block.status, kind: "quote", blocks };
      }
      return {
        ...block,
        lines: block.lines
          .filter((line) => keepsStatus(line.status, side))
          .map((line) => ({ ...line, runs: sideRuns(line.runs, side) })),
      };
    case "code":
      return { ...block, lines: block.lines.filter((line) => keepsStatus(line.status, side)) };
    /* 左のペインは旧側の図。**添えられていなければ新側のまま**(コンテナが違って対にならなかった場合) */
    case "svg":
    case "mermaid":
      return { ...block, text: (side === "old" ? block.before : undefined) ?? block.text };
    /*
     * テーブルも同じ規則(反対側にしか無い行を落とす)で投影できるが、
     * **左右に並べるときはこの投影を通さない** ── 行を落とすと、落とした数だけ
     * それより下の行が上へ詰まって左右でずれる。左右は `pairTableRows` の対を
     * 1つのコンテナ(`MarkdownDiffTable`)へ渡す。ここが効くのは1列(重ね書き)から
     * 片側だけを取り出したいときで、**投影は全種で成り立たせておく**。
     */
    case "table":
      return {
        ...block,
        header: block.header
          .filter((row) => keepsStatus(row.status, side))
          .map((row) => sideRow(row, side)),
        rows: block.rows
          .filter((row) => keepsStatus(row.status, side))
          .map((row) => sideRow(row, side)),
      };
    /*
     * calloutは**コンテナも旧側に戻す**(`before`)。種別が変わったコンテナで左まで新しい色を出すと、
     * 左のペインが「存在しなかった版」になる ── 見出しのレベル・チェックの状態と同じ扱い。
     * 中身は1段下で同じ投影を回す(反対側にしか無い中身は落ちる)。
     */
    case "callout": {
      const face = (side === "old" ? block.before : undefined) ?? block;
      return {
        status: block.status,
        kind: "callout",
        type: face.type,
        titled: face.titled,
        title: sideRuns(block.title, side),
        blocks: block.blocks.flatMap((inner) => projectBlock(inner, side) ?? []),
      };
    }
  }
};

// TSUZURA: 装飾だけ変わった字は1列と右で1回だけ緑、左では赤で描く。
export const displayMark = (run: MarkedRun): InlineMark =>
  run.before && run.mark === "equal" ? "ins" : run.mark;

/**
 * セルの塗り。**片側だけのときに塗る** ── 足したものと消したものが同じセルに同居するときは
 * 背景を敷かず、行内の `ins` / `del` に語らせる。混ぜた背景を作ると**どちらでもない色**になり、
 * 緑=増える / 赤=減る の読み方が崩れる。
 */
export const cellMark = (runs: readonly MarkedRun[]): "ins" | "del" | null => {
  const ins = runs.some((run) => displayMark(run) === "ins");
  const del = runs.some((run) => displayMark(run) === "del");
  return ins && del ? null : ins ? "ins" : del ? "del" : null;
};

// 1列で削除と追加が混ざる行はセルと同じく、語だけを強調する。
export const formattingMark = (runs: readonly MarkedRun[]): "ins" | "del" | undefined =>
  runs.some(run => run.before) ? cellMark(runs) ?? undefined : undefined;

/**
 * 左右に並べたテーブルの**1つの整列行**。片側にしか無い行は、その側が `null` = 空の行。
 *
 * **行を落とさない**のがこの型の役目 ── 落とすと、それより下の行が上へ詰まって
 * 左右でずれる(テーブルは中の行まで左右で揃える)。
 */
export type DiffTablePair = {
  status: BlockStatus;
  /** 見出しの行か(`thead` に相当。地と太さが変わる) */
  head: boolean;
  /** 側ごとのセル。`null` = **その側にこの行は無い**(空の行を出す) */
  cells: Record<DiffSide, MarkedRun[][] | null>;
};

/**
 * 左右に並べたときの列数。**行ごとに違う数のセルを許さない**
 * ── 列数が行ごとに変わると、左右の境の位置が行ごとにずれる。
 */
export const tableColumns = (block: DiffTableBlock): number => {
  /* TSUZURA: 行の数を `Math.max` の引数へ展開しない。行の数は本文に比例する */
  let columns = 0;
  for (const rows of [block.header, block.rows])
    for (const row of rows) columns = Math.max(columns, row.cells.length);
  return columns;
};

/** 足りない列を空のセルで埋める(列が増減した表で、境の位置を保つ) */
const padCells = (cells: MarkedRun[][], columns: number): MarkedRun[][] => [
  ...cells,
  ...Array.from({ length: Math.max(0, columns - cells.length) }, (): MarkedRun[] => []),
];

const pairRow = (row: DiffTableRow, head: boolean, columns: number): DiffTablePair => ({
  status: row.status,
  head,
  cells: {
    old: keepsStatus(row.status, "old")
      ? padCells(
          row.cells.map((cell) => sideRuns(cell, "old")),
          columns,
        )
      : null,
    new: keepsStatus(row.status, "new")
      ? padCells(
          row.cells.map((cell) => sideRuns(cell, "new")),
          columns,
        )
      : null,
  },
});

/**
 * 整列済みのテーブルを、**左右の対の並び**にする(見出しの行が先、続いて本体の行)。
 *
 * `projectBlock` との違いは**行を落とさないこと**だけで、セルの印の残し方は同じ
 * (左は `del`、右は `ins`)。増減した行の反対側は `null` になり、
 * コンテナがそこへ空の行(斜線の背景)を敷く ── **テキストの行とまったく同じ扱い**。
 */
/**
 * TSUZURA: 整列した表を左右に並べたとき、**描くセルの数**。`pairTableRows` で行の対を作る前に数える。
 *
 * 左右とも、全行を表の最も多い列数に揃えて描く(片側にしか無い行も、反対側の中身を見えない
 * セルとして抱える ── `MarkdownDiffTable` の `shadowCells`)。新旧で列数の違う表では、
 * 旧1列×500行と新500列×2行のように、解析で数えたセル(1,500)の数百倍を描くことになる。
 * 片側の行がすべて欠けている表は、その側を描かないので数えない。
 *
 * 引用・コールアウト・脚注の中の表は描き方が違うので、**実際に描く形で**数える。
 * 中の表は `MarkdownDiffFace` が片側ずつ(`projectBlock` で反対側にしか無い行を落として)描き、
 * 各行のセルを埋めずにそのまま並べる。列数の違う表を本文直下と同じ式で数えると、
 * 解析で225セルの表を11,400セルと見積もって拒んでいた。
 */
export const drawnTableCells = (
  blocks: readonly MarkdownDiffBlock[],
  nested = false,
): number => {
  let sum = 0;
  for (const block of blocks) {
    if (block.kind === "table") {
      const rows = [...block.header, ...block.rows];
      if (nested) {
        for (const side of ["old", "new"] as const)
          for (const row of rows) if (keepsStatus(row.status, side)) sum += row.cells.length;
        continue;
      }
      const columns = rows.reduce((most, row) => Math.max(most, row.cells.length), 0);
      const sides = (["old", "new"] as const).filter((side) =>
        rows.some((row) => keepsStatus(row.status, side)),
      ).length;
      sum += rows.length * columns * sides;
    } else if (block.kind === "callout" || block.kind === "footnote") {
      sum += drawnTableCells(block.blocks, true);
    } else if (block.kind === "quote" && block.blocks) {
      sum += drawnTableCells(block.blocks as MarkdownDiffBlock[], true);
    }
  }
  return sum;
};

export const pairTableRows = (block: DiffTableBlock, unified = false): DiffTablePair[] => {
  const columns = tableColumns(block);
  // 1列でも整列順・状態は同じ。新側のコンテナに重ね書きのセルを載せるだけで、行は落とさない。
  const pair = (row: DiffTableRow, head: boolean): DiffTablePair =>
    unified
      ? { status: row.status, head, cells: { old: null, new: padCells(row.cells, columns) } }
      : pairRow(row, head, columns);
  return [
    ...block.header.map((row) => pair(row, true)),
    ...block.rows.map((row) => pair(row, false)),
  ];
};
