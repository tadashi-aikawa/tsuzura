/**
 * 描画差分が描く要素の数の見積もり。TSUZURAで足した部品で、parliamentには無い。
 *
 * 計算量の予算(`diff-budget.ts`)は解析と整列の手間を抑えるが、**描く量**は抑えない。
 * 変更が末尾の1行でも、変わらない行をすべて左右に並べて描くので、3万行の本文で
 * Vueが約48万の要素を作り、描き終えるまで秒単位でWebViewが止まる。
 *
 * そこで**マウントの前に**、整列した行から描く要素の数を見積もり、上限を超えたら描かずに
 * 理由を出してソース差分へ案内する。見積もりは行とトークンを数えるだけで、左右への投影
 * (`projectBlock`・`pairTableRows`)の配列は作らない。
 *
 * 数えるのは**渡された行だけ**。変更の無い区間を畳む(`foldUnchangedRows`)と、畳んだ区間は
 * `gap` の1行になるので、開いている行だけを数えることになる。
 *
 * 数は部品のテンプレート(`MarkdownDiffBody`・`MarkdownDiffFace`・`MarkdownDiffTable`・
 * `MarkdownDiffCode`・`MarkedRuns`・`MessageTokens`)が作る要素に合わせ、迷う所は多めに数える。
 * 部品を変えたら、ここも合わせる(AppKitのテストが実際の要素の数と突き合わせる)。
 */
import type { FrontmatterValueRow, MarkdownDiffRow } from "./diff-view";
import { isListToken } from "./html-list";
import {
  type DiffCodeBlock,
  type DiffSide,
  type DiffTableBlock,
  keepsMark,
  keepsStatus,
  type MarkdownDiffBlock,
  type MarkedRun,
} from "./markdown-diff";
import type { InlineToken } from "./message-tokens";

/**
 * 描画差分で描く要素の上限。
 *
 * 値はWKWebViewで描いて決めた(`GitMarkdownDiffBenchmark`)。末尾に1行を足した組を、
 * Apple M4 Proの非表示のウィンドウで `select` からレイアウトの完了まで測り、
 * 記法ごとに上限いっぱいで目安の500ミリ秒に収まる値にした。上限の手前の計測値:
 *
 * - 平坦な行 3,740行: 452ミリ秒
 * - タスクの箇条書き 1,990行: 449ミリ秒
 * - 装飾とリンクの段落 1,240段落: 387ミリ秒
 * - コールアウト 1,100個: 364ミリ秒
 * - 引用 7,480行: 329ミリ秒
 * - コードブロック 3,320行: 462ミリ秒(`GRID_ITEM`)
 * - 5列の表 800行: 405ミリ秒(`GRID_ITEM`)
 *
 * 平坦な行の時間は要素の数より少し速く伸びる(1万6千で87ミリ秒、6万4千で511ミリ秒、9万6千で921ミリ秒)。
 */
export const MARKDOWN_DIFF_ELEMENTS = 60_000;

/**
 * 1つの格子に全行を置く部品の項目は、1つを要素何個ぶんとして数えるか。
 *
 * 本文の行はそれぞれが小さな格子だが、本文直下のコードブロック(`MarkdownDiffCode`)と表
 * (`MarkdownDiffTable`)は1つの格子に全行を置き、WebKitの格子の配置が行の数より速く重くなる。
 * WKWebViewの計測で、コードブロック4,000行(要素約8,000)が542ミリ秒、5列×500行の表
 * (要素約17,600)が255ミリ秒かかり、同じ要素の数の平坦な行の数倍だった。重みは、どちらも
 * 上限いっぱいで目安の500ミリ秒に収まるように決めた(`MARKDOWN_DIFF_ELEMENTS`)。
 *
 * - `code` … コードの行の箱・変わった行のガターと印
 * - `table` … セル・行ごとのガターと印
 */
const GRID_ITEM = { code: 9, table: 4 } as const;

const SIDES = ["old", "new"] as const;

