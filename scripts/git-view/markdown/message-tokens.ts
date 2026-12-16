/**
 * Markdownの本文を「ブロック + 行内トークン」へ均す純関数。Gitビューの描画差分が使う。
 *
 * 移植元は parliament の 23bdd6d93e6134d804b59e83720d1c36f6947d08 の
 * `packages/web/src/message-tokens.ts`。写したあとはTSUZURAで別に保つ。
 *
 * - **markdownパーサも sanitizer も `v-html` も導入しない**。出すのはデータ(トークン列)だけで、
 *   要素を選ぶのは Vue のテンプレート(`span` / `strong` / `code`)。
 *   **文字列としてのHTMLがどこにも現れない**ので、他人が書いた本文の生のHTML・`<script>`・
 *   `javascript:` のリンクがDOMやスクリプトとして解釈される経路が構造として作れない
 * - 行頭インデントを保ち、wikilinkをaliasへ畳む
 * - TSUZURAへ写すときに、写した元の画面でだけ開けるトークンを外した。
 *   コミットhash・ノート・パスで開く画像と動画・アプリで開くファイル・
 *   エディターで開くソース参照・図や投稿のコンテナ。コードスパンは `code` か `url`、
 *   ローカルのパスを指すMarkdownリンクは押せない `plainLink`、フェンスは `code` に落ちる
 *
 * 引用・calloutは書かれた深さの木として持つ。合計32段を超えた部分は原文の字へ戻す。
 * 素の引用の直下では一般のブロック構文を解釈しない。箇条書きは従来どおり行の段数を持つ。
 * 汎用MarkdownパーサとHTML文字列を導入しない線は変えない。
 */
import { spendDiffCells, spendDiffWork } from "./diff-budget";
import { type ListPiece, type ListRole, type ListTagName, listRoles } from "./html-list";
import { isImageFile, parseSourceRef, splitAnchor, stripInlineMarkdown } from "./shared";

/** 本文に書かれた画像のパス。Vault相対・絶対パス・Markdownのフォルダからの相対 */
export type ImagePathScope = "vault" | "absolute" | "cwd";

export type ImageTarget =
  | { source: "path"; path: string; scope: ImagePathScope }
  | { source: "url"; href: string };

/**
 * 行内の装飾。**この3つで打ち止め**(太字・斜体・取り消し)で、トークンの種別としても
 * リンクを包む装飾の名前としても使う。
 */
export type Decor = "strong" | "em" | "del";

/** 開く先から落とした `#` 以降。描画差分のキーだけに使い、パスやURIへ戻さない。 */
type LinkFragment = { fragment?: string };

/**
 * 行内の1要素。**`text` は必ず「画面に出す文字」**で、装飾記号は含まない。
 *
 * リンクと画像の種別は `text` とは別に**行き先**を持つ。表示と行き先を同じ文字列で
 * 兼ねさせると、正規化(小文字化)や検証の結果が表示側へ漏れる。
 */
export type InlineToken =
  | { kind: "text"; text: string }
  | {
      kind: "footnote";
      text: string;
      id: string;
      definition?: FootnoteDefinition;
      before?: FootnoteDefinition | null;
      changed?: boolean;
    }
  /** `` `code` ``。**中身は一切加工しない**(コードは書いたままが正しい) */
  | { kind: "code"; text: string }
  /**
   * Markdown画像。明示的な埋め込みなので、リンクの字面へ置換せずプレビューを本文に置く。
   *
   * `width` / `height` は **wikilink埋め込みの `|24x24`**(Obsidianの寸法指定)。
   * **あれはaliasではない** ── 埋め込みにaliasは無く、`|` の後ろは常に寸法なので、
   * 表示文字として扱うと「24x24」という**本文に無い字**が画像の代わりに出る。
   */
  | ({ kind: "imageEmbed"; text: string; width?: number; height?: number } & ImageTarget)
  /** 画像を指す通常リンク。リンクの見た目だけを写す。 */
  | ({ kind: "imageLink"; text: string } & ImageTarget & LinkFragment)
  /**
   * **行き先を解決しないMarkdownリンク**(`[表示](./file.md)`)。表示テキストだけを
   * リンクの見た目で描き、**押せない**。原文のまま出すと、描画がノートの見た目と食い違う。
   *
   * 写した元ではエディターやアプリで開くトークンに分けていたローカルのパスも、
   * TSUZURAではすべてここへ落とす。Gitビューの描画差分はリンクを遷移させない。
   *
   * `path` は書かれたままの行き先(`#…` ごと)。**開くためではなく `tokenKey` のため**に持つ
   * ── 表示が同じで行き先だけ変わった行を、描画差分が変更として拾えなくなる。
   */
  | { kind: "plainLink"; text: string; path: string }
  /**
   * **同じ本文の見出しを指すリンク**(`[送信状態](#send-status)`)。
   *
   * 行き先はファイルではなく**この本文の中の位置**なので、パスの門(`source` / `plainLink`)を
   * どれも通れず、これが無いと記法が原文のまま本文に出ていた。
   *
   * `anchor` は `#` を落とした中身。**受け先は `## 見出し {#hoge}` の明示idだけ**で、
   * 見出しの字から自動でidを起こさない ── 起こす規則(小文字化・記号の落とし方)は
   * 処理系ごとに違うので、**書かれていないidを発明すると、書き手が意図していない場所へ飛ぶ**。
   *
   * 受け先が無ければ**見た目だけのリンク**(`plainLink` と同じ見た目)。差分画面では
   * 受け先を渡さないので常にそちら ── あちらは左右2ペインが同じ本文を抱えるので、
   * 「押した先」が一意に決まらない。
   */
  | { kind: "anchorLink"; text: string; anchor: string }
  /**
   * wikilink(`[[ノート]]` / `[[ノート|別名]]`)。
   *
   * `text` は画面に出す文字(aliasがあればalias)、`file` は開く先のノート名。
   * **`#見出し` / `#^ブロック` は落としてノート本体を指す** ── `file=` は素のパス想定で、
   * 見出しごと渡すと解決に失敗して**どこも開かなくなる**。位置の精度は落ちるが行き先は正しい。
   */
  | ({ kind: "wikilink"; text: string; file: string } & LinkFragment)
  | { kind: "strong"; text: string }
  | { kind: "em"; text: string }
  /** `~~text~~`。**取り消した事実まで含めて読み物**なので、文字を消さずに線で語る */
  | { kind: "del"; text: string }
  /** `href` は **http/https に限る**(下記 `safeHref` の理由) */
  | { kind: "link"; text: string; href: string; decor?: Decor }
  /**
   * コードスパンの中身が**まるごと1つのhttp/https URL**のもの(`` `https://…` ``)。
   * **`code` の部分集合**なので、**見た目は等幅のまま**にする。
   *
   * `link` と種別を分けるのは見た目が違うから ── 同じ種別にすると、描画差分のキー
   * (`tokenKey`)が囲みの付け外しを「変わっていない」へ落とす。
   * `text` と `href` は常に同じ字(コードは書いたままが正しいので、句読点も切らない)。
   */
  | { kind: "url"; text: string; href: string }
  /**
   * 本文に書かれた `<br>` / `<br/>` / `<br />`(大文字小文字は問わない)。**改行そのもの**。
   *
   * **`text` は常に `""`**(画面に出す字を持たない)。それでもキーを持つのは、
   * `token.text` を数えて位置を合わせる経路(描画差分の `TokenReader` / `alignByText`、
   * 検索スニペットの `sourceSpans`)が**union全体に `text` を要求している**から
   * ── 1種別だけ持たないと、その全部が「持っているか」の分岐を抱えることになる。
   * 可視テキストを持たないトークンは既に想定済み(`TokenReader` が捨てずに運ぶ)。
   *
   * **テキストトークンへ `\n` を混ぜる案は採らない**。コンテナは `pre-wrap` とは限らず
   * (テーブルのセル・callout の題)、**同じ本文がコンテナによって改行したりしなかったりする**。
   * 要素として出せばコンテナを問わず同じに描ける ── 出すのは変わらずトークン列だけで、
   * `v-html` もHTML文字列も導入していない。
   *
   * **行末の `<br>` は拾わない**(トークンにしない)。行そのものが既に改行で終わるので、
   * 足すと**書かれていない空行が1行積まれる** ── Obsidianの見え方に合わせる。
   */
  | { kind: "break"; text: string }
  /**
   * 行の中に書かれたHTMLのリスト(`<ul><li>A</li><li>B</li></ul>`)の**1項目の始まり**。
   * Markdownのテーブルはセルに箇条書きを書けないので、この形で書かれる。
   *
   * **入れ子のトークン列にしない**。項目の中身は、この印から次の印までの平らなトークンで、
   * 原文位置の照合(`TokenSpan`)も描画差分の割り(`TokenReader`)も今までどおり1トークンずつ効く。
   * `text` は `break` と同じく常に `""`。番号は持たず、描く側が数える(`html-list.ts` の `listLayout`)。
   */
  | { kind: "listItem"; text: string; depth: number; ordered?: true }
  /** いちばん外のリストの閉じ。**後ろに何か続くときだけ**置く(その後ろは地の文に戻る) */
  | { kind: "listEnd"; text: string };

/**
 * 本文のブロック。**行は1行ぶんで1ブロック**(`pre-wrap` 前提を捨てて構造で改行を表す)。
 *
 * 空行は `tokens: []` の `line` として**残す**。落とすと段落の切れ目が消え、
 * 長い本文が一続きの塊になる(原文の改行を残す、という従来の見え方そのものが失われる)。
 */
export type MessageBlock =
  | ({ kind: "footnote" } & FootnoteDefinition)
  /**
   * 通常行。行頭のインデントは先頭の `text` トークンに**そのまま入る**
   * (箇条書きとして拾えなかった行の記号も、書かれたままの文字として残る)。
   */
  | { kind: "line"; tokens: InlineToken[] }
  /**
   * 見出し行。`#` 記号は落とし、**その個数を `level` として持つ**(1〜6)。
   *
   * 当初はレベルを落としていた(「太字 + 一段だけサイズアップ」で足りるという判断)が、
   * `##` の下に `###` が並ぶ構造のノートでは、**レベルの違いが読めないと
   * どこまでが1節か分からない**。レベルの差をどこまで見せるかは
   * コンテナの広さで変わる判断なので、**契約はレベルを運ぶだけ**にして描き方は画面へ委ねる。
   *
   * `id` は `## 見出し {#hoge}` と**明示されたときだけ**持つ。
   * `{#hoge}` は**表示から落とす** ── あれは行き先の宣言であって読む字ではない。
   * 受けるのは同じ本文の `anchorLink` で、**DOMの `id` にはしない**(理由は `MarkdownBody`)。
   */
  | { kind: "heading"; level: number; tokens: InlineToken[]; id?: string }
  /**
   * コードフェンスの中身。**トークン化しない**(リンク検出も装飾も行わない)。
   * フェンス記号の行と言語指定は出力から落とす ── 記号はコンテナ(枠付きブロック)が語る。
   *
   * 例外は ```` ```diff ```` / ```` ```patch ```` で、`lang: "diff"` を運ぶ。コンテナは同じコードブロックのまま、
   * 描く側が行ごとに追加・削除・ハンクを塗り分ける(`diff-code-block.ts`)。他の言語は持たない。
   */
  | { kind: "code"; text: string; lang?: "diff" }
  /**
   * 引用ブロック。**連続する `>` 行をまとめて1つ持つ**(行ごとに分けると縦線が切れる)。
   *
   * 子のコンテナが無ければ従来の `lines`。入れ子があれば地の文と子のコンテナを `blocks` で持つ。
   * 直下の見出し・フェンス・箇条書き・表・裸の `!!!` は行内の字として残す。
   */
  | QuoteBlock
  /**
   * 箇条書きの1項目。**コンテナ(`ul` / `ol`)は組まず、行のまま字下げで階層を語る**
   * ── ブロックパーサを持ち込まない線(確定要件8)はここでも変えない。
   *
   * `marker` は**画面に出す記号そのもの**(`-` `*` `+` は `•` へ、番号付きは原文のまま)。
   * `depth` は**同じ本文に現れた行頭インデント幅を昇順に並べた順位**で、
   * 幅そのものではない ── 2スペース派と4スペース派のどちらで書かれていても、
   * レベルの**相対順序**だけを写せば階層は読める(絶対量を字下げに直すと4スペース派で暴れる)。
   */
  | {
      kind: "bullet";
      marker: string;
      depth: number;
      /** 番号付き箇条書きだけが持つ。表示側が中黒の字面を再解釈しないための確定情報 */
      ordered?: true;
      /** GFMのタスクリストだけが持つ状態。通常の箇条書きではキー自体を持たない */
      checked?: boolean;
      /**
       * 複数行に書かれたHTMLのリスト(`<ul>` `<li>`)から作った項目だけが持つ。
       * こちらの `depth` は**入れ子の深さそのもの**(字下げの順位ではない)で、番号付きの `marker` は
       * **項目の並びから振った値** ── 描画差分は深さを比べ、番号は比べない。
       */
      html?: true;
      tokens: InlineToken[];
    }
  /**
   * 本文にインラインで書かれた `<svg>…</svg>`。**中身はテキストのまま運び、図にするのは描く側**。
   *
   * **生のHTMLをDOMへ差し込むためのものではない**(`v-html` を導入しない線は変えない)。
   * TSUZURAの描画差分は図にせず、ソースの文字として描く(`MarkdownDiffFace.vue`)。
   *
   * `text` は**開きの行から閉じの行まで原文のまま**。整形も属性の除去もしない
   * ── 図は書かれたとおりに出るのが正しく、削った結果が図に出ると原文と食い違う。
   */
  | { kind: "svg"; text: string }
  /**
   * ```` ```mermaid ```` のフェンス。**中身は図の原文のまま運び、図にするのは描く側**
   * (`MermaidFigure.vue`)。`svg` ブロックと同じ契約で、違うのは**SVGを作るのがPeleか本文か**だけ。
   *
   * **閉じたフェンスだけがここへ来る**。閉じないまま尽きたものは `code` へ落ちる
   * ── 途中で切れた図は描けないので、字で見せるほうが直せる。
   * 描画に失敗した図も描く側がコードブロックへ縮退させる。
   */
  | { kind: "mermaid"; text: string }
  /**
   * テーブル。**コンテナを描く判断を持ち込む唯一のブロック**。
   * 区切り行つきのものだけを表にする(実際の文書の表はほぼすべて区切り行を持つ)。
   *
   * **ブロックパーサは導入しない**。`quote` とまったく同じ「連続する行を1ブロックにまとめる」
   * 形で、セルの中身は `inlineTokens` を通すだけ(リンク・画像・装飾がセル内でも効く)。
   *
   * `header` は区切り行より前の行、`rows` は後の行。**列数は行ごとに揃える**
   * (不揃いの行は、足りないセルを空で埋めて余りは捨てない)。
   */
  | { kind: "table"; header: TableRow[]; rows: TableRow[] }
  /**
   * admonition / callout。**MkDocsの `!!! type "題"` と
   * Obsidianの `> [!type] 題` を同じコンテナで描く** ── 書かれ方の違いは画面に出さない。
   *
   * **中の箇条書き・コードブロックもコンテナとして描く**。引用(`quote`)が越えなかった線
   * (「中のコンテナは描かない」)を、ここだけ越える ── callout は「囲いの中に一段の文書を書く」
   * ための記法で、中身が箇条書きなのは例外ではなく普通の使われ方だから。
   * 本文は深さを数えながら再帰する。脚注定義の本文ではcalloutを認識しない。
   *
   * - `type` は**小文字化した種別の字面をそのまま**運ぶ。文書ごとの
   *   独自の種別も落とさない ── 色を当てるかは描く側の判断で、
   *   **語彙に無いものは汎用のコンテナへ縮退**する
   * - `title` は**題が書かれたときだけ**持つ。書かれていなければ描く側が種別名を薄く出す
   *   ── 種別名を `title` へ入れて渡すと、**書かれていない字**が本文として差分に乗る
   */
  | CalloutBlock;

