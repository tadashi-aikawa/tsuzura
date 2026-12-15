import { describe, expect, test } from "vitest";
import { renderMarkdownDiff } from "./render-diff";

/*
 * 時間の比で二乗の走査を探す計測。**既定の `npm test` では走らせない**(`npm run test:time`)。
 *
 * 歯止め(Coreの `GitDiffContent.markdownRenderBlock`)の内側いっぱいの入力を、記法の種類ごとに機械的に作り、
 * 行を長くしたとき・行を増やしたときに時間が線形で増えることを確かめる。
 *
 * 判定は時間の絶対値でなく、長さを2倍にしたときの時間の比で行う。線形なら2前後、二乗なら4前後になる。
 * 揺れを見込んで3を境にし、3回の最小値で比べる。計算量の予算は外して測る(予算で打ち切ると、
 * 二乗の走査が打ち切りに隠れるため)。予算の手間そのものが二乗で伸びる入力では、その分だけ境を広げる
 * (`ratioLimit`)。
 *
 * 時間の比は機械の混み具合で揺れるので、回帰テストの本体は走査の回数と予算の消費量で確かめる
 * (`scaling.spec.ts`)。ここは、まだ数えていない走査を見つけるための網。
 */

const UNLIMITED = { work: Infinity, cells: Infinity, elements: Infinity };
/** Coreが描画差分を計算する1行の長さの上限(UTF-16の数。改行の `\n` は数えない) */
const LINE_LIMIT = 16 * 1024;
/** Coreが描画差分を計算する片側の大きさ(512 KiB)に収まる、上限の長さの行の数 */
const MAX_ROWS = 31;
/**
 * 複数行を1つにつなぐ記法で各行を多く変える組の行の数。
 *
 * つないだ1つの本文の編集距離が行の数に比例するので、予算を外すとMyersの `O(N·D)` だけで
 * 31行では数分かかる(Obsidianのコールアウトの本文で218秒)。既定の予算の中では手間で止まる入力なので、
 * 予算の外の走査を探すこの計測では行を減らして測る。8行でも行の数の2倍(4→8行)を比べられる。
 */
const JOINED_MANY_ROWS = 8;
const RATIO_LIMIT = 3;
/**
 * 比を測れる長さ。これより短い計測では合否を決めない。
 * 数ミリ秒の差で比が3を跨ぐので、短い側の計測がこれに届くまで行を増やし、届かなければ判定しない
 * (最大の入力でもこれに届かない走査は、歯止めの内側で二乗になっても問題にならない)。
 */
const MEASURABLE_MS = 6;

const elapsed = (run: () => unknown): number => {
  run();
  let best = Infinity;
  for (let i = 0; i < 3; i += 1) {
    const start = performance.now();
    run();
    best = Math.min(best, performance.now() - start);
  }
  return best;
};

/**
 * 新しい版の作り方。`tail` は末尾の字を1つ変え、`many` は各行の字を等間隔に `MANY_EDITS` か所変える
 * (変更区間が行ごとに数百になる)。
 *
 * `many` で変える数を行の長さに比例させない。比例させると、行を2倍にしたとき編集距離 D も2倍になり、
 * 行内の差分(Myers、`O(N·D)`)が本来の二乗として4倍前後に出て、ほかの走査の二乗と区別できない
 * (Myersの二乗は計算量の予算が抑える)。D を行ごとに固定すれば、行の長さの2倍で Myers も2倍前後に収まる。
 * 変更区間の数に比例する走査は、行の数の2倍で区間の総数が2倍になる側で見る。
 * 区間とトークンの組を数える回帰テストは `scaling.spec.ts` にある。
 */
type Edit = "tail" | "many";
const MANY_EDITS = 256;

const edited = (text: string, edit: Edit): string => {
  if (edit === "tail") {
    const at = text.lastIndexOf("x");
    return at < 0 ? `${text}y` : `${text.slice(0, at)}y${text.slice(at + 1)}`;
  }
  return text
    .split("\n")
    .map((line) => {
      if (line.length < MANY_EDITS) return line;
      const step = Math.floor(line.length / MANY_EDITS);
      const chars = line.split("");
      for (let at = step - 1; at < chars.length; at += step) chars[at] = "y";
      return chars.join("");
    })
    .join("\n");
};

