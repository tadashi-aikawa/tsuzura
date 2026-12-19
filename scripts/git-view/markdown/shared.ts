/**
 * parliament の `packages/shared` から、Markdownの描画差分が使う関数だけを写したもの。
 * 移植元は 23bdd6d93e6134d804b59e83720d1c36f6947d08 の `source-ref.ts`・`image.ts`・`derive.ts`。
 */
import { spendDiffWork } from "./diff-budget";

/** 本文に書かれたファイルのパス。 */
export type SourceRef = {
  path: string;
  /** `path:line` の行。指定が無ければ null。 */
  line: number | null;
  scope: "absolute" | "relative";
};

const LINE_SUFFIX = /:([0-9]+)$/;

/** 制御文字を含むか。 */
const hasControlCharacter = (value: string): boolean =>
  [...value].some((character) => {
    const code = character.codePointAt(0) ?? 0;
    return code <= 0x1f || code === 0x7f;
  });

/**
 * 行き先を**パスと見出しアンカー**へ割る(`最初の #` で切る。URLのfragmentと同じ規則)。
 *
 * `docs/a.md#anchor` の `#anchor` は**そのファイルの中の位置**であって、パスの一部ではない
 * ── 付けたまま扱うと、拡張子で判定する門(画像・`plainLink`)は軒並み落ちて
 * **記法が原文のまま本文に出る**。
 */
export const splitAnchor = (value: string): { path: string; anchor: string | null } => {
  const at = value.indexOf("#");
  return at < 0
    ? { path: value, anchor: null }
    : { path: value.slice(0, at), anchor: value.slice(at + 1) };
};

/**
 * 行き先をファイルのパスとして読む。
 *
 * ディレクトリを伴わない名前は誤検知しやすいので拾わず、絶対パス・`~/`・`/` を含む相対パスだけを通す。
 * URLと制御文字も入口で落とす。TSUZURAはこのパスを開かず、押せないリンクの見た目にだけ使う。
 */
export const parseSourceRef = (text: string): SourceRef | null => {
  if (!text || text.includes("://") || text.includes("`") || hasControlCharacter(text)) return null;

  const { path: withoutAnchor } = splitAnchor(text);
  const match = withoutAnchor.match(LINE_SUFFIX);
  let sourcePath = withoutAnchor;
  let line: number | null = null;
  if (match) {
    const parsed = Number(match[1]);
    if (!Number.isSafeInteger(parsed) || parsed < 1) return null;
    sourcePath = withoutAnchor.slice(0, -match[0].length);
  }
  if (!sourcePath || sourcePath !== sourcePath.trim()) return null;
  if (match) line = Number(match[1]);

  if (sourcePath.startsWith("/") || sourcePath.startsWith("~/")) {
    return { path: sourcePath, line, scope: "absolute" };
  }
  /* 相対パスの空白は、`docs/a.ts を参照` のような説明文との区別がつかないので拾わない。 */
  if (/\s/.test(sourcePath)) return null;
  if (!sourcePath.includes("/")) return null;
  return { path: sourcePath, line, scope: "relative" };
};

/** 画像として扱う拡張子。 */
const IMAGE_FILE_EXTENSIONS = [".webp", ".png", ".jpg", ".jpeg", ".gif", ".svg", ".avif"];

/** 拡張子(先頭の `.` 込み・小文字)。無ければ空文字 */
const extensionOf = (name: string): string => {
  const at = name.lastIndexOf(".");
  return at < 0 ? "" : name.slice(at).toLowerCase();
};

/** 画像ファイルの名前か。**大文字小文字は問わない**(`.PNG` は普通に書かれる) */
export const isImageFile = (name: string): boolean =>
  IMAGE_FILE_EXTENSIONS.includes(extensionOf(name));

/** 位置ごとに、そこから後ろで最初に `stops` のどれかが現れる位置(無ければ長さ)。末尾から1回で数える */
const nextStops = (text: string, stops: string): Int32Array => {
  const next = new Int32Array(text.length + 2).fill(text.length);
  for (let at = text.length - 1; at >= 0; at -= 1)
    next[at] = stops.includes(text[at] ?? "") ? at : (next[at + 1] ?? text.length);
  return next;
};

/** TSUZURA: 行き先の各位置から、内側の丸括弧を飛ばして最初に対応する閉じ括弧を引く。 */
export const linkClosingParens = (text: string, allowSpaces: boolean): Int32Array => {
  const length = text.length;
  const ends = new Int32Array(length + 2).fill(length);
  for (let at = length - 1; at >= 0; at -= 1) {
    const char = text[at];
    const next = ends[at + 1] ?? length;
    if (char === ")") ends[at] = at;
    else if (char === "(") ends[at] = ends[next + 1] ?? length;
    else if (char === "\\" && /[()\\]/.test(text[at + 1] ?? "")) ends[at] = ends[at + 2] ?? length;
    else if (allowSpaces || !/\s/.test(char ?? "")) ends[at] = next;
  }
  return ends;
};