/** 解析と描画で共有する、引用・callout合計の保護上限。 */
export const MAX_CONTAINER_DEPTH = 32;

export type QuoteBlock =
  | { kind: "quote"; lines: InlineToken[][]; blocks?: never }
  | { kind: "quote"; blocks: QuoteChild[]; lines?: never };
export type QuoteChild = { kind: "line"; tokens: InlineToken[] } | QuoteBlock | CalloutBlock;
export type CalloutBlock = {
  kind: "callout";
  type: string;
  title?: InlineToken[];
  blocks: MessageBlock[];
};

/** テーブルの1行。セルごとの行内トークン列 */
export type TableRow = InlineToken[][];

/**
 * テーブルの区切り行(`|---|---|`)。
 *
 * **この行自体は情報を1文字も持たない**ので出力には残さないが、**テーブルの境界として使う**
 * ── これがあることが「テーブルとして描いてよい」の唯一の根拠(`|` の行を無条件にコンテナへ入れると、
 * 表のつもりでない行まで潰れて読めなくなる方向へ倒れる)。
 */
const TABLE_RULE = /^\s*\|[\s:|-]+\|\s*$/;

/**
 * テーブルの行らしき行。**`|` で始まり `|` で終わるだけ**を候補にする。
 * 誤爆対策の本体はここではなく**区切り行の有無**(`TABLE_RULE`)で、
 * 満たさなかった連なりは**従来どおり地の文**へ戻す。
 */
const TABLE_ROW = /^\s*\|.*\|\s*$/;

/**
 * インラインSVGの開き。**行頭に置かれたものだけ**(`^`)を図の始まりとして拾う。
 *
 * 字下げを許すと、**他のHTMLの中に入れ子で書かれた `<svg>`** まで単独の図として切り出す
 * ことになる ── `<div>` の中の `<img src="data:…<svg …>">` のような形は、行の途中に `<svg` が出る(囲みの外へ引きずり出すとコンテナが壊れる)。
 * **本文へ図として貼られた `<svg>` は行頭から始まる**ので、そこだけを見る。
 *
 * `<svg[\s>]` と直後を要求するのは、`<svgfoo>` のような別のタグを食わないため。
 */
const SVG_OPEN = /^<svg[\s>]/i;

/** インラインSVGの閉じ。**同じ行に在ってもよい**(1行で書かれたSVGも1ブロックになる) */
const SVG_CLOSE = /<\/svg\s*>/i;

/**
 * コードフェンスの開始。**長さと言語指定の両方を取る**。
 *
 * 3個決め打ちだった頃は、` ````markdown ` で開いたブロックが**開きを3個として記録**し、
 * 中の ` ``` ` で途中終了、本来の閉じ ` ```` ` が**新しいフェンスの開始**として拾われて
 * **以降の本文を全部飲み込んでいた**。
 *
 * **`mermaid` だけはコンテナの種類そのものを決める** ── 中身が図なのか字なのかは言語指定にしか書かれていない。
 * **`diff` / `patch` は描き方だけを決める**(コードブロックのまま行を塗り分ける)。他の言語は捨てる。
 * TSUZURA: 写した元が投稿のコンテナにしていた `slack` は、コードブロックのまま描く。
 */
const FENCE_OPEN = /^\s*(`{3,}|~{3,})[ \t]*([^\s`]*)/;

/** 図のコンテナで描くフェンスの言語指定。**この語だけ**を見る(大小は問わない) */
const MERMAID_INFO = /^mermaid$/i;
const DIFF_INFO = /^(diff|patch)$/i;

/**
 * 開いているフェンス。**閉じるには同じ文字がN個以上要る**ので、記号だけでなく長さを持つ。
 *
 * `container` は「閉じたときにどのコンテナへ落とすか」を決めるので、開いた時点の言語指定として持つ
 * ── **閉じの行には何も書かれていない**(CommonMarkの規則で、閉じは記号だけ)。
 *
 * `lang` はコードブロックへ落ちたときの描き方。**閉じないまま尽きても運ぶ** ── 途中で切れた差分でも、
 * 書かれた行の塗り分けは正しい。
 */
type OpenFence = {
  char: string;
  length: number;
  container: "mermaid" | null;
  lang: "diff" | null;
};

const fenceContainer = (info: string): OpenFence["container"] =>
  MERMAID_INFO.test(info) ? "mermaid" : null;

const fenceLang = (info: string): OpenFence["lang"] => (DIFF_INFO.test(info) ? "diff" : null);

/**
 * 閉じフェンスの候補行。**後ろは空白のみ**を要求するのがもう一つの要点
 * ── `startsWith` で見ていた頃は、**コードブロックの中の ` ```js ` を閉じとして食っていた**。
 */