/** 差分の計算と整列も通して描く */
const renderPair = (text: string, edit: Edit) => {
  const after = edited(text, edit);
  return () => {
    const result = renderMarkdownDiff(text, after, UNLIMITED);
    expect(result.limit).toBeUndefined();
  };
};

/** 描くときに使った計算量の予算の手間 */
const spentOf = (text: string, edit: Edit): number =>
  renderMarkdownDiff(text, edited(text, edit), UNLIMITED).spent;

/**
 * 時間の比の上限。予算の手間そのものが線形より速く伸びる入力では、その伸びの分だけ上限を広げる。
 *
 * 1つのブロックが全行を持つ入力(複数行をつなぐ記法、閉じないコードフェンス)で行を増やすと、編集距離も
 * 行の数に比例して増え、Myersの `O(N·D)` が予算の手間として二乗で伸びる。この伸びは既定の予算(10M)が
 * 抑えるので、ここで探す「予算に入っていない二乗の走査」ではない。手間の比が2のときは `RATIO_LIMIT` の
 * ままで、手間の比が線形より大きい分だけ掛ける(手間の比が4なら上限は6)。予算の外の走査が手間と同じ
 * 速さで伸びる場合は見逃すが、それは予算の内側の Myers と同じ次数で、予算に比例して止まる。
 */
const ratioLimit = (fewerSpent: number, moreSpent: number): number =>
  RATIO_LIMIT * Math.max(1, moreSpent / Math.max(1, fewerSpent) / 2);

type Notation = {
  name: string;
  /** 長い行の頭。ここに埋め草を続け、末尾に `x` を置く */
  head: string;
  /** その記法の記号(「同じ記号の連続」の埋め草) */
  symbol: string;
  /** 長い行の前後に置く短い行 */
  before?: string[];
  after?: string[];
  /** 長い行の末尾(`x` の後ろ)。閉じを要る記法の閉じ */
  tail?: string;
  /**
   * 長い行の並べ方。
   * - `repeat`(既定): 前後の行ごと、空行を挟んで繰り返す
   * - `once`: 前後の行は文書の頭に1回だけ。以降の長い行は頭を付けない(frontmatterなど、繰り返すと別の記法になるもの)
   * - `joined`: 前後の行で長い行の並び全体を1回だけ挟む。複数行を1つにつなぐ記法(複数行のHTMLリストの項目など)
   *   は、つないだあとの1つの長い本文を走査するので、行ごとの走査では見えない二乗がここで出る
   */
  layout?: "repeat" | "once" | "joined";
};

const notations: Notation[] = [
  { name: "見出し", head: "# ", symbol: "#" },
  { name: "箇条書き", head: "- ", symbol: "-" },
  { name: "番号付き", head: "1. ", symbol: "1" },
  { name: "タスク", head: "- [ ] ", symbol: "]" },
  { name: "引用", head: "> ", symbol: ">" },
  { name: "Obsidianのコールアウト", head: "> [!note] ", symbol: "!", after: ["> 本文"] },
  { name: "MkDocsのコールアウト", head: "!!! note ", symbol: "!", after: ["    本文"] },
  { name: "ディレクティブ", head: ":::note[", symbol: ":", after: ["本文", ":::"] },
  { name: "脚注の定義", head: "[^t]: ", symbol: "^", before: ["参照[^t]", ""] },
  { name: "脚注の参照", head: "参照[^t]", symbol: "[^t]", after: ["", "[^t]: 定義"] },
  { name: "表", head: "| ", symbol: "|", before: ["| a | b |", "|---|---|"], tail: " |" },
  { name: "コードフェンス", head: "```", symbol: "`", after: ["code", "```"] },
  { name: "frontmatter", head: "key: ", symbol: ":", before: ["---"], after: ["---", "本文"], layout: "once" },
  { name: "HTMLリスト", head: "<li>", symbol: "<", before: ["<ul>"], after: ["</ul>"], tail: "</li>" },
  { name: "リンク", head: "[a](https://x/", symbol: "]" },
  { name: "画像", head: "![a](", symbol: "!" },
  { name: "Wikiリンク", head: "[[", symbol: "[" },
  { name: "URL", head: "https://x/", symbol: "." },
  { name: "装飾", head: "**", symbol: "*" },
  /* 複数行を1つにつなぐ記法 */
  { name: "複数行のHTMLリストの1項目", head: "", symbol: "<", before: ["<ul>", "<li>"], after: ["</li>", "</ul>"], layout: "joined" },
  { name: "Obsidianのコールアウトの本文", head: "> ", symbol: ">", before: ["> [!note]"], layout: "joined" },
  { name: "MkDocsのコールアウトの本文", head: "    ", symbol: "!", before: ["!!! note"], layout: "joined" },
  { name: "脚注の定義の続き", head: "    ", symbol: "^", before: ["参照[^t]", "", "[^t]: 定義"], layout: "joined" },
];