/** 1つで2つの要素を作るトークン。リンクは外側の箱と装飾、画像は印と名前、HTMLのリストの項目は箱と記号 */
const PAIRED_TOKENS: ReadonlySet<InlineToken["kind"]> = new Set([
  "link",
  "imageLink",
  "imageEmbed",
  "listItem",
]);

/**
 * 行内の印の並び。`side` が `null` なら両側の印を数える(左右の表で、反対側の中身を抱える空のセル)。
 *
 * HTMLのリストを含む並びは、`MarkedRuns` が項目の区間へ割ってから区間ごとに `ins` / `del` で包み直す
 * (`listLayout`・`segmentRuns`)。1つの印のまとまりが項目の数だけ包みに割れるので、印のある
 * まとまりの中のリストの項目と終わりごとに、包みを1つ多く数える。
 */
const runsElements = (runs: readonly MarkedRun[], side: DiffSide | null): number => {
  let sum = 0;
  for (const run of runs) {
    if (side !== null && !keepsMark(run.mark, side)) continue;
    /* `ins` / `del` の包み */
    if (run.mark !== "equal" || run.before) sum += 1;
    const tokens = side === "old" ? run.before ?? run.tokens : run.tokens;
    for (const token of tokens) {
      sum += PAIRED_TOKENS.has(token.kind) ? 2 : 1;
      /* 区間の切れ目のあとで、同じ印の包みを作り直す分 */
      if (run.mark !== "equal" && isListToken(token)) sum += 1;
    }
  }
  return sum;
};

/** 表の行を見出しと本体の順に。配列をつながずに歩く */
function* tableRows(block: DiffTableBlock) {
  yield* block.header;
  yield* block.rows;
}

/**
 * 片側のフェイスの中身(`MarkdownDiffFace` の `.mdd-body` の内側)。`block` はその側に立つもの。
 * 引用・コールアウト・脚注の中は、その側に立つ子だけを数える(`projectBlock` と同じ規則)。
 */
const faceElements = (block: MarkdownDiffBlock, side: DiffSide): number => {
  switch (block.kind) {
    /* `.msg-block` > `.msg-line` > `.msg-line-body` */
    case "line":
    case "heading":
      return 3 + runsElements(block.runs, side);
    /* 加えて記号の箱、チェックボックス(箱・入力・読み上げの字)、行頭のラベル(字とコロン) */
    case "bullet":
      return 9 + runsElements(block.runs, side);
    case "quote": {
      let sum = 1;
      if (block.blocks) {
        for (const inner of block.blocks) {
          if (!keepsStatus(inner.status, side)) continue;
          sum +=
            inner.kind === "line"
              ? 2 + runsElements(inner.runs, side)
              : 1 + faceElements(inner, side);
        }
        return sum;
      }
      for (const line of block.lines)
        if (keepsStatus(line.status, side)) sum += 2 + runsElements(line.runs, side);
      return sum;
    }
    case "code": {
      let sum = 1;
      for (const line of block.lines) if (keepsStatus(line.status, side)) sum += 1;
      return sum;
    }
    case "svg":
      return 1;
    /* mermaidの図。描けたら箱と `img`、待ちと描けなかった図は1つ(`MermaidFigure`) */
    case "mermaid":
      return 2;
    /* 引用・コールアウト・脚注の中の表。箱・table・thead・tbody と、行・セル */
    case "table": {
      let sum = 4;
      for (const row of tableRows(block)) {
        if (!keepsStatus(row.status, side)) continue;
        sum += 1;
        for (const cell of row.cells) sum += 1 + runsElements(cell, side);
      }
      return sum;
    }
    /* 箱・題の行・アイコン(箱・svg・図形3つ)・題の字・中身の箱 */
    case "callout": {
      let sum = 9 + runsElements(block.title, side);
      for (const inner of block.blocks)
        if (keepsStatus(inner.status, side)) sum += 1 + faceElements(inner, side);
      return sum;
    }
    /* section・番号(2つ)・中身の箱・原文変更の印 */
    case "footnote": {
      let sum = 5;
      for (const inner of block.blocks)
        if (keepsStatus(inner.status, side)) sum += 1 + faceElements(inner, side);
      return sum;
    }
  }
};