const FENCE_CLOSE = /^\s*(`+|~+)\s*$/;

/** この行で `fence` が閉じるか。**同じ文字・N個以上・後ろは空白のみ**(CommonMarkの規則) */
const closesFence = (line: string, fence: OpenFence): boolean => {
  const marker = line.match(FENCE_CLOSE)?.[1];
  return !!marker && marker[0] === fence.char && marker.length >= fence.length;
};

/*
 * TSUZURA: 行の形を読む正規表現のうち、`\s+(.*)$` のように**空白の量指定子と `(.*)$` が隣り合うもの**は、
 * 明示の走査へ書き換えた(見出し・Obsidianのコールアウト・箇条書き・タスク・脚注の定義)。
 *
 * 写した元は行を `\n` で割るだけなので、CRLFの行末の `\r` が行に残る。`.` は `\r`・U+2028・U+2029 を
 * 読まないので、残りにそれがあると `$` で一致に失敗し、正規表現は空白の分け方を1つずつ変えて行末まで
 * 読み直す。1行16,384字の空白で数百ミリ秒、31行で9秒かかった。
 *
 * 結果は写した元の正規表現と同じにする(CRLFの見出しや箇条書きは、写した元と同じく記法の無い行として出す)。
 * 空白の並びを最長に取って残りを1回だけ確かめれば同じ答えになる ── 分け方を変えても `.*` の始まりが
 * 空白の中へずれるだけで、後ろの行の終わりの字はやはり残るため。
 */

/** 正規表現の `\s` と同じ字か。1字ずつ当てるので、行の長さに比例する手間で済む */
const isSpace = (char: string | undefined): boolean => char !== undefined && /\s/.test(char);

const isSpaceOrTab = (char: string | undefined): boolean => char === " " || char === "\t";

/** `from` から後ろに、`.` が読まない行の終わりの字が無いか(`(.*)$` が一致するか) */
const restIsOneLine = (text: string, from: number): boolean => {
  for (let at = from; at < text.length; at += 1) if (isLineTerminator(text[at])) return false;
  return true;
};

/**
 * `<空白の並び>(.*)$` を `from` から読み、本文の始まりを返す。空白が `min` 個未満か、
 * 本文に行の終わりの字があれば -1。空白は `space` が受ける字
 */
const spacedRest = (
  text: string,
  from: number,
  space: (char: string | undefined) => boolean,
  min: 0 | 1,
): number => {
  let at = from;
  while (at < text.length && space(text[at])) at += 1;
  if (at - from < min) return -1;
  return restIsOneLine(text, at) ? at : -1;
};

/** 写した元の `/^\s*(#{1,6})\s+(.*)$/` と同じ一致。1番目の枠は `#` の並び、2番目は本文 */
export const matchHeading = (line: string): RegExpExecArray | null => {
  let at = 0;
  while (isSpace(line[at])) at += 1;
  const hashes = at;
  while (line[at] === "#") at += 1;
  /* 7個以上は、6個の後ろに空白が要るところへ `#` が来るので一致しない */
  if (at - hashes < 1 || at - hashes > 6) return null;
  const body = spacedRest(line, at, isSpace, 1);
  return body < 0 ? null : groupsAt(0, [line, line.slice(hashes, at), line.slice(body)]);
};

/**
 * 見出しの末尾に明示されたid(`## 見出し {#hoge}`)。**末尾に置かれた形だけ**を見る。
 *
 * 中身に空白・`{}`・`#` を許さないのは、`{#` から始まる**ただの字**
 * (`{#if} を書く` のような説明文)を行き先の宣言として食わないため。
 *
 * **直前の空白は必須**。`\s*` だった頃は
 * `## テンプレート構文{#if}` の `{#if}` まで行き先の宣言と読み、**書かれた字が表示から消えていた**
 * ── 採用している記法は `見出し {#id}` の形なので、字に貼り付いた `{#…}` は地の文として残す。
 *
 * TSUZURA: 写した元の正規表現 `/\s+\{#([^\s{}#]+)\}$/` と同じ形を、末尾から1回だけ読んで探す。
 * 正規表現のままだと、末尾の形が合わない長い空白の並び(`# x` +空白11万個+ `a`)で、空白の
 * 位置ごとに行末まで読み直して数秒かかった。
 */
const HEADING_ID_BODY = /^[^\s{}#]+$/;

/** 見出しの字を、**表示する字**と明示idへ割る。id が無ければ字はそのまま */
const headingParts = (text: string): { text: string; id?: string } => {
  const trimmed = text.trimEnd();
  if (!trimmed.endsWith("}")) return { text };
  const open = trimmed.lastIndexOf("{#");
  const id = open < 0 ? "" : trimmed.slice(open + 2, -1);
  if (!HEADING_ID_BODY.test(id)) return { text };
  /* 直前の空白の並びの頭までを外す(正規表現の `\s+` が最も左から一致するのと同じ) */
  let start = open;
  while (start > 0 && /\s/.test(trimmed[start - 1] ?? "")) start -= 1;
  return start === open ? { text } : { text: trimmed.slice(0, start), id };
};

/** 引用行かどうか。**行頭の空白は許す**(箇条書きの中に置かれた引用も拾う) */
const QUOTE_LINE = /^\s*>/;

/** 外側1段だけ剥がす。直後の空白は1文字まで、残りは本文の字下げ。 */
const QUOTE_OUTER = /^\s*>\s?/;

/**
 * MkDocsのadmonitionの開き(`!!! warning "推定を含む"`)。
 *
 * **行頭 + 空白 + ASCIIの種別名**を要求するのが誤爆対策の本体。本文には
 * 「すごい!!!」のように**感嘆符で終わる行**があるが、`!!!` の直後に空白が要るので
 * 行末の `!!!` は拾わず、`!!!!` も(4本目が空白でないので)拾わない。
 *
 * 題は `"…"` か `'…'` の**引用符つきだけ**を受ける。MkDocsは種別のあとに追加のクラス名を
 * 並べられる(`!!! note inline end`)が、そこまで受けると**題として書かれていない字**を
 * 落とすか題に混ぜるかの二択になる ── **形が合わなければコンテナにせず地の文へ戻す**
 * (`!!!` の行がそのまま字として残るだけで、読めなくなる側へは倒れない)。
 */
const MKDOCS_CALLOUT = /^!!!\s+([A-Za-z][\w-]*)(?:\s*(?:"([^"]*)"|'([^']*)'))?$/;

/**
 * MkDocsの開きの行を読む。TSUZURA: 写した元は `\s*(…)?\s*$` で末尾の空白を2つの `\s*` に
 * 割り振り直し、空白の後ろに字が残る長い行(`!!! note` +空白11万個+ `a`)で数秒かかった。
 * 末尾の空白を先に落とし(`\s` と `trimEnd` が落とす字は同じ)、残りは題の前の `\s*` 1つで読む。
 */
const mkdocsCallout = (line: string): RegExpMatchArray | null =>
  line.startsWith("!!!") ? line.trimEnd().match(MKDOCS_CALLOUT) : null;

/**
 * MkDocsのadmonitionの本文。**4スペースかタブ1つの字下げ**(MkDocsの規則そのまま)。
 *
 * 1〜3スペースまで許すと、`!!!` の行の後ろにたまたま続いた字下げの行
 * (箇条書きの続き・引用の中身)までコンテナへ引き込む。**コンテナの外にあるべき行を飲み込む**のは
 * 拾い漏れより害が大きいので、書かれ方の規則どおりに絞る。
 */
const MKDOCS_BODY = /^(?:\t| {4})/;

/**
 * Obsidianのcalloutの頭(`> [!warning] 推定を含む`)。**引用マーカーを剥がした1行目**に当てる。
 *
 * `[+-]` は折り畳みの指定(`> [!note]-`)。**畳んだ状態は再現しない**ので記号だけ落とす
 * ── 差分は読み比べるもので、畳みの操作を持ち込む場所ではない。
 */
export const matchObsidianCallout = (line: string): RegExpExecArray | null => {
  /* 写した元の `/^\[!([^\]\s]+)\]([+-])?(?:\s+(.*))?$/` と同じ一致。枠は種類・折りたたみ・題 */
  if (!line.startsWith("[!")) return null;
  let at = 2;
  while (at < line.length && line[at] !== "]" && !isSpace(line[at])) at += 1;
  if (at === 2 || line[at] !== "]") return null;
  const type = line.slice(2, at);
  at += 1;
  const fold = line[at] === "+" || line[at] === "-" ? line[at] : undefined;
  if (fold) at += 1;
  const title = spacedRest(line, at, isSpace, 1);
  if (title >= 0) return groupsAt(0, [line, type, fold, line.slice(title)]);
  /* 題が無ければ行がそこで終わっていること。折りたたみの記号を外しても、その記号で `$` が外れる */
  return at === line.length ? groupsAt(0, [line, type, fold, undefined]) : null;
};

/**
 * 箇条書きの行。**記号の後ろに空白を要求する**のが誤爆対策の本体で、
 * これが無いと水平線(`---`)や強調(`**太字**`)の行を項目として食う。
 */
export const matchBullet = (line: string): RegExpExecArray | null => {
  /* 写した元の `/^([ \t]*)([-*+]|\d{1,9}[.)])[ \t]+(.*)$/` と同じ一致。枠は字下げ・記号・本文 */
  let at = 0;
  while (isSpaceOrTab(line[at])) at += 1;
  const start = at;
  const mark = line[at];
  if (mark === "-" || mark === "*" || mark === "+") at += 1;
  else {
    while (at < line.length && (line[at] ?? "") >= "0" && (line[at] ?? "") <= "9") at += 1;
    /* 10桁以上は、9桁の後ろに `.`・`)` が要るところへ数字が来るので一致しない */
    if (at - start < 1 || at - start > 9 || (line[at] !== "." && line[at] !== ")")) return null;
    at += 1;
  }
  const body = spacedRest(line, at, isSpaceOrTab, 1);
  return body < 0
    ? null
    : groupsAt(0, [line, line.slice(0, start), line.slice(start, at), line.slice(body)]);
};

/**
 * GFMのタスクリスト記号。箇条書きの本文先頭だけで解釈し、`]` の後ろには空白か行末を要求する。
 * `- [x]本文` までチェックボックスにすると、ただの角括弧表記から文字を消してしまうため。
 */
export const matchTaskCheckbox = (body: string): RegExpExecArray | null => {
  /* 写した元の `/^\[([ xX])\](?:[ \t]+(.*))?$/` と同じ一致。枠は印・本文 */
  const mark = body[1];
  if (body[0] !== "[" || (mark !== " " && mark !== "x" && mark !== "X") || body[2] !== "]")
    return null;
  const rest = spacedRest(body, 3, isSpaceOrTab, 1);
  if (rest >= 0) return groupsAt(0, [body, mark, body.slice(rest)]);
  return body.length === 3 ? groupsAt(0, [body, mark, undefined]) : null;
};

/**
 * `/^ {0,3}\[\^([^[\]\s]+)\]:[ \t]*(.*)$/` と同じ一致。枠は名前・本文。
 *
 * TSUZURA: 名前に `[` を含む行は定義にしない。写した元は定義の名前に `[` を許すが、参照(`INLINE` の脚注)は
 * 許さないので、`[^a[b]: 本文` は参照できない定義として文書の末尾へ回っていた。名前の字の規則を参照とそろえる。
 * GFMも脚注の名前に括弧を許さない
 */
export const matchFootnoteDefinition = (line: string): RegExpExecArray | null => {
  let at = 0;
  while (at < 3 && line[at] === " ") at += 1;
  if (line[at] !== "[" || line[at + 1] !== "^") return null;
  const name = at + 2;
  at = name;
  while (at < line.length && line[at] !== "]" && line[at] !== "[" && !isSpace(line[at])) at += 1;
  if (at === name || line[at] !== "]" || line[at + 1] !== ":") return null;
  const body = spacedRest(line, at + 2, isSpaceOrTab, 0);
  return body < 0 ? null : groupsAt(0, [line, line.slice(name, at), line.slice(body)]);
};

/** 記号の箇条書きは中黒へ。**番号付きは原文のまま**(番号は書き手が意味を持たせている) */
const BULLET_MARK = "•";

/** 行頭インデントの幅。タブは4文字ぶんとして数える(混在しても順序さえ保てればよい) */
const indentWidth = (indent: string): number =>
  [...indent].reduce((width, char) => width + (char === "\t" ? 4 : 1), 0);

/** http/httpsのリンク。TSUZURAのGitビューでは遷移させず、リンクの見た目だけを写す。 */
const HTTP_URL = /^https?:\/\//i;

/**
 * リンクとして開いてよいURLか。**http/https 以外は `null`**
 * (= リンクにせず文字のまま出す)。
 *
 * `[text](javascript:…)` は本文に書けてしまうので、**この関門が唯一の防壁**になる
 * (Vueの `:href` はスキームを検査しない)。裸URLの検出は正規表現の時点で同じ2つしか
 * 拾わないが、`[text](url)` の url は本文の任意文字列なのでここを必ず通す。
 */
const safeHref = (url: string): string | null => (HTTP_URL.test(url) ? url : null);

/** HTTP(S) URLが画像拡張子を指すか。query/hashは拡張子判定から外す。 */
const imageHttpTarget = (value: string): ImageTarget | null => {
  if (!HTTP_URL.test(value)) return null;
  try {
    return isImageFile(new URL(value).pathname) ? { source: "url", href: value } : null;
  } catch {
    return null;
  }
};

/** TSUZURA: フォルダを伴わない画像の名前。空白・`:`・`/`・`\`・`#`・`?`・制御文字を含まない */
const BARE_IMAGE_NAME = /^[^\s:/\\#?\x00-\x1f\x7f]+$/;

/** Markdown destinationを画像の取得先へ。相対パスはMarkdownのフォルダ基準。 */
const imageMarkdownTarget = (value: string, embed = false): ImageTarget | null => {
  const remote = imageHttpTarget(value);
  if (remote) return remote;
  /*
   * TSUZURA: フォルダを伴わない名前(`![説明](logo.png)`)も画像にする。写した元の `parseSourceRef` は
   * 地の文と見分けるためにフォルダを求めるが、`![…](…)` は画像を貼るための記法なので、その曖昧さが無い
   * (`![[logo.png]]` を画像にするのと同じ理由)。空白・`:`・制御文字を含む行き先は従来どおり画像にしない。
   * リンク(`[文](logo.png)`)は写した元のまま、押せないリンクとして読む
   */
  const source =
    parseSourceRef(value) ??
    (embed && BARE_IMAGE_NAME.test(value)
      ? { path: value, line: null, scope: "relative" as const }
      : null);
  if (!source || source.line !== null || !isImageFile(source.path)) return null;
  return {
    source: "path",
    path: source.path,
    scope: source.scope === "absolute" ? "absolute" : "cwd",
  };
};

/**
 * Markdownリンクの行き先が**ファイルを指すつもりの字面**か(`plainLink` の門)。
 *
 * ここまで来るのは、画像でもURLでもパスの形でもなかった行き先だけ
 * ── 拾わなければ**原文の記法がそのまま本文に出る**ので、誤爆と拾い漏れの重さが
 * 他のトークンと逆になる(偽リンクではなく、リンクの体裁が崩れる側)。それでも
 * **文になっているものは拾わない**:
 *
 * - 空白を含むもの … `[T any](path string, records []T)` のような、記法に見えるだけの地の文
 * - `:` を含むもの … `mailto:` / `spotify:` などスキーム付きの行き先(解決しない、とは別の話)
 * - **英字の拡張子で終わらないもの** … `(agent)` `(v0.1.0)` `(2023.1)` を落とす
 *   (数字で終わる形はバージョン番号で、ファイル名ではない)
 *
 * **見るのは `#見出し` を落とした後のパス**。`連絡先.md#contact-type` は
 * 拡張子で終わらないのでこの門を落ちていて、**記法が原文のまま本文に出ていた**。
 */
const UNRESOLVED_LINK = /^[^\s:]*\.[A-Za-z]{1,8}$/;

/**
 * wikilink埋め込みの `|` の後ろ。**Obsidianではここは寸法**(`24` / `24x24`)で、
 * aliasではない ── 数字の形に合わないものは表示文字として扱う(素直な縮退)。
 */
const EMBED_SIZE = /^(\d+)(?:x(\d+))?$/;

/** `~~取り消し~~`。**`~` は1文字でも意味を持たない**ので、2つ揃った対だけを見る */
const DEL = /~~([^~\n]+)~~/;

/**
 * 装飾の**内側**を平文へ均す。入れ子は外側だけ効かせ、内側の記号は剥がす(1段まで)。
 *
 * 既存の `stripInlineMarkdown` をそのまま当てる ── 内側で必要なのは「記号を消す」ことだけで、
 * 二段目の装飾を描く要件は無い(`**`code`**` は太字の中に等幅を入れずに太字で描く)。
 *
 * **`~~` の除去だけはここで足す**。`stripInlineMarkdown` は shared の関数で、
 * ほかの表示箇所も通る関数なので、あちらへ足すとこの機能の対象外まで表示が変わる。
 */
const inner = (text: string): string =>
  stripInlineMarkdown(text).replace(new RegExp(DEL.source, "g"), "$1");

/**
 * 裸URLの末尾に食い込んだ句読点を切り離す。
 *
 * 「URLです。」「(https://… )」のような書き方は普通にあるので、末尾の句読点まで
 * リンクに含めると**開けないURL**になる。**切り離した文字は落とさず地の文へ戻す**。
 */
const URL_TAIL = new Set(".,;:!?、。)]】」』");

/**
 * 末尾の句読点の長さ。TSUZURA: 写した元の `/[.,;:!?、。)\]】」』]+$/` と同じ範囲を末尾から数える。
 * 正規表現のままだと、句読点が長く続いたあとに字がある裸URL(`https://x/` + `.` 11万個 + `a`)で、
 * 句読点の位置ごとに末尾まで読み直して数秒かかった。
 */
const urlTailLength = (url: string): number => {
  let at = url.length;
  while (at > 0 && URL_TAIL.has(url[at - 1] ?? "")) at -= 1;
  return url.length - at;
};

/**
 * コードスパンの中身が**まるごと1つのURL**か。**http/https だけ**(`safeHref` と同じ2つ)。
 *
 * - 空白を含むものは拾わない … `curl https://…` はコマンドで、URLはその一部
 * - `< > { } …` を含むものは拾わない … `https://…/tags/<version>` `https://…/{id}` は
 *   書き方の雛形で、押しても開けない。`…` は途中を省いたURL
 * - 地の文と違って**末尾の句読点を切らない** … 囲みが境界を決めているので、
 *   `)` で終わるURL(Wikipediaの曖昧さ回避など)もそのまま開ける
 * - `'` は拾う … 地の文では引用符として境界になるが、ここでは囲みが境界を決めている
 *   (`…/wiki/Schrödinger's_cat`)
 */
const CODE_SPAN_URL = /^https?:\/\/[^\s<>"`{}…]+$/i;

/**
 * コードスパンの中身を `url` にしてよいか。形(`CODE_SPAN_URL`)に加えて**URLとして解析できること**を要る
 * ── 形だけだと `https://?q=abc`(ホストが無い)や `https://example.com:99999/a`(ポートが範囲外)が
 * **押しても開けないリンク**になる。`text` と `href` は原文のまま運ぶ。
 */
const isCodeSpanUrl = (text: string): boolean => {
  if (!CODE_SPAN_URL.test(text)) return false;
  try {
    return new URL(text).hostname !== "";
  } catch {
    return false;
  }
};

/**
 * コードスパン1つをトークンへ。まるごと1つのURLだけを `url` にし、ほかは `code` のまま。
 *
 * TSUZURA: 写した元はここで、自分の画面で開くためのトークン(コミットhash・ノート・画像など)を
 * 拾っていた。TSUZURAの差分には開く先が無いので外した。
 */
const codeToken = (text: string): InlineToken =>
  isCodeSpanUrl(text) ? { kind: "url", text, href: text } : { kind: "code", text };

/**
 * wikilinkのトークン。`target` は `[[…]]` の中身、`text` は画面に出す文字(aliasがあればalias)。
 *
 * **埋め込み(`![[…]]`)はリンクにしない**。あれは画像を貼る記法で、よく現れるのは
 * `![[icon-face.webp|24x24]]` のようなサイズ指定つきの画像 ── リンクにすると
 * **「24x24」という文字が押せる**という、本文にも行き先にも無い偽リンクになる。
 */
const wikilinkToken = (line: string, at: number, target: string, text: string): InlineToken => {
  /* `#見出し` も `#^ブロック` も同じ区切りで落ちる。前後の空白は行き先からだけ取る */
  const { path, anchor } = splitAnchor(target);
  const file = path.trim();
  return line[at - 1] === "!" || file === ""
    ? { kind: "text", text }
    : { kind: "wikilink", text, file, ...(anchor === null ? {} : { fragment: anchor }) };
};

/*
 * 行内の走査は**1本の正規表現で左から1度だけ**行う。個別に replace を重ねると、
 * 先に置換した結果を後段が食う(`plainComment` が平文だから許されていた形で、
 * トークンには持ち込めない)。並びがそのまま優先順位:
 *
 *   コードスパン → wikilink → markdownリンク → 裸URL → 太字 → 斜体 → 取り消し線 → 脚注
 *
 * `<br>` とリストのタグは最後に置く。他の規則とは**開始文字が被らない**(`<` で始まるのはこの2つだけ)ので
 * 並びが争いにならず、**コードスパンの中に書かれた `<br>` や `<ul>` は字のまま**残る。
 * 逆に装飾の内側(`**a<br>b**`)は届かない ── 装飾は入れ子のトークン列を持たない契約で、
 * 内側から拾うのはHTTP(S)のMarkdownリンクだけ。
 *
 * **コードスパンが最優先**なのは、コードの中の記号を装飾として解釈しないため
 * (`` `[a](b)` `` はリンクではなくコード)。裸URLをmarkdownリンクより後に置くのは、
 * `[text](url)` の url を単独URLとして拾わせないため。
 *
 * TSUZURA: 走査を線形に保つため、写した元から3つ変えた。写した元は閉じない `[` が続く1行
 * (`[[[[…` や `[x](` の繰り返し)や長いバッククォートの連続で、開きの位置ごとに行末まで
 * 読み直して二乗の時間がかかった(Nodeで64,000字が数秒)。
 * - 括弧の中身は**開きの位置から次の `[` か `]` までしか読まない**。括弧の中に `[` を書いた形は
 *   リンクにならず、内側の `[…](…)` がリンクになる(CommonMarkと同じ向き)
 * - コードスパンは正規表現から外し、写した元の正規表現と同じ結果を `codeSpanFinder` が線形に探す
 * - Markdownの画像とリンクも正規表現から外し、`markdownLinkFinder` が線形に探す。
 *   行き先は写した元と同じく `)` か空白の手前まで読む(`?q[]=1` の `]` も行き先に入る)
 *
 * 外した規則の番号の枠は、照合の結果を同じ番号で返すために空けておく(`(?!)` は決して一致しない)。
 * 同じ位置で複数の規則が一致したときは、写した元の並びのとおり番号の小さい規則を採る(`inlineMatcher`)。
 */
const THROUGH_LINK = [
  /(?!)()()/, // 1,2: コードスパンの枠(`codeSpanFinder` が埋める)
  /(?!)()()/, // 3,4: Markdown画像の枠(`markdownLinkFinder` が埋める)
  /!\[\[([^[\]\n]+)\]\]/, // 5: Obsidian画像埋め込み
  /\[\[([^[\]|\n]+)\|([^[\]\n]+)\]\]/, // 6,7: wikilink(alias付き)
  /\[\[([^[\]\n]+)\]\]/, // 8: wikilink
  /(?!)()()/, // 9,10: markdownリンクの枠(`markdownLinkFinder` が埋める)
];
const INLINE = new RegExp(
  [
    ...THROUGH_LINK,
    /(https?:\/\/[^\s<>"'`\])]+)/, // 11: 裸URL。スキームは `safeHref` と同じ2つ
    /\*\*([^*\n]+)\*\*/, // 12: 太字
    /\*([^*\n]+)\*/, // 13: 斜体
    DEL, // 14: 取り消し線
    /\[\^([^[\]\s]+)\]/, // 15: 脚注。解決は文書全体を読んだ後
    /(<[bB][rR]\s*\/?>)/, // 16: `<br>`。**字ではなく改行**として出す
    /<(\/?)([uU][lL]|[oO][lL]|[lL][iI])>/, // 17,18: リストのタグ。属性つきは拾わない(`html-list.ts`)
  ]
    .map((r) => r.source)
    .join("|"),
  "g",
);

/**
 * `.` が越えない行の終わりの記号。`\n` も入れる ── 複数行のHTMLリストは行を `\n` でつないで
 * から走査するので、コードスパンが項目をまたがないようにする
 */
const isLineTerminator = (char: string | undefined): boolean =>
  char === "\n" || char === "\r" || char === " " || char === " ";

type CodeSpanMatch = { index: number; whole: string; open: string; code: string };

/**
 * 写した元のコードスパンの正規表現 `` /(`+)(.+?)\1(?!`)/ `` と**同じ一致**を、左から線形に探す。
 *
 * 正規表現のままだと、長さ m の連続の頭で開きの長さを m から1つずつ縮め、そのたびに行末まで
 * 閉じを探すので、バッククォートだけの64,000字で1秒近くかかった。結果は次の規則で決まるので、
 * 連続の位置と長さを1回数えれば足りる(開きの長さ k は、一致する中で最も長いもの):
 * - 開きの連続の残りが `2k + 1` 以上なら、**同じ連続の中で閉じる**(末尾の k 個が閉じ)
 * - そうでなければ、**後ろの最初の長さ k 以上の連続の末尾 k 個**が閉じ。間に行の終わりの記号があれば届かない
 * - 開きの頭で一致しなければ、同じ連続の途中から始めても一致しない(残りが短くなるだけ)
 *
 * 閉じの連続を探す歩みだけは予算に計上する(`spendDiffWork`)。
 * 返す関数は `from` を増やしながら呼ぶ前提。specが写した元の正規表現と突き合わせるので公開する。
 */
export const codeSpanFinder =(line: string): ((from: number) => CodeSpanMatch | null) => {
  const starts: number[] = [];
  const ends: number[] = [];
  const segments: number[] = [];
  let segment = 0;
  for (let at = 0; at < line.length; ) {
    if (line[at] === "`") {
      starts.push(at);
      while (line[at] === "`") at += 1;
      ends.push(at);
      segments.push(segment);
      continue;
    }
    if (isLineTerminator(line[at])) segment += 1;
    at += 1;
  }
  const count = starts.length;
  const length = (run: number): number => (ends[run] ?? 0) - (starts[run] ?? 0);
  /** その連続から後ろ、同じ区間(行の終わりの記号で切れない範囲)で最も長い連続 */
  const longest: number[] = new Array(count).fill(0);
  for (let run = count - 1; run >= 0; run -= 1) {
    const same = run + 1 < count && segments[run + 1] === segments[run];
    longest[run] = Math.max(length(run), same ? (longest[run + 1] ?? 0) : 0);
  }
  let run = 0;
  let found: CodeSpanMatch | null | undefined;
  return (from) => {
    if (found === null || (found !== undefined && found.index >= from)) return found;
    while (run < count && (ends[run] ?? 0) <= from) run += 1;
    for (; run < count; run += 1) {
      const open = Math.max(starts[run] ?? 0, from);
      const rest = (ends[run] ?? 0) - open;
      const same = run + 1 < count && segments[run + 1] === segments[run];
      const inside = Math.floor((rest - 1) / 2);
      const size = Math.max(Math.min(rest, same ? (longest[run + 1] ?? 0) : 0), inside);
      if (size < 1) continue;
      let close = (ends[run] ?? 0) - size;
      if (size > inside) {
        let next = run + 1;
        while (length(next) < size) next += 1;
        spendDiffWork(next - run);
        close = (ends[next] ?? 0) - size;
      }
      found = {
        index: open,
        whole: line.slice(open, close + size),
        open: line.slice(open, open + size),
        code: line.slice(open + size, close),
      };
      return found;
    }
    found = null;
    return found;
  };
};

/**
 * `pattern`(1・2番目がコードスパンの枠の正規表現)と `codeSpanFinder` を合わせ、
 * `from` から最も左の一致を、正規表現1本と同じ番号の枠で返す。
 *
 * 前に探した結果が `from` より右にあれば使い回す。手前の位置は一致しないと確かめ済みなので、
 * 各位置を1度しか調べない。
 */
const inlineMatcher = (
  text: string,
  pattern: RegExp,
): ((from: number) => RegExpExecArray | null) => {
  const finders: ((from: number) => RegExpExecArray | null)[] = [];
  if (text.includes("`")) {
    const find = codeSpanFinder(text);
    finders.push((from) => {
      const span = find(from);
      return span && groupsAt(span.index, [span.whole, span.open, span.code]);
    });
  }
  if (text.includes("](")) finders.push(markdownLinkFinder(text));
  let found: RegExpExecArray | null | undefined;
  return (from) => {
    if (found === undefined || (found !== null && found.index < from)) {
      pattern.lastIndex = from;
      found = pattern.exec(text);
    }
    let best = found;
    for (const find of finders) {
      const match = find(from);
      if (!match) continue;
      if (
        best === null ||
        match.index < best.index ||
        (match.index === best.index && firstGroup(match) < firstGroup(best))
      )
        best = match;
    }
    return best;
  };
};

/** 正規表現の結果と同じ形の配列を作る。`groups` は0番目(一致した字)から並べる */
const groupsAt = (index: number, groups: (string | undefined)[]): RegExpExecArray => {
  const match = groups as unknown as RegExpExecArray;
  match.index = index;
  return match;
};

/** 一致した規則の番号(値のある最初の枠)。同じ位置で一致した規則は、番号の小さい方が写した元の並びで先 */
const firstGroup = (match: RegExpExecArray): number => {
  for (let group = 1; group < match.length; group += 1) if (match[group] !== undefined) return group;
  return match.length;
};

/**
 * Markdownの画像 `![…](…)`(3・4番目の枠)とリンク `[…](…)`(9・10番目の枠)を、左から線形に探す。
 * 写した元の正規表現の行き先 `(<[^<>\n]*>|(?!<)[^)\s]*)\)` と同じ形を読む。
 *
 * 正規表現のままだと、閉じない `[x](` が続く1行で、開きの位置ごとに行き先を行末まで読み直す。
 * 「次の `)` か空白」「次の `[`・`]`・改行」「次の `<`・`>`・改行」の位置を末尾から1回ずつ数えておけば、
 * 開きの位置ごとの判定は定数回で済む。返す関数は `from` を増やしながら呼ぶ前提。
 */
const markdownLinkFinder = (text: string): ((from: number) => RegExpExecArray | null) => {
  const length = text.length;
  const nextParen = new Int32Array(length + 1).fill(length);
  const nextBracket = new Int32Array(length + 1).fill(length);
  const nextAngle = new Int32Array(length + 1).fill(length);
  for (let at = length - 1; at >= 0; at -= 1) {
    const char = text[at] ?? "";
    nextParen[at] = char === ")" || /\s/.test(char) ? at : (nextParen[at + 1] ?? length);
    nextBracket[at] =
      char === "[" || char === "]" || char === "\n" ? at : (nextBracket[at + 1] ?? length);
    nextAngle[at] = char === "<" || char === ">" || char === "\n" ? at : (nextAngle[at + 1] ?? length);
  }
  spendDiffWork(length);
  /** `[` の位置 `open` から読んだリンクの終わり(閉じの `)` の次)と行き先。合わなければ `null` */
  const read = (open: number): { label: string; destination: string; end: number } | null => {
    const close = nextBracket[open + 1] ?? length;
    if (text[close] !== "]" || text[close + 1] !== "(") return null;
    const start = close + 2;
    let end: number;
    if (text[start] === "<") {
      end = (nextAngle[start + 1] ?? length) + 1;
      if (text[end - 1] !== ">" || text[end] !== ")") return null;
    } else {
      end = nextParen[start] ?? length;
      if (text[end] !== ")") return null;
    }
    return { label: text.slice(open + 1, close), destination: text.slice(start, end), end: end + 1 };
  };
  let open = text.indexOf("[");
  /*
   * TSUZURA: 見つけたリンクより手前に別の記法が続くと、記法ごとに同じ位置で呼ばれる。
   * そのたびにラベルと行き先を切り出し直さないよう、最後に返した位置の結果を使い回す
   */
  let last: { open: number; from: boolean; groups: RegExpExecArray } | null = null;
  return (from) => {
    for (; open !== -1; open = text.indexOf("[", open + 1)) {
      if (open < from) continue;
      /* 画像かどうかは `from` で変わる(`open > from` のときだけ `!` を見る)ので、それも合わせる */
      if (last?.open === open && last.from === open > from) return last.groups;
      const link = read(open);
      if (!link) continue;
      /* `!` が前にあって `from` より後ろなら、画像として1つ手前から始まる */
      const image = open > from && text[open - 1] === "!";
      const start = image ? open - 1 : open;
      const groups: (string | undefined)[] = new Array(11).fill(undefined);
      groups[0] = text.slice(start, link.end);
      groups[image ? 3 : 9] = link.label;
      groups[image ? 4 : 10] = link.destination;
      last = { open, from: open > from, groups: groupsAt(start, groups) };
      return last.groups;
    }
    return null;
  };
};

/** 行の中のコードスパンを `fill` の結果へ置き換える。行内の走査と同じ規則で探す */
const replaceCodeSpans = (line: string, fill: (span: string) => string): string => {
  if (!line.includes("`")) return line;
  const find = codeSpanFinder(line);
  let out = "";
  let cursor = 0;
  for (let span = find(0); span; span = find(cursor)) {
    out += line.slice(cursor, span.index) + fill(span.whole);
    cursor = span.index + span.whole.length;
  }
  return out + line.slice(cursor);
};

/**
 * コードスパンの中身。**前後の空白1つは落とす**(CommonMarkの規則)。
 *
 * これが無いと `` ` `code` ` `` の表示に余白が付く ── 二重で囲む書き方は
 * **中にバッククォートを置くために内側へ空白を入れる**のが定石なので、
 * 長さを見るようにした時点で対で要る。**中身が空白だけのときは落とさない**
 * (落とすと書いた文字が消える)。
 */
const codeSpanText = (text: string): string =>
  text.length > 2 && text.startsWith(" ") && text.endsWith(" ") && text.trim() !== ""
    ? text.slice(1, -1)
    : text;

/**
 * トークンと、その**表示テキストが原文のどこから来たか**(UTF-16の `[start, end)`)。
 *
 * 差分の行をrenderしてよいかを決めるために要る
 * ── renderは**原文の一部を画面から消す**ので、そこが変わった行を描くと
 * **変わったのに変わって見えない**(`[[note|alias]]` のノート名だけが変わった場合など)。
 *
 * **`from` が `null` なのは「表示と原文の対応が取れない」**という申告で、`text` が
 * 原文の連続した一部ではないことを意味する(`inner` が内側の記号を剥がした太字など)。
 * 判定側は**対応が取れないものを安全側=renderしない**へ倒す。
 */
export type TokenSpan = { token: InlineToken; from: [number, number] | null };

/**
 * 行内の走査で見つけたリストのタグ(`<ul>` `</li>` など)。**役割が決まるまでの仮置き**で、
 * 行を読み終えて対が確かめられたら、印へ変わるか字へ戻る(`resolveListParts`)。
 */
type ListTagPart = { tag: ListTagName; close: boolean; whole: string; from: [number, number] };
type ScanPart = TokenSpan | ListTagPart;

const isTagPart = (part: ScanPart): part is ListTagPart => "tag" in part;

const isBlankPart = (part: ScanPart): boolean =>
  !isTagPart(part) && part.token.kind === "text" && part.token.text.trim() === "";

const push = (spans: ScanPart[], token: InlineToken, from: [number, number] | null): void => {
  if (token.kind === "text" && token.text === "") return;
  /* 地の文が連続したら畳む(切り離した句読点が単独トークンとして残らないように) */
  const last = spans[spans.length - 1];
  if (token.kind === "text" && last && !isTagPart(last) && last.token.kind === "text") {
    /* **範囲は隣接しているときだけ繋ぐ**。`![[…]]` のように間に記号を挟む畳みがあるので、
       飛んでいたら対応を捨てる(繋ぐと消えた記号まで表示に出ていることになる) */
    const joined: [number, number] | null =
      last.from && from && last.from[1] === from[0] ? [last.from[0], from[1]] : null;
    spans[spans.length - 1] = {
      token: { kind: "text", text: last.token.text + token.text },
      from: joined,
    };
    return;
  }
  spans.push({ token, from });
};

/**
 * `text` が原文の**連続した一部そのもの**なら、その範囲を返す。**違えば `null`**。
 *
 * 装飾の内側は `inner`(= `stripInlineMarkdown`)が記号を剥がすので、
 * `**`code`**` のように内側に装飾があると原文と1文字ずつ対応しない
 * ── 探しにいって「たまたま同じ文字列」を見つけると**別の場所を指す**ので、
 * **元の位置に在ることまで確かめる**。
 */
const spanOf = (line: string, at: number, text: string): [number, number] | null =>
  text !== "" && line.startsWith(text, at) ? [at, at + text.length] : null;

/**
 * 1行を行内トークンへ割る。**行頭のインデントや箇条書き記号は地の文としてそのまま残る**
 * (`plainComment` が行頭の構造を残していたのと同じ扱い)。
 *
 * 空行は空配列。**空文字のトークンは作らない**(描く側が中身の有無で分岐せずに済む)。
 *
 * HTMLのリストのタグは、行を読み終えてから対を確かめる(`listScan`)。対にならなければ字のまま。
 */
export const inlineTokenSpans = (line: string): TokenSpan[] => {
  const { parts, roles } = listScan(line);
  return roles ? resolveListParts(parts, roles) : (parts as TokenSpan[]);
};

/**
 * 1行を走査し、リストのタグがあれば各片の役割も決める。タグが無ければ `roles` は `null`
 * (従来どおりの走査の結果がそのまま答え)。
 */
const listScan = (line: string): { parts: ScanPart[]; roles: ListRole[] | null } => {
  const parts = scanInline(line);
  if (!parts.some(isTagPart)) return { parts, roles: null };
  const raw = rawHtmlMask(line);
  const pieces: ListPiece[] = parts.map((part) =>
    isTagPart(part) && raw?.[part.from[0]] !== 1
      ? { tag: part.tag, close: part.close }
      : { blank: isBlankPart(part) },
  );
  return { parts, roles: listRoles(pieces) };
};

/** 属性を持つタグ1つ。属性の値は引用符の中に `>` や `<ol>` を含みうる */
const ATTRIBUTED_TAG =
  /<[A-Za-z][\w:-]*(?:\s+[^\s"'<>/=]+(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'<>`=]+))?)+\s*\/?>/g;
/** 中身がHTMLとして読まれない要素の名前。ASCIIの小文字で持つ */
const RAW_TEXT_NAMES = ["script", "style"] as const;

/** `name` が `at` から始まるか。正規表現の `i` と同じく、ASCIIの字だけ大文字小文字を畳む */
const startsWithAscii = (text: string, at: number, name: string): boolean => {
  if (at + name.length > text.length) return false;
  for (let index = 0; index < name.length; index += 1) {
    const code = text.charCodeAt(at + index);
    if ((code >= 65 && code <= 90 ? code + 32 : code) !== name.charCodeAt(index)) return false;
  }
  return true;
};

const isWordChar = (char: string | undefined): boolean =>
  char !== undefined && /[A-Za-z0-9_]/.test(char);

/** 開きの `>` の後ろから、最初の `</name\s*>` の後ろまで。無ければ文字列の終わり */
const rawTextEnd = (text: string, from: number, name: string): number => {
  for (let at = text.indexOf("</", from); at >= 0; at = text.indexOf("</", at + 1)) {
    if (!startsWithAscii(text, at + 2, name)) continue;
    let after = at + 2 + name.length;
    while (isSpace(text[after])) after += 1;
    if (text[after] === ">") return after + 1;
  }
  return text.length;
};

/**
 * 写した元の `/<(script|style)\b[^>]*>[\s\S]*?(?:<\/\1\s*>|$)/gi` を `matchAll` で当てたのと同じ範囲。
 *
 * TSUZURA: 正規表現のままだと、`>` の無い `<script` が続く行で、開きの位置ごとに行末まで `[^>]*` を
 * 読み直して二乗になる。開きの後ろに `>` が1つも無ければ、それより後ろの開きも閉じられないので、
 * そこで探すのをやめる。
 */
export const rawTextSpans = (text: string): [number, number][] => {
  const spans: [number, number][] = [];
  for (let open = text.indexOf("<"); open >= 0; ) {
    const name = RAW_TEXT_NAMES.find(
      (candidate) =>
        startsWithAscii(text, open + 1, candidate) &&
        !isWordChar(text[open + 1 + candidate.length]),
    );
    if (!name) {
      open = text.indexOf("<", open + 1);
      continue;
    }
    const close = text.indexOf(">", open + 1 + name.length);
    if (close < 0) break;
    const end = rawTextEnd(text, close + 1, name);
    spans.push([open, end]);
    open = text.indexOf("<", end);
  }
  return spans;
};

/**
 * リストのタグとして読まない位置(1 = 読まない)。**属性を持つタグの中**(属性の値に書かれた `<ol>` など)と、
 * **`<script>` / `<style>` の中身**。該当が無ければ `null`。
 *
 * 字のまま出す側へ倒すための目印で、HTMLを解釈するためのものではない ── 残った字は従来どおり
 * テキストとして描かれ、DOMへは入らない。コードスパンの中は行内の走査が先に字にするので、ここでは空白に伏せて数える。
 */
const rawHtmlMask = (line: string): Uint8Array | null => {
  const plain = replaceCodeSpans(line, (span) => " ".repeat(span.length));
  let mask: Uint8Array | null = null;
  for (const [from, to] of rawTextSpans(plain)) {
    mask ??= new Uint8Array(line.length);
    mask.fill(1, from, to);
  }
  for (const match of plain.matchAll(ATTRIBUTED_TAG)) {
    mask ??= new Uint8Array(line.length);
    mask.fill(1, match.index, match.index + match[0].length);
  }
  return mask;
};

/** 地の文の片側の空白を落とす。原文位置も同じだけ縮める */
const trimSpan = (span: TokenSpan, side: "start" | "end"): TokenSpan => {
  if (span.token.kind !== "text") return span;
  const text = span.token.text;
  const trimmed = side === "start" ? text.trimStart() : text.trimEnd();
  const cut = text.length - trimmed.length;
  const from: [number, number] | null =
    span.from &&
    (side === "start" ? [span.from[0] + cut, span.from[1]] : [span.from[0], span.from[1] - cut]);
  return { token: { kind: "text", text: trimmed }, from };
};

/**
 * 役割の決まった片をトークンへ。**読めたリストのタグは印へ、読めなかったタグは字へ**戻す。
 *
 * 印(`listItem` / `listEnd`)の原文位置は `null`。`break` と同じく表示に字が無いので、
 * タグそのものが変わった行は、行単位の差分の描き分けがソースへ縮退する(`diffRenderSpans`)。
 * 項目の中身の前後の空白は落とす(HTMLの描かれ方と同じく、タグの内側の空白は字にならない)。
 */
const resolveListParts = (parts: ScanPart[], roles: ListRole[]): TokenSpan[] => {
  const out: TokenSpan[] = [];
  /* 区切りの後ろに字が続くかを、閉じごとに後ろを見直さずに決めるための最後の字の位置 */
  let lastFilled = -1;
  parts.forEach((part, at) => {
    if (!isBlankPart(part)) lastFilled = at;
  });
  /* 印の直後の地の文は頭の空白を落とす */
  let trimNext = false;
  parts.forEach((part, at) => {
    const role = roles[at];
    if (isTagPart(part)) {
      /* `content` は項目の中で字のまま残したタグ(属性の値の中など) */
      if (role.role === "literal" || role.role === "content") {
        push(out, { kind: "text", text: part.whole }, part.from);
        trimNext = false;
      } else if (role.role === "item") {
        push(
          out,
          {
            kind: "listItem",
            text: "",
            depth: role.depth,
            ...(role.ordered ? { ordered: true as const } : {}),
          },
          null,
        );
        trimNext = true;
      } else if (role.role === "end") {
        /* 後ろに何も無ければ区切りは要らない(リストで行が終わる) */
        if (lastFilled > at) push(out, { kind: "listEnd", text: "" }, null);
        trimNext = true;
      }
      return;
    }
    if (role.role === "drop") return;
    let span = part;
    if (role.role === "content" && roles[at + 1]?.role !== "content") span = trimSpan(span, "end");
    if (trimNext) span = trimSpan(span, "start");
    trimNext = false;
    push(out, span.token, span.from);
  });
  return out;
};

/** 空ラベルなら行き先を表示する。山括弧は表示にも行き先にも含めない。 */
const markdownLink = (rawLabel: string, url: string, at: number) => {
  const wrapped = url.startsWith("<") && url.endsWith(">");
  const destination = wrapped ? url.slice(1, -1) : url;
  const label = inner(rawLabel);
  const from = label ? at + 1 : at + rawLabel.length + 3 + (wrapped ? 1 : 0);
  return { destination, href: safeHref(destination), label, from };
};

/* コード例や画像埋め込みの中の `[字](URL)` を拾わないよう、地の文と同じ順に読む。
 * 外側の走査中なので、現在位置を持つ INLINE 自体は使い回さない。 */
const DECOR_LINK = new RegExp(THROUGH_LINK.map((rule) => rule.source).join("|"), "g");

/** 1行を走査する。リストのタグは `ListTagPart` のまま置き、役割は呼び出し側が決める */
const scanInline = (line: string): ScanPart[] => {
  const spans: ScanPart[] = [];
  let cursor = 0;
  /* 行の長さに比例する走査の手間を予算へ計上する(`inlineMatcher` で各位置を1度だけ調べる) */
  spendDiffWork(line.length);
  /* 空白でない最後の字の後ろ。行末の `<br>` を落とす判定に使い、最初の `<br>` で1回だけ求める */
  let lastFilled: number | undefined;
  const next = inlineMatcher(line, INLINE);
  let match = next(0);
  while (match !== null) {
    /* 2つ目(空けてある枠)は開きのバッククォート列。**閉じの照合(`\1`)にしか使わない** */
    // biome-ignore format: 分割代入の穴は1行に保つ(折られると空の枠が何なのか読めなくなる)
    const [
      whole,
      ,
      code,
      imageAlt,
      imageUrl,
      embeddedWiki,
      wikiTarget,
      wikiAlias,
      wiki,
      linkText,
      linkUrl,
      bareUrl,
      strong,
      em,
      del,
      footnote,
      lineBreak,
      listClose,
      listTag,
    ] = match;
    const at = match.index;
    /* 表示テキストの出どころ。**開始位置を渡して `spanOf` に照合させる**ので、
       記号を剥がした結果が原文と食い違えば自動的に `null`(対応なし)へ落ちる */
    const put = (token: InlineToken, from: number): void =>
      push(spans, token, spanOf(line, from, token.text));
    /* 平文化すると行き先が消えるので、先に原文からリンクを取り出す。 */
    const putDecor = (text: string, decor: Decor, from: number): void => {
      let start = 0;
      const putText = (end: number) => {
        if (start === end) return;
        const raw = text.slice(start, end);
        // inner は前後を trim する。リンクと隣り合う空白は本文の一部なので残す。
        const plain =
          start === 0 && end === text.length ? inner(raw) : raw.replace(/\S(?:.*\S)?/, inner);
        put({ kind: decor, text: plain }, from + start);
      };
      if (text.includes("](")) {
        const nextLink = inlineMatcher(text, DECOR_LINK);
        for (let link = nextLink(0); link; link = nextLink(link.index + link[0].length)) {
          const rawLabel = link[9];
          // [![画像](画像URL)](行き先) は最初の ] で切れる。画像URLへ誤誘導しない。
          if (rawLabel === undefined || rawLabel.includes("![") || link[10] === undefined) continue;
          const target = markdownLink(rawLabel, link[10], from + link.index);
          const { href, label } = target;
          if (!href) continue;
          putText(link.index);
          put({ kind: "link", text: label || href, href, decor }, target.from);
          start = link.index + link[0].length;
        }
      }
      putText(text.length);
    };
    push(spans, { kind: "text", text: line.slice(cursor, at) }, [cursor, at]);

    if (code !== undefined) {
      const text = codeSpanText(code);
      /* 開きと閉じは同数なので、囲みの長さは差の半分。空白1つを落としていれば更に内側 */
      const fence = (whole.length - code.length) / 2;
      put(codeToken(text), at + fence + (text === code ? 0 : 1));
    } else if (imageUrl !== undefined) {
      const wrapped = imageUrl.startsWith("<") && imageUrl.endsWith(">");
      const destination = wrapped ? imageUrl.slice(1, -1) : imageUrl;
      const target = imageMarkdownTarget(destination, true);
      if (target) {
        /* altは空でもよい。失敗時の縮退表示には行き先を使う */
        put({ kind: "imageEmbed", text: inner(imageAlt ?? "") || destination, ...target }, at + 2);
      } else push(spans, { kind: "text", text: whole }, [at, at + whole.length]);
    } else if (embeddedWiki !== undefined) {
      const [rawPath, rawAlias] = embeddedWiki.split("|", 2);
      const imagePath = (rawPath ?? "").trim();
      const size = EMBED_SIZE.exec((rawAlias ?? "").trim());
      /* 寸法指定は表示文字ではない。**その場合の字は書かれたファイル名**へ戻す */
      const text = (size ? imagePath : (rawAlias ?? imagePath)).trim();
      /*
       * **ディレクトリを伴わない短縮形も画像にする**(`![[radar-chart.svg]]`)。
       *
       * コードスパンのパス(`pathScopeOf` の `REL_PATH`)がディレクトリを要求するのは、
       * 裸の `README.md` を誤ってリンクにしないため ── **地の文と見分けが付かない**からだった。
       * `![[…]]` は**画像を貼るためだけのObsidian記法**なので、その曖昧さが最初から無い。
       *
       * Obsidianはこの形をVault全体の索引で解く。
       * TSUZURA: 描画差分も画像を読む。変更ファイルの一覧で名前が一意に決まれば、その版のパスで読む
       * (diff-embed.ts の `bindEmbedImages`)。決まらなければMarkdownのフォルダ、ルートの順に探し、
       * 見つからなければ書かれた名前を代替テキストで出す。
       */
      if (isImageFile(imagePath)) {
        push(
          spans,
          {
            kind: "imageEmbed",
            text: text || imagePath,
            source: "path",
            path: imagePath,
            scope: "vault",
            ...(size ? { width: Number(size[1]) } : {}),
            ...(size?.[2] ? { height: Number(size[2]) } : {}),
          },
          null,
        );
      } else push(spans, { kind: "text", text: whole }, [at, at + whole.length]);
    } else if (wikiAlias !== undefined) {
      /* `[[note|alias]]` は表示が alias、行き先がノート名。**表示と行き先を分けて持つ** */
      put(
        wikilinkToken(line, at, wikiTarget ?? "", wikiAlias),
        at + 2 + (wikiTarget ?? "").length + 1,
      );
    } else if (wiki !== undefined) {
      put(wikilinkToken(line, at, wiki, wiki), at + 2);
    } else if (linkUrl !== undefined) {
      const { destination, href, label, from } = markdownLink(linkText ?? "", linkUrl, at);
      /*
       * **`#見出し` はローカルパス側の判定にだけ落とす**。
       * HTTP(S)のfragmentはURLの一部なので `href` は原文のまま組み、それ以外の門
       * (画像・`plainLink`)は `file.md#anchor` → `file.md` で判定する
       * ── 付けたままだと拡張子の門を軒並み落ちて記法が本文に出る。
       */
      const { path: localPath, anchor } = href
        ? { path: destination, anchor: null }
        : splitAnchor(destination);
      const fragment: LinkFragment = anchor === null ? {} : { fragment: anchor };
      /* http(s)は外部リンク、ローカルのパスは押せないリンク。それ以外は原文のまま残す。 */
      const image = imageMarkdownTarget(localPath);
      if (image)
        put({ kind: "imageLink", text: label || destination, ...image, ...fragment }, from);
      else if (href) put({ kind: "link", text: label || href, href }, from);
      else if (parseSourceRef(localPath) || UNRESOLVED_LINK.test(localPath)) {
        /* `path` は**書かれたままの行き先**(`#…` ごと)。`tokenKey` が行き先の変化を拾うため */
        put({ kind: "plainLink", text: label || destination, path: destination }, from);
      } else if (localPath === "" && anchor) {
        put({ kind: "anchorLink", text: label || destination, anchor }, from);
      } else push(spans, { kind: "text", text: whole }, [at, at + whole.length]);
    } else if (bareUrl !== undefined) {
      const tail = bareUrl.slice(bareUrl.length - urlTailLength(bareUrl));
      const url = tail ? bareUrl.slice(0, -tail.length) : bareUrl;
      const image = imageHttpTarget(url);
      put(
        image ? { kind: "imageLink", text: url, ...image } : { kind: "link", text: url, href: url },
        at,
      );
      push(spans, { kind: "text", text: tail }, [at + url.length, at + bareUrl.length]);
    } else if (strong !== undefined) {
      putDecor(strong, "strong", at + 2);
    } else if (em !== undefined) {
      putDecor(em, "em", at + 1);
    } else if (del !== undefined) {
      putDecor(del, "del", at + 2);
    } else if (footnote !== undefined) {
      /*
       * 直前の `\` の数が奇数なら字のまま。TSUZURA: 写した元は参照のたびに行頭から切り出して
       * `/\\+$/` を当て、参照が11万個並ぶ行で数秒かかった。直前だけを逆向きに数える
       */
      let slashes = 0;
      while (line[at - 1 - slashes] === "\\") slashes += 1;
      const escaped = slashes % 2 === 1;
      put(
        escaped ? { kind: "text", text: whole } : { kind: "footnote", text: whole, id: footnote },
        at,
      );
    } else if (lineBreak !== undefined) {
      /*
       * **行末の `<br>` は落とす**。行そのものが既に改行で終わるので、足すと
       * 書かれていない空行が1行積まれる(Obsidianの見え方に合わせる)。
       *
       * 原文位置は `null`(対応なし)── 表示に出る字が1文字も無いので、
       * **`<br>` そのものが変わった行は描画差分がソースへ縮退する**(`diffRenderSpans`)。
       * 消える変化を「変わっていない」と見せない側へ倒す、既存の判断のまま。
       */
      /*
       * TSUZURA: 写した元は `<br>` のたびに残りの本文を `trim()` していた。複数行のHTMLリストは
       * 1項目の本文をつないで1行として読むので、`<br>` が並ぶと残りの長さ×`<br>` の数で二乗になる。
       * 空白でない最後の字の位置を行ごとに1回だけ求め、その手前かで判定する(`trim` と同じ空白の定義)
       */
      lastFilled ??= line.trimEnd().length;
      if (at + whole.length < lastFilled) push(spans, { kind: "break", text: "" }, null);
    } else if (listTag !== undefined) {
      spans.push({
        tag: listTag.toLowerCase() as ListTagName,
        close: listClose === "/",
        whole,
        from: [at, at + whole.length],
      });
    }

    cursor = at + whole.length;
    /* 空マッチで無限ループに落ちないための保険(全パターンが1文字以上を要求するので通常起きない) */
    match = next(Math.max(cursor, at + 1));
  }
  push(spans, { kind: "text", text: line.slice(cursor) }, [cursor, line.length]);
  return spans;
};

/** 行内トークンだけが要るとき。**出どころは `inlineTokenSpans` の1本**(規則を2つ持たない) */
export const inlineTokens = (line: string): InlineToken[] =>
  inlineTokenSpans(line).map((span) => span.token);

/**
 * テーブルの内側を、**エスケープされていない `|` だけ**でセルへ割る。
 *
 * 直前の連続するバックスラッシュが奇数なら、最後の1本は `|` のエスケープなので表示から落とす。
 * 偶数なら `|` は列区切りで、バックスラッシュは書かれたまま残る。単純な `split("|")` では
 * `hoge\|huga` が2セルになり、行の最大列数へ全行を水増しして表全体を壊していた。
 */
export const tableCellTexts = (line: string): string[] => {
  const cells: string[] = [];
  const trimmed = line.trim();
  let trailingSlashes = 0;
  for (let at = trimmed.length - 2; at >= 0 && trimmed[at] === "\\"; at -= 1) {
    trailingSlashes += 1;
  }
  /* 末尾の `|` がエスケープ済みなら、それは外枠ではなく最終セルの中身なので残す */
  const inner = trimmed.slice(1, trailingSlashes % 2 === 0 ? -1 : undefined);
  /*
   * TSUZURA: 写した元は `|` のたびにセルの末尾から `\` を数え直し、エスケープした `|` のたびに
   * セルを切り出し直していた。`\|` が並ぶ行でセルの長さ×`|` の数になるので、末尾の `\` の数を
   * 字を読みながら持ち、セルは字の並びで組んで最後に1回だけつなぐ
   */
  let chars: string[] = [];
  let slashes = 0;
  for (const char of inner) {
    if (char !== "|") {
      chars.push(char);
      slashes = char === "\\" ? slashes + 1 : 0;
      continue;
    }
    if (slashes % 2 === 1) {
      chars[chars.length - 1] = "|";
      slashes = 0;
      continue;
    }
    cells.push(chars.join(""));
    chars = [];
    slashes = 0;
  }
  cells.push(chars.join(""));
  return cells;
};

/** テーブルの1行をセルへ割り、それぞれへ通常の行内トークン規則を適用する */
const tableCells = (line: string): TableRow[number][] =>
  tableCellTexts(line).map((cell) => inlineTokens(cell.trim()));

/** 足りないセルを空で埋める。**余りは捨てない**(列数は行の最大に合わせる) */
const padRow = (row: TableRow, columns: number): TableRow =>
  row.length >= columns
    ? row
    : [...row, ...Array.from({ length: columns - row.length }, (): InlineToken[] => [])];

/**
 * ブロックと、それが**原文で占めた範囲**。行番号を出す側(描画差分)だけが要る。
 *
 * **`MessageBlock` 自身には持たせない**。あれは本文レンダリングの描画契約で、
 * 差分でない本文の表示は行番号を使わない ── 全員の契約へ足すと、
 * 1箇所でしか読まない値のために**コンテナの形を比べる全部のテストが番号を書き写す**ことになる。
 *
 * - `line`: **1始まりの開始行**。コンテナの記号の行から数える(フェンスの ``` 、テーブルの見出し行)
 * - `lines`: 占めた原文の行数。**記号の行も含む** ── これは「畳んだら何行隠れるか」の答えで、
 *   画面から消えるのは記号の行も同じだから
 */
export type FootnoteDefinition = {
  id: string;
  number: number;
  blocks: MessageBlock[];
  raw: string;
};

export type MessageBlockEntry = { block: MessageBlock; line: number; lines: number };

/** 文書を節へ分割しても参照が解けるように、解決済み定義をトークンへ共有する。 */
export const mapBlockTokens = (
  block: MessageBlock,
  map: (tokens: InlineToken[]) => InlineToken[],
): MessageBlock => {
  switch (block.kind) {
    case "code":
    case "svg":
    case "mermaid":
    case "footnote":
      return block;
    case "quote":
      return block.blocks
        ? {
            ...block,
            blocks: block.blocks.map((inner) => mapBlockTokens(inner, map) as QuoteChild),
          }
        : { ...block, lines: block.lines.map(map) };
    case "table":
      return {
        ...block,
        header: block.header.map((row) => row.map(map)),
        rows: block.rows.map((row) => row.map(map)),
      };
    case "callout":
      return {
        ...block,
        ...(block.title ? { title: map(block.title) } : {}),
        blocks: block.blocks.map((inner) => mapBlockTokens(inner, map)),
      };
    default:
      return { ...block, tokens: map(block.tokens) };
  }
};

const resolveFootnotes = (entries: MessageBlockEntry[]): MessageBlockEntry[] => {
  const definitions = new Map<string, Extract<MessageBlock, { kind: "footnote" }>>();
  const duplicates = new Set<string>();
  for (const { block } of entries) {
    if (block.kind !== "footnote") continue;
    if (definitions.has(block.id)) duplicates.add(block.id);
    definitions.set(block.id, block);
  }
  for (const id of duplicates) definitions.delete(id);
  const order = new Map<string, number>();
  const resolve = (tokens: InlineToken[]): InlineToken[] =>
    tokens.map((token) => {
      if (token.kind !== "footnote") return token;
      const definition = definitions.get(token.id);
      if (!definition) return { kind: "text", text: token.text };
      if (!order.has(token.id)) order.set(token.id, order.size + 1);
      definition.number = order.get(token.id)!;
      return { ...token, definition };
    });
  const body = entries
    .filter(({ block }) => block.kind !== "footnote" || duplicates.has(block.id))
    .flatMap((entry): MessageBlockEntry[] => {
      if (entry.block.kind === "footnote") {
        // 重複はどちらを採るか推測せず、両方を原文の位置へ残す。
        return entry.block.raw.split("\n").map((text, at) => ({
          block: { kind: "line", tokens: [{ kind: "text", text }] },
          line: entry.line + at,
          lines: 1,
        }));
      }
      return [{ ...entry, block: mapBlockTokens(entry.block, resolve) }];
    });
  for (const definition of definitions.values()) {
    if (!order.has(definition.id)) order.set(definition.id, order.size + 1);
    definition.number = order.get(definition.id)!;
  }
  const notes = entries.filter(
    (entry) => entry.block.kind === "footnote" && !duplicates.has(entry.block.id),
  );
  notes.sort(
    (a, b) => (a.block as FootnoteDefinition).number - (b.block as FootnoteDefinition).number,
  );
  return [...body, ...notes];
};

/**
 * 本文をブロック列へ割る。**この関数が本文レンダリングの唯一の入口**。
 *
 * 閉じられていないコードフェンスは**末尾までをコードブロックとして閉じる**。
 * 途中で切れた本文や書きかけの文書で起こりうるが、開いたまま捨てると本文が丸ごと消える。
 */
export const messageBlocks = (text: string): MessageBlock[] =>
  messageBlockEntries(text).map((entry) => entry.block);

/**
 * ブロックと**原文での位置**を一緒に割る(`messageBlocks` はこれの投影)。
 *
 * `from` は**この本文の1行目が原文の何行目か**。frontmatterを剥がした本文を渡すときに
 * その行数を足すためのもので、**ソースタブの行番号と同じ数**を出すのに要る
 * ── 剥がした側で数え直すと、属性表の丈だけ全部の番号がずれる。
 */
export const messageBlockEntries = (text: string, from = 1): MessageBlockEntry[] =>
  resolveFootnotes(blockEntries(text, from, { mode: "document", containerDepth: 0 }));

/** 定義の収集・calloutの認識・コンテナの深さを独立して扱う。footnoteは引用の奥へも引き継ぐ。 */
type ParseContext = {
  mode: "document" | "callout" | "footnote";
  containerDepth: number;
};

const literalLine = (text: string): Extract<MessageBlock, { kind: "line" }> => ({
  kind: "line",
  tokens: text === "" ? [] : [{ kind: "text", text }],
});

/** 連続する引用行を1段だけ開く。素の引用本文は追加の引用行だけをコンテナとして読む。 */
const quoteBlock = (source: string[], context: ParseContext): QuoteBlock | CalloutBlock => {
  const lines = source.map((line) => line.replace(QUOTE_OUTER, ""));
  const inner = { ...context, containerDepth: context.containerDepth + 1 };
  const head = context.mode === "footnote" ? null : matchObsidianCallout(lines[0] ?? "");
  if (head) return calloutBlock(head[1] ?? "", head[3] ?? "", lines.slice(1).join("\n"), inner);
  const blocks: QuoteChild[] = [];
  for (let at = 0; at < lines.length; at += 1) {
    const line = lines[at];
    if (!QUOTE_LINE.test(line)) {
      blocks.push({ kind: "line", tokens: inlineTokens(line) });
      continue;
    }
    let end = at + 1;
    while (end < lines.length && QUOTE_LINE.test(lines[end])) end += 1;
    const child = lines.slice(at, end);
    /* 展開(`push(...)`)しない。行が十数万あると引数の数の上限で落ちる */
    if (inner.containerDepth >= MAX_CONTAINER_DEPTH) for (const text of child) blocks.push(literalLine(text));
    else blocks.push(quoteBlock(child, inner));
    at = end - 1;
  }
  return blocks.every((block) => block.kind === "line")
    ? { kind: "quote", lines: blocks.map((block) => block.tokens) }
    : { kind: "quote", blocks };
};

/**
 * calloutのコンテナを1つ組む。**両記法の合流点**(MkDocsもObsidianもここへ来る)。
 *
 * `body` は**コンテナの記号を剥がした中身の原文**(MkDocsは字下げを、Obsidianは `>` を落としたもの)。
 * これを深さを引き継いで `blockEntries` へ通すので、中の箇条書き・コードブロック・
 * テーブル・画像は**外と同じコンテナ**で出る ── 中だけ描き方が違う、を作らない。
 *
 * 中身が1行も無ければ `blocks` は空。`""` をそのまま通すと**書かれていない空行**が
 * コンテナの中に1行生えるので、そこだけ手前で断つ。
 */
const calloutBlock = (
  type: string,
  title: string,
  body: string,
  context: ParseContext,
): CalloutBlock => {
  const label = title.trim();
  return {
    kind: "callout",
    type: type.toLowerCase(),
    ...(label === "" ? {} : { title: inlineTokens(label) }),
    blocks:
      body === ""
        ? []
        : blockEntries(body, 1, { ...context, mode: "callout" }).map((entry) => entry.block),
  };
};

/**
 * 複数行のHTMLのリストの開き。**行頭(字下げは許す)の `<ul>` / `<ol>`** だけを見る。
 * 行の途中のリストは行内の走査が読むので、ここでは拾わない。
 */
const HTML_LIST_OPEN = /^\s*<(?:[uU][lL]|[oO][lL])>/;
const HTML_LIST_TAG = /<(\/?)(?:[uU][lL]|[oO][lL])>/g;

/**
 * 各行を開きの行としたときの、`<ul>` / `<ol>` の開きと閉じが釣り合う行までの終わり(含まない)。
 * 釣り合わなければ `null`。**本文の全行ぶんを1回の走査で出す**。
 *
 * **空行とコードフェンスの行で切れる**(CommonMarkのHTMLブロックも空行で終わる)。閉じが来ないまま
 * 切れたら、開きの行は従来どおり地の文になる ── `<ul>` と書いただけの説明文が後ろの本文を飲み込まず、
 * フェンスの中のコードに書かれた閉じタグをリストの閉じに使わない。
 *
 * 開きの行ごとに後ろを数え直すと、閉じ忘れの `<ul>` が続く本文で**行数の二乗**の時間が掛かる。
 * ここでは「行 `i` の手前までの開き閉じの累計」を `Q` とし、`i` を開きにした範囲の終わりを
 * **`Q[i]` 以下へ初めて戻る位置**として、右から単調なスタックで求める(各位置を1回ずつ積んで降ろす)。
 */
const htmlListEnds = (source: string[]): (number | null)[] => {
  const ends: (number | null)[] = source.map(() => null);
  let start = 0;
  const settle = (end: number): void => {
    /* `levels[k]` は `start + k` 行目の手前までの累計(`levels[0] = 0`) */
    const levels = [0];
    for (let index = start; index < end; index += 1) {
      let level = levels[levels.length - 1] ?? 0;
      /* タグを数えるときはコードスパンを外す。行内の走査と同じ規則で探す */
      for (const match of replaceCodeSpans(source[index] ?? "", () => "").matchAll(HTML_LIST_TAG))
        level += match[1] ? -1 : 1;
      levels.push(level);
    }
    const stack: number[] = [];
    for (let at = levels.length - 1; at >= 0; at -= 1) {
      while (stack.length > 0 && (levels[stack[stack.length - 1] ?? 0] ?? 0) > (levels[at] ?? 0))
        stack.pop();
      const close = stack[stack.length - 1];
      if (at < end - start && close !== undefined) ends[start + at] = start + close;
      stack.push(at);
    }
  };
  for (let index = 0; index < source.length; index += 1) {
    const line = source[index] ?? "";
    if (line.trim() !== "" && !FENCE_OPEN.test(line)) continue;
    settle(index);
    start = index + 1;
  }
  settle(source.length);
  return ends;
};

type BulletBlock = Extract<MessageBlock, { kind: "bullet" }>;

/**
 * 複数行に書かれたHTMLのリストを、**Markdownの箇条書きと同じ `bullet` ブロック**へ。
 *
 * 項目をブロックにするので、描画差分が項目ごとに整列する(足した・消した・書き換えた項目が
 * そのまま行として出る)。`offset` は項目の `<li>` が何行目に在ったか(リストの先頭の行から0起点)。
 *
 * - 全体が**1つのリストで、外に字が無い**ときだけ読む。そうでなければ `null`(地の文へ戻す)
 * - 2つの項目が同じ行から始まるなら、項目ごとに行を割れない。そのときは**1つの行ブロック**に
 *   リストの印を入れて返す(`joined`)── 描き方はテーブルのセルの中のリストと同じになる
 * - 項目の中の改行と字下げは空白1つへ畳む(HTMLの描かれ方と同じ)
 */
/**
 * 項目の中の改行と、その前後の空白とタブを空白1つへ畳む。
 *
 * TSUZURA: 写した元の `replace(/[ \t]*\n[ \t]*\/g, " ")` と同じ結果を、改行で割って作る。
 * 正規表現のままだと、改行の無い長い空白の並び(`x` +空白11万個+ `y`)で空白の位置ごとに
 * 読み直して数秒かかった。
 */
const foldLineBreaks = (text: string): string => {
  if (!text.includes("\n")) return text;
  const pieces = text.split("\n");
  const isBlank = (char: string | undefined) => char === " " || char === "\t";
  return pieces
    .map((piece, at) => {
      let start = 0;
      let end = piece.length;
      if (at > 0) while (start < end && isBlank(piece[start])) start += 1;
      if (at < pieces.length - 1) while (end > start && isBlank(piece[end - 1])) end -= 1;
      return piece.slice(start, end);
    })
    .join(" ");
};

const htmlListBlocks = (
  lines: string[],
):
  | { kind: "items"; items: { block: BulletBlock; offset: number }[] }
  | { kind: "joined"; tokens: InlineToken[] }
  | null => {
  const text = lines.join("\n");
  const { parts, roles } = listScan(text);
  if (!roles) return null;
  let ends = 0;
  const offsets: number[] = [];
  /* 行の位置は手前の項目からの改行を足していく(項目ごとに先頭から数え直さない) */
  let row = 0;
  /*
   * TSUZURA: 写した元は項目ごとに前の項目の位置から次の改行を探し直していた。1行に項目が並ぶと
   * 項目ごとに行末まで読むので、まだ数えていない次の改行の位置を持ち、前へだけ進める
   */
  let newline = text.indexOf("\n");
  for (const [at, part] of parts.entries()) {
    const role = roles[at];
    if (role.role === "end") ends += 1;
    if (role.role === "literal" && !isBlankPart(part)) return null;
    if (role.role === "item" && isTagPart(part)) {
      while (newline !== -1 && newline < part.from[0]) {
        row += 1;
        newline = text.indexOf("\n", newline + 1);
      }
      offsets.push(row);
    }
  }
  if (ends !== 1) return null;
  const tokens = resolveListParts(parts, roles).map(({ token }) =>
    token.kind === "text" ? { ...token, text: foldLineBreaks(token.text) } : token,
  );
  if (offsets.some((offset, at) => at > 0 && offset <= (offsets[at - 1] ?? 0)))
    return { kind: "joined", tokens };
  const items: { block: BulletBlock; offset: number }[] = [];
  const counters: number[] = [];
  for (const token of tokens) {
    if (token.kind !== "listItem") {
      items.at(-1)?.block.tokens.push(token);
      continue;
    }
    counters.length = token.depth + 1;
    counters[token.depth] = (counters[token.depth] ?? 0) + 1;
    items.push({
      block: {
        kind: "bullet",
        marker: token.ordered ? `${counters[token.depth]}.` : BULLET_MARK,
        depth: token.depth,
        ...(token.ordered ? { ordered: true as const } : {}),
        html: true,
        tokens: [],
      },
      offset: offsets[items.length] ?? 0,
    });
  }
  return { kind: "items", items };
};

/** 一般ブロックの解析。素の引用本文の限定解析は `quoteBlock` が持つ。 */
const blockEntries = (text: string, from: number, context: ParseContext): MessageBlockEntry[] => {
  const entries: MessageBlockEntry[] = [];
  const source = text.split("\n");
  /** ブロックを**原文の範囲つき**で足す。`start` / `end` は0起点・終端は含まない */
  const push = (block: MessageBlock, start: number, end: number): void => {
    entries.push({ block, line: from + start, lines: end - start });
  };
  /** 開いているフェンス。**記号と長さの両方**を持つ(閉じにはN個以上が要る) */
  let fence: OpenFence | null = null;
  /** 開いたフェンスの記号の行(0起点)。**範囲はここから数える** */
  let fenceAt = 0;
  /** 複数行のHTMLのリストの終わり(`htmlListEnds`)。開きの行に出会ったときに1度だけ数える */
  let htmlListCloses: (number | null)[] | null = null;
  /** ここより手前の行では複数行のHTMLのリストを読まない(読めなかった範囲の中) */
  let htmlListLiteralUntil = 0;
  let buffer: string[] = [];
  /**
   * 開いている引用ブロック。**次が引用行でなくなった瞬間に閉じる**(空行も切れ目)。
   *
   * **溜めるのはトークンでも剥がした字でもなく、引用マーカーごとの原文**
   * ── 1行目が `[!type]` なら callout として**中身をもう1度トークナイザへ通す**ので、
   * 閉じる時点で外側の `>` だけを剥がし、内側へ残りの深さを渡す。
   */
  let quote: string[] | null = null;
  /** 開いた引用の先頭の行(0起点) */
  let quoteAt = 0;
  /**
   * 開いているテーブルの候補行。**原文のまま溜める** ── テーブルとして描くか地の文へ戻すかは
   * 連なりが途切れて**区切り行の有無が確定してから**でないと決められない。
   *
   * 行そのものと**原文での位置**を対で持つ。コンテナにできず地の文へ戻す経路では、
   * 戻した1行ずつが自分の番号を名乗る必要がある。
   */
  let table: { text: string; at: number }[] | null = null;
  /**
   * 開いているインラインSVGの行。**閉じるまで溜める**(テーブルと同じで、コンテナにできるかは
   * 連なりが終わってからしか決まらない)。閉じ(`</svg>`)が来ないまま本文が尽きたら、
   * **溜めた行を1行ずつ地の文へ戻す** ── フェンスと逆の縮退にしているのは、
   * 開きの記号が**本文にありふれた `<` の行**だから(`<svg>` と書いただけの説明文が
   * 以降の本文を丸ごと飲み込むと、読めなくなる側へ倒れる)。
   */
  let svg: { text: string; at: number }[] | null = null;
  /**
   * 箇条書きの行と、その行頭インデント幅。**幅から段数への畳み込みは全行を見終えてから**行う
   * (本文全体に現れた幅の集合が決まらないと順位が付けられない)。
   */
  const bullets: { block: { depth: number }; width: number }[] = [];

  /**
   * `end` は**このコンテナに入らない最初の行**(閉じの記号の次・本文の終わり)。
   * `closed` は**閉じの記号に出会ったか**。`mermaid` を図のコンテナにするのは閉じたときだけで、
   * 閉じないまま本文が尽きたフェンスはコードブロックへ落とす。
   */
  const closeFence = (end: number, closed: boolean): void => {
    const text = buffer.join("\n");
    const lang = fence?.lang ?? null;
    push(
      closed && fence?.container
        ? { kind: fence.container, text }
        : lang
          ? { kind: "code", text, lang }
          : { kind: "code", text },
      fenceAt,
      end,
    );
    buffer = [];
    fence = null;
  };

  /**
   * 溜めた引用行を閉じる。**1行目が `[!type]` なら callout、そうでなければ従来どおりの引用**。
   *
   * 判定を閉じる側に置いたのは、**開く時点では1行目しか見えていない**のに対して
   * callout は中身をまとめて割る必要があるから(テーブルと同じ「連なりが終わってから決める」)。
   */
  const closeQuote = (end: number): void => {
    if (!quote) return;
    const lines = quote;
    quote = null;
    if (context.containerDepth >= MAX_CONTAINER_DEPTH)
      lines.forEach((line, at) => {
        push(literalLine(line), quoteAt + at, quoteAt + at + 1);
      });
    else push(quoteBlock(lines, context), quoteAt, end);
  };

  /** 閉じ(`</svg>`)まで溜まったので1つの図にする。`end` は閉じの行の**次** */
  const closeSvg = (end: number): void => {
    if (!svg) return;
    const lines = svg;
    svg = null;
    push({ kind: "svg", text: lines.map((line) => line.text).join("\n") }, lines[0].at, end);
  };

  /** 閉じが来ないまま尽きたので**1行ずつ地の文へ戻す**(1行も落とさない) */
  const abandonSvg = (): void => {
    if (!svg) return;
    const lines = svg;
    svg = null;
    for (const line of lines) {
      push({ kind: "line", tokens: inlineTokens(line.text) }, line.at, line.at + 1);
    }
  };

  /**
   * 溜めた `|` の行を閉じる。**区切り行があればテーブル、無ければ従来どおり地の文**。
   *
   * コンテナにできなかった行を**1行も落とさずに戻す**のがここの要点(区切り行だけは、
   * 情報を持たないので従来どおり落ちる)。読めなくなる側へ倒さない。
   */
  const closeTable = (): void => {
    if (!table) return;
    const lines = table;
    table = null;
    const at = lines.findIndex((line) => TABLE_RULE.test(line.text));
    /* 区切り行の後ろにもう1本ある形は、そちらも境界の記号として落とす(セルにしない) */
    const body = at < 0 ? [] : lines.slice(at + 1).filter((line) => !TABLE_RULE.test(line.text));
    const header = at < 0 ? [] : lines.slice(0, at);
    /* 区切り行しか無ければコンテナにする中身が無い。**従来どおり落とすだけ**にする */
    if (at < 0 || header.length + body.length === 0) {
      for (const line of lines) {
        if (!TABLE_RULE.test(line.text))
          push({ kind: "line", tokens: inlineTokens(line.text) }, line.at, line.at + 1);
      }
      return;
    }
    const rows = [...header, ...body].map((line) => tableCells(line.text));
    /* 展開(`Math.max(...rows)`)しない。行が数万あると引数の数の上限で落ちる */
    const columns = rows.reduce((most, row) => Math.max(most, row.length), 0);
    /*
     * TSUZURA: 埋めた後のセルの数を、**埋める前に**予算から引く。数千バイトの表から
     * 100万セルが生まれうるので、展開してから数えると、数える前に時間とメモリを使い切る。
     * 表はこの1か所でしか作らないので、脚注の定義の中の表も1回だけ数える。
     */
    spendDiffCells(columns * rows.length);
    /* 溜めた行は原文で連続しているので、範囲は先頭の位置と本数だけで決まる */
    push(
      {
        kind: "table",
        header: rows.slice(0, header.length).map((row) => padRow(row, columns)),
        rows: rows.slice(header.length).map((row) => padRow(row, columns)),
      },
      lines[0].at,
      lines[0].at + lines.length,
    );
  };

  for (let at = 0; at < source.length; at += 1) {
    const line = source[at] ?? "";
    if (fence !== null) {
      /* 閉じの記号の行も**このコンテナの一部**(`end` に含める)── 畳めば一緒に消える */
      if (closesFence(line, fence)) closeFence(at + 1, true);
      else buffer.push(line);
      continue;
    }
    /*
     * 開いているSVGの中では**他のコンテナを1つも見ない**(引用もテーブルも見出しも)。
     * 中身はmarkdownではなくXMLなので、`>` や `|` をコンテナの記号として読むと図が切れる。
     */
    if (svg !== null) {
      svg.push({ text: line, at });
      if (SVG_CLOSE.test(line)) closeSvg(at + 1);
      continue;
    }
    /* 引用はフェンスの**外側**でだけ効く。コード中の `>` はプロンプトや比較演算子でありうる */
    if (QUOTE_LINE.test(line)) {
      closeTable();
      if (!quote) {
        quote = [];
        quoteAt = at;
      }
      quote.push(line);
      continue;
    }
    closeQuote(at);
    /*
     * テーブルの候補行は**溜めるだけ**。ここでコンテナにするかを決めないのは、区切り行が
     * 後ろに現れることがあるため(1行目はヘッダで、境界はその次の行)。
     * 空行・地の文・フェンスのどれで途切れても、下の `closeTable` が判断する。
     */
    if (TABLE_ROW.test(line)) {
      if (!table) table = [];
      table.push({ text: line, at });
      continue;
    }
    closeTable();
    // 定義はトップレベルだけ。コード・SVG・calloutの中は既存のコンテナを保つ。
    const footnote =
      context.mode === "document" ? matchFootnoteDefinition(line) : null;
    if (footnote) {
      const start = at;
      const body = [footnote[2]];
      // Obsidianの継続行は2スペース以上。空行は次に継続行がある場合だけ含める。
      while (at + 1 < source.length) {
        const next = source[at + 1];
        // TSUZURA: 次の定義の名前の字の規則は `matchFootnoteDefinition` と同じく `[` を含めない
        if (/^(?: {2,}|\t)/.test(next) && !/^ {0,3}\[\^[^[\]\s]+\]:/.test(next)) {
          body.push(next.replace(/^(?: {2,4}|\t)/, ""));
          at += 1;
        } else if (next.trim() === "" && /^(?: {2,}|\t)\S/.test(source[at + 2] ?? "")) {
          body.push("");
          at += 1;
        } else break;
      }
      push(
        {
          kind: "footnote",
          id: footnote[1],
          number: 0,
          raw: source.slice(start, at + 1).join("\n"),
          blocks: blockEntries(body.join("\n"), from + start, { ...context, mode: "footnote" }).map(
            (entry) => entry.block,
          ),
        },
        start,
        at + 1,
      );
      continue;
    }
    // フェンスの中は先頭で処理済みなので、説明用のSVGを図として取り出さない。
    if (SVG_OPEN.test(line)) {
      svg = [{ text: line, at }];
      if (SVG_CLOSE.test(line)) closeSvg(at + 1);
      continue;
    }
    const fenceOpen = line.match(FENCE_OPEN);
    const opened = fenceOpen?.[1];
    if (opened) {
      /* **開きの長さをそのまま記録する**。4個で開いたブロックは4個以上でしか閉じない */
      fence = {
        char: opened[0] ?? "",
        length: opened.length,
        container: fenceContainer(fenceOpen?.[2] ?? ""),
        lang: fenceLang(fenceOpen?.[2] ?? ""),
      };
      fenceAt = at;
      continue;
    }
    /*
     * MkDocsのadmonition。**開いた行から字下げの続く限り**を1つのコンテナにする
     * (Obsidian側と違って `>` が無いので、範囲は字下げでしか決まらない)。
     *
     * 中の空行は**その後ろにまだ字下げの行があるときだけ**コンテナへ入れる(`pending`)
     * ── コンテナの直後に置かれた空行まで飲み込むと、**コンテナの下の段落の切れ目が消える**。
     */
    const admonition = context.mode === "footnote" ? null : mkdocsCallout(line);
    if (admonition) {
      const body: string[] = [];
      let pending: string[] = [];
      let end = at + 1;
      for (let scan = at + 1; scan < source.length; scan += 1) {
        const next = source[scan] ?? "";
        if (next.trim() === "") {
          pending.push("");
          continue;
        }
        if (!MKDOCS_BODY.test(next)) break;
        /* 展開(`push(...pending)`)しない。空行が十数万あると引数の数の上限で落ちる */
        for (const blank of pending) body.push(blank);
        body.push(next.replace(MKDOCS_BODY, ""));
        pending = [];
        end = scan + 1;
      }
      if (context.containerDepth >= MAX_CONTAINER_DEPTH) {
        for (let rawAt = at; rawAt < end; rawAt += 1)
          push(literalLine(source[rawAt]), rawAt, rawAt + 1);
      } else {
        push(
          calloutBlock(admonition[1] ?? "", admonition[2] ?? admonition[3] ?? "", body.join("\n"), {
            ...context,
            containerDepth: context.containerDepth + 1,
          }),
          at,
          end,
        );
      }
      /* コンテナが食った最後の行まで進める(次の `at += 1` がコンテナの次の行を指す) */
      at = end - 1;
      continue;
    }
    /*
     * 複数行のHTMLのリスト。1行で閉じるリストは行内の走査に任せる(下の地の文)。
     * 項目の範囲は、次の項目の `<li>` の手前まで ── 開き・閉じのタグの行も
     * どれかの項目に含めて、ブロックの範囲が原文の行を1行も取りこぼさないようにする。
     */
    const opensHtmlList = at >= htmlListLiteralUntil && HTML_LIST_OPEN.test(line);
    if (opensHtmlList && !htmlListCloses) htmlListCloses = htmlListEnds(source);
    const htmlListClose = opensHtmlList ? htmlListCloses?.[at] : null;
    const htmlList =
      htmlListClose != null && htmlListClose - at > 1
        ? htmlListBlocks(source.slice(at, htmlListClose))
        : null;
    /*
     * 読めなかった範囲の中の開きは、もう読みに行かない(1行ずつの地の文になる)。範囲は入れ子に縮むだけなので、
     * 内側から読み直すと `<ul>` が続く本文で範囲の長さの二乗の時間が掛かる。
     */
    if (htmlListClose != null && !htmlList) htmlListLiteralUntil = htmlListClose;
    if (htmlListClose != null && htmlList) {
      if (htmlList.kind === "joined")
        push({ kind: "line", tokens: htmlList.tokens }, at, htmlListClose);
      else
        htmlList.items.forEach((item, index) => {
          const next = htmlList.items[index + 1];
          push(
            item.block,
            index === 0 ? at : at + item.offset,
            next ? at + next.offset : htmlListClose,
          );
        });
      at = htmlListClose - 1;
      continue;
    }
    const heading = matchHeading(line);
    if (heading) {
      /* 正規表現が `#{1,6}` で受けているので、長さはそのまま1〜6のレベルになる */
      const parts = headingParts(heading[2] ?? "");
      push(
        {
          kind: "heading",
          level: (heading[1] ?? "#").length,
          tokens: inlineTokens(parts.text),
          ...(parts.id === undefined ? {} : { id: parts.id }),
        },
        at,
        at + 1,
      );
      continue;
    }
    const bullet = matchBullet(line);
    if (bullet) {
      const marker = bullet[2] ?? "";
      const symbol = /^[-*+]$/.test(marker);
      const body = bullet[3] ?? "";
      const task = matchTaskCheckbox(body);
      const block = {
        kind: "bullet" as const,
        marker: symbol ? BULLET_MARK : marker,
        /* 幅の順位が決まるまでの仮値。**この関数から出るまでに必ず上書きする** */
        depth: 0,
        ...(!symbol ? { ordered: true as const } : {}),
        ...(task ? { checked: (task[1] ?? " ").toLowerCase() === "x" } : {}),
        tokens: inlineTokens(task ? (task[2] ?? "") : body),
      };
      push(block, at, at + 1);
      bullets.push({ block, width: indentWidth(bullet[1] ?? "") });
      continue;
    }
    push({ kind: "line", tokens: inlineTokens(line) }, at, at + 1);
  }
  if (fence !== null) closeFence(source.length, false);
  closeQuote(source.length);
  closeTable();
  abandonSvg();

  /*
   * 幅 → 段数。**現れた幅を昇順に並べた順位**を採る。1段=2スペースと決め打つと4スペース派で
   * 字下げが倍になり、4と決め打つと2スペース派で階層が消える ── どちらの流儀でも、
   * 幅の**大小関係**だけは書き手の意図そのものなので、そこだけを写す。
   */
  const widths = [...new Set(bullets.map((entry) => entry.width))].sort(
    (left, right) => left - right,
  );
  /* TSUZURA: 項目ごとに `widths.indexOf` で順位を探さない。幅の種類が多いと項目数×幅の種類になる */
  const ranks = new Map(widths.map((width, rank) => [width, rank]));
  for (const entry of bullets) entry.block.depth = ranks.get(entry.width) ?? -1;

  return entries;
};