const fills = (notation: Notation): [string, string][] => [
  ["空白", " "],
  ["同じ記号の連続", notation.symbol],
  ["閉じない [", "["],
  ["閉じない [a](", "[a]("],
  /* `<br>` ごとに後ろを見直す走査を探す */
  ["<br> の連続", "<br>"],
  /* トークンの数が字の数に比例する行。トークンごとに変更区間を見直す走査を探す */
  ["装飾の連続", "*a*b"],
];

/**
 * 行末。Coreは `\n` で行を割るので、U+2028 は行の長さに入る。CRLFの `\r` は行へ分ける前に外すので
 * 長さに入らないが、外す処理の時間も測るために残す。
 * U+2028 は字のまま書くと空白と見分けられないので、字の番号で書く
 */
const endings: [string, string][] = [
  ["LF", ""],
  ["CRLF", "\r"],
  ["U+2028", String.fromCharCode(0x2028)],
];

/** 頭+埋め草+ `x` +閉じ+行末の字で、`\n` を除いてちょうど `length` になる1行 */
const longLine = (notation: Notation, fill: string, ending: string, length: number): string => {
  const tail = `x${notation.tail ?? ""}${ending}`;
  const room = length - notation.head.length - tail.length;
  return notation.head + fill.repeat(Math.ceil(room / fill.length)).slice(0, room) + tail;
};

const documentOf = (notation: Notation, fill: string, ending: string, length: number, rows: number) => {
  const before = (notation.before ?? []).map((line) => line + ending);
  const after = (notation.after ?? []).map((line) => line + ending);
  const long = () => longLine(notation, fill, ending, length);
  const lines =
    notation.layout === "once"
      ? [
          ...before,
          long(),
          ...after,
          ...Array.from({ length: rows - 1 }, () => longLine({ ...notation, head: "" }, fill, ending, length)),
        ]
      : notation.layout === "joined"
        ? [...before, ...Array.from({ length: rows }, long), ...after]
        : Array.from({ length: rows }, () => [...before, long(), ...after, ending]).flat();
  return lines.join("\n");
};

/**
 * 短い側の計測が比を測れる時間に届くまで行を増やす。行は片側512 KiBの内側まで
 * (長さが半分の行なら2倍の行まで)。届かなければ `null`(判定しない)。
 */
const measurable = (
  make: (rows: number) => string,
  edit: Edit,
  maxRows: number,
): { rows: number; ms: number } | null => {
  for (let rows = 2; ; rows = Math.min(rows * 2, maxRows)) {
    const ms = elapsed(renderPair(make(rows), edit));
    if (ms >= MEASURABLE_MS) return { rows, ms };
    if (rows >= maxRows) return null;
  }
};

const cases = (edit: Edit, ends: [string, string][]) =>
  notations.flatMap((notation) =>
    fills(notation).flatMap(([fillName, fill]) =>
      ends.map(
        ([endName, ending]) => [`${notation.name}・${fillName}・${endName}`, notation, fill, ending] as const,
      ),
    ),
  );

