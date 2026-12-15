/**
 * 本文に書かれたHTMLの `<ul>` `<ol>` `<li>` をリストとして読む。
 *
 * **HTMLパーサではない**。見るのは属性を持たない6つのタグ(`<ul>` `</ul>` `<ol>` `</ol>` `<li>` `</li>`)だけで、
 * 対にならない・閉じ忘れた・属性つきのタグは**字のまま**残す。HTMLの文字列をDOMへ入れる経路は作らず、
 * 出すのはトークンの役割だけ ── 要素を選ぶのは従来どおりテンプレート。
 *
 * 2つを持つ:
 *
 * - `listRoles`: タグと地の文の並びから、各片の役割を決める(トークン化が使う)
 * - `listLayout`: リストの印を含むトークン列を、地の文と項目の区間へ割る(描く側が使う)
 */
import type { InlineToken } from "./message-tokens";

export type ListTagName = "ul" | "ol" | "li";

/**
 * 判定にかける1片。タグか、それ以外のトークン。
 * `blank` は**空白だけの地の文**か ── 項目と項目の間に置けるのはこれだけ。
 */
export type ListPiece = { tag: ListTagName; close: boolean } | { tag?: undefined; blank: boolean };

/**
 * 片の役割。
 *
 * - `literal`: リストの外。タグなら字のまま出す
 * - `drop`: 構造のタグと、項目の間の空白。表示から落とす
 * - `item`: `<li>` の開き。項目の印になる
 * - `content`: 項目の中身
 * - `end`: いちばん外のリストの閉じ。後ろに何か続くなら区切りになる
 */
export type ListRole =
  | { role: "literal" }
  | { role: "drop" }
  | { role: "item"; depth: number; ordered: boolean }
  | { role: "content" }
  | { role: "end" };

/**
 * 入れ子の上限。**再帰の深さを本文に決めさせない**ための保護で、超えたリストは字のまま残る。
 * 引用・calloutの `MAX_CONTAINER_DEPTH` と同じ値にそろえる。
 */
const MAX_LIST_DEPTH = 32;

/**
 * 読んだ片の役割を積む列。**入れ子の読みも同じ1本へ積み、読めなければ積む前の長さへ切り戻す**。
 *
 * 子のリストの割り当てを親の配列へ展開(`push(...)`)して返す形にしない ── 項目が数万あると
 * 引数の数の上限で `RangeError` になり、深さの分だけ写し直す手間も掛かる。
 */
type Assign = [number, ListRole][];

const LITERAL: ListRole = { role: "literal" };
const DROP: ListRole = { role: "drop" };
const CONTENT: ListRole = { role: "content" };

const isListOpen = (piece: ListPiece | undefined): boolean =>
  (piece?.tag === "ul" || piece?.tag === "ol") && !piece.close;

/**
 * `<li>` から対の `</li>` までを読み、次の片の位置を返す。読めなければ `null`(`out` は元の長さへ戻す)。
 * 中身の後ろに入れ子のリストを置ける。
 *
 * **`</li>` の省略は受けない**(HTMLとしては正しいが、ここでは閉じ忘れと区別しない)。
 * 入れ子のリストの後ろに地の文が来る形(`<li>A<ul>…</ul>B</li>`)も受けない
 * ── 項目の続きを「印の無い行」として描く形を持たないので、字のまま残すほうが読める。
 */
const parseItem = (
  pieces: readonly ListPiece[],
  at: number,
  depth: number,
  ordered: boolean,
  out: Assign,
): number | null => {
  const mark = out.length;
  out.push([at, { role: "item", depth, ordered }]);
  let nested = false;
  for (let index = at + 1; index < pieces.length; ) {
    const piece = pieces[index];
    if (piece.tag === undefined) {
      if (nested && !piece.blank) break;
      out.push([index, nested ? DROP : CONTENT]);
      index += 1;
      continue;
    }
    if (piece.tag === "li" && piece.close) {
      out.push([index, DROP]);
      return index + 1;
    }
    if (!isListOpen(piece)) break;
    const end = parseList(pieces, index, depth + 1, out);
    if (end === null) break;
    index = end;
    nested = true;
  }
  out.length = mark;
  return null;
};

/**
 * `<ul>` / `<ol>` から対の閉じまでを読み、次の片の位置を返す。読めなければ `null`(`out` は元の長さへ戻す)。
 * 中に置けるのは `<li>` と空白だけで、項目が1つも無ければリストにしない。
 */
const parseList = (
  pieces: readonly ListPiece[],
  at: number,
  depth: number,
  out: Assign,
): number | null => {
  if (depth >= MAX_LIST_DEPTH) return null;
  const mark = out.length;
  const name = pieces[at].tag;
  out.push([at, DROP]);
  let items = 0;
  for (let index = at + 1; index < pieces.length; ) {
    const piece = pieces[index];
    if (piece.tag === undefined) {
      if (!piece.blank) break;
      out.push([index, DROP]);
      index += 1;
      continue;
    }
    if (piece.tag === "li" && !piece.close) {
      const end = parseItem(pieces, index, depth, name === "ol", out);
      if (end === null) break;
      index = end;
      items += 1;
      continue;
    }
    if (piece.tag === name && piece.close && items > 0) {
      out.push([index, depth === 0 ? { role: "end" } : DROP]);
      return index + 1;
    }
    break;
  }
  out.length = mark;
  return null;
};