/**
 * 本文直下の表(`MarkdownDiffTable`)。行の箱・グリッド・行の印と、左右それぞれに
 * 境・行番号・行ごとのガター・表の箱・行・全列のセル(箱と本文の箱)を描く。
 * 変更した行は左右の装飾に合わせて数える。追加・削除行は反対側の見えないセルにも同じ中身が入る。
 */
const tableElements = (block: DiffTableBlock): number => {
  let pairs = 0;
  let columns = 0;
  let runs = 0;
  for (const row of tableRows(block)) {
    pairs += 1;
    columns = Math.max(columns, row.cells.length);
    for (const cell of row.cells) {
      // 装飾の付け外しで新旧の要素数が異なるセルは、それぞれの版を数える。
      if (row.status === "modified") runs += runsElements(cell, "old") + runsElements(cell, "new");
      else runs += SIDES.length * runsElements(cell, null);
    }
  }
  /* 片側ごとに、境・行番号・表の箱と、ガター・行の箱・セル(格子の項目と本文の箱) */
  const item = GRID_ITEM.table;
  return 2 + item * pairs + SIDES.length * (3 + (item + 1) * pairs + (item + 1) * pairs * columns) + runs;
};

/**
 * 本文直下のコードブロック(`MarkdownDiffCode`)。行の箱・グリッド・変わった行の印と、
 * 左右それぞれに境・行番号・変わった行のガター・pre・**全行**の行の箱(反対側の行も空で置く)。
 */
const codeElements = (block: DiffCodeBlock): number => {
  let changed = 0;
  /* 畳んだ行のバー(`fold-code.ts`)。左右の行の箱は空で置き、バーは左右にまたがる1つ */
  let folds = 0;
  for (const line of block.lines) {
    if (line.status !== "equal") changed += 1;
    if (line.fold) folds += 1;
  }
  const item = GRID_ITEM.code;
  return 2 + item * (changed + folds) + SIDES.length * (3 + item * (changed + block.lines.length));
};

/** 行1つが描く要素の数 */
export const rowElements = (row: MarkdownDiffRow): number => {
  /* 畳んだ区間のバー。字と展開の手がかり */
  if (row.kind === "gap") return 4;
  /* 行の箱・境・左右の行番号・ガター・本文の箱・畳んだ旨 */
  if (row.kind === "folded") return 9;
  const { block } = row;
  if (block.kind === "table") return tableElements(block);
  if (block.kind === "code") return codeElements(block);
  /* 行の箱・境と、左右の行番号・ガター・本文の箱(その側に無いブロックも空の箱を描く) */
  let sum = 8;
  for (const side of SIDES) if (keepsStatus(block.status, side)) sum += faceElements(block, side);
  return sum;
};

/** frontmatterのバー。キーと値の箱、値の行ごとに箱・記号・字のかたまり */
const metaElements = (fields: readonly { rows: readonly FrontmatterValueRow[] }[]): number => {
  let sum = 1;
  for (const field of fields) {
    sum += 2;
    for (const row of field.rows) sum += 2 + Math.max(1, row.runs.length);
  }
  return sum;
};

/**
 * 描画差分全体の要素の数。`limit` を超えた時点で数えるのをやめ、そこまでの数を返す
 * (上限を超えたかが分かれば足り、残りの行を歩かない)。
 */
export const drawnElements = (
  rows: Iterable<MarkdownDiffRow>,
  fields: readonly { rows: readonly FrontmatterValueRow[] }[],
  limit = Number.POSITIVE_INFINITY,
): number => {
  /* 外側の箱と、一言・上限の理由の段落 */
  let sum = 3 + metaElements(fields);
  for (const row of rows) {
    if (sum > limit) break;
    sum += rowElements(row);
  }
  return sum;
};