/* 末尾の1字を変える組は行末の3通り、各行を多く変える組は変更区間の数を見るのでLFだけ */
describe.each([
  ["末尾の1字を変える", "tail" as const, endings],
  [`各行の${MANY_EDITS}か所を変える`, "many" as const, endings.slice(0, 1)],
])("%s", (_, edit, ends) => {
  test.each(cases(edit, ends))("%s", (_name, notation, fill, ending) => {
    const make = (length: number) => (rows: number) => documentOf(notation, fill, ending, length, rows);
    const maxRows = edit === "many" && notation.layout === "joined" ? JOINED_MANY_ROWS : MAX_ROWS;
    for (const rows of [1, maxRows]) {
      const text = make(LINE_LIMIT)(rows);
      for (const line of text.split("\n")) expect(line.length).toBeLessThanOrEqual(LINE_LIMIT);
      expect(renderPair(text, edit)).not.toThrow();
    }
    /* 行の長さを2倍に */
    const half = measurable(make(LINE_LIMIT / 2), edit, 2 * maxRows);
    if (half) {
      const shorter = make(LINE_LIMIT / 2)(half.rows);
      const longer = make(LINE_LIMIT)(half.rows);
      const full = elapsed(renderPair(longer, edit));
      const limit = ratioLimit(spentOf(shorter, edit), spentOf(longer, edit));
      expect(
        full / half.ms,
        `行の長さ ${half.rows}行: ${half.ms.toFixed(1)}→${full.toFixed(1)}ms(上限 ${limit.toFixed(1)})`,
      ).toBeLessThan(limit);
    }
    /* 行の数を2倍に */
    const fewer = measurable(make(LINE_LIMIT), edit, Math.floor(maxRows / 2));
    if (fewer) {
      const fewerText = make(LINE_LIMIT)(fewer.rows);
      const moreText = make(LINE_LIMIT)(2 * fewer.rows);
      const more = elapsed(renderPair(moreText, edit));
      const limit = ratioLimit(spentOf(fewerText, edit), spentOf(moreText, edit));
      expect(
        more / fewer.ms,
        `行の数 ${fewer.rows}行: ${fewer.ms.toFixed(1)}→${more.toFixed(1)}ms(上限 ${limit.toFixed(1)})`,
      ).toBeLessThan(limit);
    }
  }, 120_000);
});

describe("レビューで示された入力", () => {
  test("CRLFのコールアウト31個は、行の長さに比例する時間で描く", () => {
    const text = (length: number) =>
      `${`> [!note]${" ".repeat(length - 11)}x\r\n`}\r\n`.repeat(31);
    expect(text(LINE_LIMIT).split("\n")[0]?.length).toBe(LINE_LIMIT);
    const half = elapsed(renderPair(text(LINE_LIMIT / 2), "tail"));
    const full = elapsed(renderPair(text(LINE_LIMIT), "tail"));
    if (half >= MEASURABLE_MS) expect(full / half).toBeLessThan(RATIO_LIMIT);
  }, 60_000);

  test("32段の引用は、1段の引用と同じ次数の時間で描く", () => {
    /* 6周目のレビューの入力。子を整列するたびに子孫全体の比較キーを作り直し、1段の6倍かかっていた */
    const text = (depth: number) =>
      Array(32).fill(`${">".repeat(depth)}漢${"* *b".repeat(4085)}`).join("\n");
    const run = (depth: number) => () => renderMarkdownDiff(`${text(depth)}x`, `${text(depth)}y`);
    const one = elapsed(run(1));
    const deep = elapsed(run(32));
    if (one >= MEASURABLE_MS) expect(deep / one).toBeLessThan(RATIO_LIMIT);
  }, 60_000);

  test("複数行のHTMLリストの1項目に16万のトークンがあっても、例外にならず線形に描く", () => {
    const text = (repeat: number) =>
      `<ul>\n<li>x ${Array(30).fill("*a*".repeat(repeat)).join("\n")} END</li>\n</ul>`;
    const run = (repeat: number) => () => {
      const before = text(repeat);
      const result = renderMarkdownDiff(before, before.replace("END", "END1"), UNLIMITED);
      expect(result.limit).toBeUndefined();
    };
    expect(run(5400)).not.toThrow();
    const half = elapsed(run(2700));
    const full = elapsed(run(5400));
    if (half >= MEASURABLE_MS) expect(full / half).toBeLessThan(RATIO_LIMIT);
  }, 60_000);
});
