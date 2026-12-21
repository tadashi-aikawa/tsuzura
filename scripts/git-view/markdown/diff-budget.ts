/**
 * 描画差分の計算量の上限。TSUZURAで足した部品で、parliamentには無い。
 *
 * 整列は jsdiff(Myers)の `diffArrays` を、ブロック・項目・語・文字の各段で呼ぶ。手間は
 * 「列の長さ × 編集距離」で増え、**別物に書き換えた長い段落が1組あるだけで**秒単位になる
 * (Node での実測: 別物の段落の組で 2,000字 179ms・9,000字 2.9秒、1,000字の段落100組で4.6秒)。
 * 増減の行数が少なくても起きるので、Coreの行数の判定(5,000行)では止まらない。
 *
 * そこで**1回の描画差分の全体で使える手間とセルの数を予算として持ち**、計算や展開の**前に**
 * 残りの予算と照らす。jsdiffへは残りの予算から決めた編集距離の上限を渡し、表は埋める前の
 * 列数と行数から数える。足りなければ描画差分をあきらめ、理由を出してソース差分へ案内する
 * (`MarkdownDiffLimitError`)。時間で打ち切らないのは、同じ本文で描けたり描けなかったりしないようにするため。
 */
import { type ChangeObject, diffArrays } from "diff";

/**
 * 1回の描画差分で使える手間(`editWork` の単位)。
 *
 * Node での実測で、1単位は最悪の場合(別物の文字列どうし・段落どうし)でおよそ40ナノ秒。
 * 10,000,000単位で最悪0.4秒前後に収まり、5,000行のソース差分の描画(約0.5秒)より短い。
 * 描けるもの: 1,000項目の箇条書きを全項目書き換えた差分(約320万単位・0.1秒)、
 * 1,000段落を全部書き換えた差分(約790万単位・0.3秒)、別物の2,000字の段落の組(約400万単位)。
 * 描かないもの: 別物の4,000字の段落の組(約1,600万単位・0.6秒)、1,000字の段落100組(約1億単位・3.9秒)。
 */
export const MARKDOWN_DIFF_WORK = 10_000_000;

/**
 * 表のセルの数の上限。次の2か所で、それぞれこの数と照らす。
 * - 解析: 新旧の版の表を合わせて、**列の多い行に合わせて埋めた後**の数。埋める前に数える
 * - 描画: 整列した表を左右に並べたときに描くセルの数。行の対を作る前に数える(`render-diff.ts`)
 *
 * 左右に並べるときは列の最も多い行に合わせて全行を空のセルで埋めるので、
 * 600バイトほどの表から100列×100行のセルが生まれる。セル1つは数個の要素になり、
 * 10,000セルで5,000行のソース差分と同じくらいの要素数(約5万)になる。
 */
export const MARKDOWN_DIFF_CELLS = 10_000;

/** `elements` は描く要素の数(`drawn-elements.ts`)。予算と別に、整列のあとで `render-diff.ts` が照らす */
export type MarkdownDiffLimit = "work" | "cells" | "elements";

export type DiffLimits = { work: number; cells: number };

/**
 * 上限を超えたので描画差分をあきらめる。`limit` は表示する理由の種類。
 * `spent` と `cells` は止まるまでに使った手間と埋めたセルの数で、`withDiffBudget` が書く。
 */
export class MarkdownDiffLimitError extends Error {
  spent = 0;
  cells = 0;
  constructor(readonly limit: MarkdownDiffLimit) {
    super(`描画差分の上限(${limit})を超えました`);
  }
}

/** 予算の外(specから直接呼ぶ部品)では上限を置かない */
const UNLIMITED: DiffLimits = { work: Number.POSITIVE_INFINITY, cells: Number.POSITIVE_INFINITY };

let limits = UNLIMITED;
let spent = 0;
let svgSpent = 0;
let cells = 0;

/**
 * Myersで編集距離 `edits` まで調べたときの手間の見積もり。
 *
 * 編集距離 d の段で見る対角線は `2d + 1` 本で、短い側の長さ `shorter` を超えた分は
 * 端で打ち切られて `2 × shorter + 1` 本に留まる。これに両側を一度なめる分を足す。
 */
export const editWork = (edits: number, shorter: number, total: number): number => {
  const ramp = Math.min(edits, shorter) + 1;
  return ramp * ramp + Math.max(0, edits - shorter) * (2 * shorter + 1) + total;
};

/** 残りの手間 `work` で調べられる編集距離。`editWork` の逆。調べられなければ負 */
const editsWithin = (work: number, shorter: number, total: number): number => {
  const left = work - total;
  if (left < 1) return -1;
  const ramp = (shorter + 1) * (shorter + 1);
  if (left < ramp) return Math.floor(Math.sqrt(left)) - 1;
  return shorter + Math.floor((left - ramp) / (2 * shorter + 1));
};

/**
 * 予算 `budget` の中で `run` を計算する。入れ子にしない前提だが、呼び出し前の予算は戻す。
 * `spent` は使った手間、`cells` は解析で埋めた表のセルの数で、上限の直前を確かめるテストが使う。
 */
export const withDiffBudget = <T>(
  budget: DiffLimits,
  run: () => T,
): { value: T; spent: number; cells: number } => {
  const saved = [limits, spent, svgSpent, cells] as const;
  limits = budget;
  spent = 0;
  svgSpent = 0;
  cells = 0;
  try {
    const value = run();
    return { value, spent, cells };
  } catch (error) {
    if (error instanceof MarkdownDiffLimitError) {
      error.spent = spent;
      error.cells = cells;
    }
    throw error;
  } finally {
    [limits, spent, svgSpent, cells] = saved;
  }
};