/** 括弧の記法の1つ。`at` から始まる一致の終わりと残す字。一致しなければ `null` */
type BracketRule = (
  text: string,
  at: number,
) => { end: number; keep: string } | null;

/**
 * 括弧の記法を左から順に外す。正規表現の `replace(…, "g")` と同じく、一致したら
 * その終わりから続きを探す。読み進めた字の数を返し、呼び出し側が予算に計上する。
 */
const replaceBrackets = (text: string, rule: BracketRule): { text: string; steps: number } => {
  let out = "";
  let last = 0;
  let steps = text.length;
  for (let at = text.indexOf("["); at !== -1 && at < text.length; ) {
    steps += 1;
    const match = rule(text, at);
    if (!match) {
      at = text.indexOf("[", at + 1);
      continue;
    }
    out += text.slice(last, at) + match.keep;
    last = match.end;
    at = text.indexOf("[", match.end);
  }
  return { text: out + text.slice(last), steps };
};

/**
 * 括弧の記法を `[[note|alias]]`・`[[note]]`・`[text](url)` の順にそれぞれ線形の走査で外す。
 *
 * TSUZURA: 写した元は閉じない `[` が続く装飾(`**[[[…](x**`)で、開きの位置ごとに末尾まで
 * 読み直して64,000字で数秒かかった。括弧の中身は次の `[` か `]` までしか読まず、内側の括弧から読む
 * (行内の走査 `message-tokens.ts` の `THROUGH_LINK` と同じ向き)。行き先は同じ深さの `)` まで読む。
 * 「次の記号の位置」を末尾から1回ずつ数えておくので、開きの位置ごとの判定は定数回で済む。
 * 読み進めた字の数を `steps` で返す。
 */
export const stripBrackets = (source: string): { text: string; steps: number } => {
  let steps = 0;
  /** `text` に `rule` を当てる。位置表を作る分(表ごとに1回なめる)と、開きを調べた回数を数える */
  const run = (text: string, tables: string[], rule: (next: Int32Array[]) => BracketRule): string => {
    if (!text.includes("[")) return text;
    const next = tables.map((stops) => nextStops(text, stops));
    const result = replaceBrackets(text, rule(next));
    steps += tables.length * text.length + result.steps;
    return result.text;
  };
  /** 位置表 `table` で `from` から後ろの最初の記号の位置 */
  const after = (table: Int32Array | undefined, from: number, length: number): number =>
    table?.[from] ?? length;
  /* `[[note|alias]]` は alias を残す。note は `[`・`]`・`|` の手前まで、alias は `[`・`]` の手前まで */
  const aliased = run(source, ["[]|", "[]"], ([target, alias]) => (text, at) => {
    if (text[at + 1] !== "[") return null;
    const bar = after(target, at + 2, text.length);
    if (bar === at + 2 || text[bar] !== "|") return null;
    const close = after(alias, bar + 1, text.length);
    if (close === bar + 1 || text[close] !== "]" || text[close + 1] !== "]") return null;
    return { end: close + 2, keep: text.slice(bar + 1, close) };
  });
  /* `[[note]]` は note を残す */
  const linked = run(aliased, ["[]"], ([inner]) => (text, at) => {
    if (text[at + 1] !== "[") return null;
    const close = after(inner, at + 2, text.length);
    if (close === at + 2 || text[close] !== "]" || text[close + 1] !== "]") return null;
    return { end: close + 2, keep: text.slice(at + 2, close) };
  });
  /* TSUZURA: 装飾内も行内の走査と同じ深さの閉じ括弧を使う。平文化では従来どおり空白を許す。 */
  if (!linked.includes("](")) return { text: linked, steps };
  const paren = linkClosingParens(linked, true);
  steps += linked.length;
  const plain = run(linked, ["[]", "<>\n"], ([label, angle]) => (text, at) => {
    const close = after(label, at + 1, text.length);
    if (close === at + 1 || text[close] !== "]" || text[close + 1] !== "(") return null;
    const start = close + 2;
    const end = text[start] === "<" ? after(angle, start + 1, text.length) + 1 : after(paren, start, text.length);
    if (text[end] !== ")" || (text[start] === "<" && text[end - 1] !== ">")) return null;
    return { end: end + 1, keep: text.slice(at + 1, close) };
  });
  return { text: plain, steps };
};

/**
 * インラインmarkdownを平文に均す。
 * `[[note|alias]]` は alias を、`[text](url)` は text を残す。
 *
 * TSUZURA: 括弧の記法は `stripBrackets` の線形の走査で外し、読み進めた字の数を描画差分の予算に
 * 計上する(`spendDiffWork`)。予算の外(描画差分の外から呼ぶとき)では数えるだけになる。
 */
export const stripInlineMarkdown = (text: string): string => {
  const { text: unbracketed, steps } = stripBrackets(text);
  spendDiffWork(steps);
  return unbracketed
    .replace(/`([^`]+)`/g, "$1")
    .replace(/\*\*([^*]+)\*\*/g, "$1")
    .replace(/(^|[^*])\*([^*]+)\*/g, "$1$2")
    .trim();
};