/**
 * 各片の役割。**読めたリストだけ**に役割を振り、残りは `literal`(字のまま)。
 *
 * リストとして読めなかった開きは字のまま残し、その次の片から読み直す
 * ── 先頭の1つが壊れていても、後ろの正しいリストまで巻き込んで字にしない。
 */
export const listRoles = (pieces: readonly ListPiece[]): ListRole[] => {
  const roles: ListRole[] = pieces.map(() => LITERAL);
  const out: Assign = [];
  for (let index = 0; index < pieces.length; ) {
    const end = isListOpen(pieces[index]) ? parseList(pieces, index, 0, out) : null;
    if (end === null) {
      index += 1;
      continue;
    }
    for (const [at, role] of out) roles[at] = role;
    out.length = 0;
    index = end;
  }
  return roles;
};

/** 差分の印。`markdown-diff.ts` の `InlineMark` と同じ3つ(型の依存を逆向きにしないため写す) */
export type ListMark = "equal" | "ins" | "del";

/**
 * トークン列の区間。`[start, end)` は入力の添字で、**印のトークン自身は区間に入らない**。
 *
 * `item` の `marker` は画面に出す記号(`•` か `1.`)、`mark` は印のトークンが乗っていた差分の印。
 */
export type ListSegment =
  | { kind: "inline"; start: number; end: number }
  | {
      kind: "item";
      start: number;
      end: number;
      depth: number;
      marker: string;
      ordered: boolean;
      mark: ListMark;
    };

/** 箇条書き(`message-tokens.ts` の `BULLET_MARK`)と同じ中黒 */
const LIST_MARK = "•";

export const isListToken = (token: InlineToken): boolean =>
  token.kind === "listItem" || token.kind === "listEnd";

/**
 * リストの印を含むトークン列を、地の文と項目の区間へ割る。**印が1つも無ければ `null`**
 * (描く側は従来どおり平らに積む)。
 *
 * **番号はここで振る**(トークンは番号を持たない)。差分の1列では消えた項目と足した項目が
 * 同じ列に並ぶので、番号を2系統で数える ── 旧は `equal` と `del`、新は `equal` と `ins`。
 * 消えた項目には旧の番号、足した項目には新の番号を出す。`equal` の項目は `side` の版の番号
 * ── 左右に並べた左のペイン(`old`)には `equal` と `del` しか来ないので、旧の番号で数えないと
 * 右と同じ番号を名乗る。1列と右のペインは `new`。
 *
 * 数え直すのは、浅い項目が来たとき(それより深い番号を捨てる)と `listEnd` の後ろ。
 * `listEnd` も印に従う(消えた区切りは旧の番号だけ、足した区切りは新の番号だけを数え直す)
 * ── 2つの `<ol>` を1つにまとめた差分で、新しい側の番号が続いて見える。
 * 同じ項目の中に並べた2つ目の入れ子のリストは、1つ目の番号の続きになる(区切りを持たない)。
 */
export const listLayout = (
  entries: readonly { token: InlineToken; mark: ListMark }[],
  side: "old" | "new" = "new",
): ListSegment[] | null => {
  if (!entries.some((entry) => isListToken(entry.token))) return null;
  const segments: ListSegment[] = [];
  const counters = { old: [] as number[], new: [] as number[] };
  let open: ListSegment = { kind: "inline", start: 0, end: 0 };
  const close = (at: number): void => {
    open.end = at;
    if (open.kind === "item" || open.end > open.start) segments.push(open);
  };
  entries.forEach(({ token, mark }, at) => {
    if (token.kind === "listEnd") {
      close(at);
      if (mark !== "ins") counters.old = [];
      if (mark !== "del") counters.new = [];
      open = { kind: "inline", start: at + 1, end: at + 1 };
      return;
    }
    if (token.kind !== "listItem") return;
    close(at);
    const sides =
      mark === "del"
        ? [counters.old]
        : mark === "ins"
          ? [counters.new]
          : [counters.old, counters.new];
    for (const counter of sides) {
      counter.length = token.depth + 1;
      counter[token.depth] = (counter[token.depth] ?? 0) + 1;
    }
    const fromOld = mark === "del" || (mark === "equal" && side === "old");
    const number = (fromOld ? counters.old : counters.new)[token.depth];
    open = {
      kind: "item",
      start: at + 1,
      end: at + 1,
      depth: token.depth,
      marker: token.ordered ? `${number}.` : LIST_MARK,
      ordered: token.ordered === true,
      mark,
    };
  });
  close(entries.length);
  return segments;
};

/** 区間の中の(トークン, 印)の並びを、同じ印が続くまとまりへ戻す(`MarkedRun` と同じ形) */
export const segmentRuns = (
  entries: readonly { token: InlineToken; mark: ListMark }[],
): { mark: ListMark; tokens: InlineToken[] }[] => {
  const runs: { mark: ListMark; tokens: InlineToken[] }[] = [];
  for (const { token, mark } of entries) {
    const last = runs.at(-1);
    if (last?.mark === mark) last.tokens.push(token);
    else runs.push({ mark, tokens: [token] });
  }
  return runs;
};