/**
 * 手間 `work` を使う。残りが足りなければ**使う前に**投げる。
 * 行内の走査のように、手間が入力の長さで決まる計算が呼ぶ。
 */
export const spendDiffWork = (work: number): void => {
  if (spent + work > limits.work) throw new MarkdownDiffLimitError("work");
  spent += work;
};

/**
 * 表のセルを `count` 個埋める。残りが足りなければ**埋める前に**投げる。
 * 呼び出し側は、配列を作る前に列数 × 行数を渡す。
 */
export const spendDiffCells = (count: number): void => {
  if (cells + count > limits.cells) throw new MarkdownDiffLimitError("cells");
  cells += count;
};

/** 描画で描くセルの数 `count` が上限に収まるか。解析の数とは別に、上限そのものと照らす */
export const checkDrawnCells = (count: number): void => {
  if (count > limits.cells) throw new MarkdownDiffLimitError("cells");
};

/**
 * 予算つきの `diffArrays`。
 *
 * - `limit` … 呼び出し側の編集距離の上限。超えたら `undefined` を返し、呼び出し側の代わりの扱いに任せる
 * - 予算で決めた上限のほうが小さく、そこで打ち切られたら `MarkdownDiffLimitError` を投げる
 *
 * **共通の先頭を先に外し、残りだけで見積もる**。長いコードブロックへ数十行を
 * 追記しただけの差分で、変わらない数千字まで編集距離の見積もりに入れると、普通の文書を
 * 上限で拒むため。外した部分は一度なめる分だけを手間に数え、変化のない塊として前に付ける。
 * Myersも共通の先頭は最初の対角線で読み飛ばすので、外しても結果は変わらない。
 *
 * **共通の末尾は外さない**。外すと、文末の「ます。」のような共通の字を先に確定させてしまい、
 * 追加した文の途中で強調が切れる。jsdiffに渡せば写した元と同じ位置で割る
 * (実際の履歴350組で、末尾も外すと47組、先頭だけなら0組が写した元と違う整列になった)。
 *
 * 残りの片側が空なら編集は確定しているので、jsdiffを通さず返す(見積もりが悲観に振れないように)。
 */
export const boundedDiff = <T>(
  left: T[],
  right: T[],
  limit = Number.POSITIVE_INFINITY,
): ChangeObject<T[]>[] | undefined => {
  const shortest = Math.min(left.length, right.length);
  let head = 0;
  while (head < shortest && left[head] === right[head]) head += 1;
  const oldMiddle = left.slice(head);
  const newMiddle = right.slice(head);
  const total = oldMiddle.length + newMiddle.length;
  const wrap = (rest: ChangeObject<T[]>[]): ChangeObject<T[]>[] =>
    head
      ? [{ value: left.slice(0, head), count: head, added: false, removed: false }, ...rest]
      : rest;
  /* 共通の部分を突き合わせた手間。両側を一度ずつなめる */
  const scanned = 2 * head;
  if (oldMiddle.length === 0 || newMiddle.length === 0) {
    if (total > limit) return undefined;
    spendDiffWork(scanned + total);
    return wrap([
      ...(oldMiddle.length
        ? [{ value: oldMiddle, count: oldMiddle.length, added: false, removed: true }]
        : []),
      ...(newMiddle.length
        ? [{ value: newMiddle, count: newMiddle.length, added: true, removed: false }]
        : []),
    ]);
  }
  spendDiffWork(scanned);
  const shorter = Math.min(oldMiddle.length, newMiddle.length);
  const affordable = Number.isFinite(limits.work)
    ? editsWithin(limits.work - spent, shorter, total)
    : Number.POSITIVE_INFINITY;
  const cap = Math.min(limit, affordable, total);
  if (cap < 0) throw new MarkdownDiffLimitError("work");
  const changes = diffArrays(oldMiddle, newMiddle, { maxEditLength: cap });
  if (!changes) {
    spendDiffWork(editWork(cap, shorter, total));
    if (affordable < limit) throw new MarkdownDiffLimitError("work");
    return undefined;
  }
  let edits = 0;
  for (const change of changes) {
    if (change.added || change.removed) edits += change.count ?? change.value.length;
  }
  spendDiffWork(editWork(edits, shorter, total));
  return wrap(changes);
};

/**
 * 図は対にできなくても削除と追加で両方描ける。座標が少しずつ変わった図を対にできるよう、
 * 文書内のSVGで200万単位を共有する。使い切った後も小さな変更を拾うため、各図には原文を
 * 2回走査する分を残す。片側512 KiBがすべて図でも合計約410万単位以内。本文の残りの半分は使わない。
 */
export const boundedSvgDiff = (left: string[], right: string[], threshold: number) => {
  if (!Number.isFinite(limits.work)) return boundedDiff(left, right, threshold);
  const total = left.length + right.length;
  const work = Math.max(2 * total, 2_000_000 - svgSpent);
  // 共通の先頭を除く前なので、対角線を端で打ち切れない場合で見積もる。
  const limit = editsWithin(Math.min(work, Math.floor((limits.work - spent) / 2)), total, total);
  if (limit < 0) return undefined;
  const before = spent;
  const changes = boundedDiff(left, right, Math.min(threshold, limit));
  svgSpent += spent - before;
  return changes;
};
