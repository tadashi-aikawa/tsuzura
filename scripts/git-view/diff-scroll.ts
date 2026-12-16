/**
 * 差分の本文(スクロールする `.body`)の中で位置を測り、変更のかたまりや見出しへ寄せる。
 * parliamentの `diff-scroll.ts` から、かたまりと見出しへ寄せる部分を写した。
 *
 * 行の名指しだけが描画差分とソース差分で違う(描画は `data-row`、ソースは `@git-diff-view` の `data-line`)。
 * 寄せ方(先頭を置く範囲・一瞬で飛ぶ)は1つに保つ。
 */
import type { MarkdownRowKey } from "./markdown/diff-view";

/**
 * 移動先のかたまりの先頭を置く範囲。本文の見える高さに対する比で、
 * 丈が本文の20%までなら上から40%、50%を超えたら25%に置き、その間は丈に応じて動く(かたまりを縦の中央に置く)。
 * 本文の高さはウィンドウとレイアウトで変わるので、pxではなく比で持つ。
 */
const LEAD_MAX = 0.4;
const LEAD_MIN = 0.25;

/** 描画差分の行。`MarkdownDiffBody` が付ける `data-row` で名指しする */
export const rowElement = (scroller: HTMLElement | null, at: MarkdownRowKey): HTMLElement | null =>
  scroller?.querySelector<HTMLElement>(`[data-row="${at}"]`) ?? null;

/**
 * ソース差分の行。`@git-diff-view` が付ける表示行の番号(`data-line`)で名指しする。
 * `@@` の見出し行は `12-hunk` のような別の値を持つので、完全一致では中身の行だけが返る。
 */
export const sourceRowElement = (scroller: HTMLElement | null, line: number): HTMLElement | null =>
  scroller?.querySelector<HTMLElement>(`[data-line="${line}"]`) ?? null;

/**
 * 本文の中での上端(px)。`offsetTop` は最も近い `position` を持つ祖先からの距離で、
 * 途中の要素のCSSで基準が入れ替わるので使わない。
 */
export const offsetWithin = (el: HTMLElement, scroller: HTMLElement): number =>
  el.getBoundingClientRect().top - scroller.getBoundingClientRect().top + scroller.scrollTop;

/**
 * かたまりへ寄せる。かたまりを縦の中央に置き、先頭の位置は `LEAD_MIN`〜`LEAD_MAX` に収める。
 * 本文に収まらないかたまりは上から1/4で止め、続きが下へ伸びる姿にする。
 * 端では寄せきらず、動かせるだけ動いて止まる。
 * `scrollIntoView` は祖先まで動かすので使わない。飛ぶのは一瞬で、連打しても押した回数と着いた場所が合う。
 */
const scrollTo = (scroller: HTMLElement, head: HTMLElement, tail: HTMLElement): void => {
  const view = scroller.clientHeight;
  const top = offsetWithin(head, scroller);
  const bottom = offsetWithin(tail, scroller) + tail.offsetHeight;
  const centered = (view - (bottom - top)) / 2;
  const lead = Math.min(Math.max(centered, view * LEAD_MIN), view * LEAD_MAX);
  scroller.scrollTo({ top: Math.max(0, top - lead), behavior: "instant" });
};

/** 描画差分のかたまりへ寄せる(`endAt` はかたまりの末尾の行) */
export const scrollToRow = (
  scroller: HTMLElement | null,
  at: MarkdownRowKey,
  endAt: MarkdownRowKey,
): void => {
  if (!scroller) return;
  const head = rowElement(scroller, at);
  if (!head) return;
  scrollTo(scroller, head, rowElement(scroller, endAt) ?? head);
};

/** ソース差分のかたまりへ寄せる(`endLine` はかたまりの末尾の行) */
export const scrollToSourceRow = (
  scroller: HTMLElement | null,
  line: number,
  endLine: number,
): void => {
  if (!scroller) return;
  const head = sourceRowElement(scroller, line);
  if (!head) return;
  scrollTo(scroller, head, sourceRowElement(scroller, endLine) ?? head);
};

/**
 * 見出しへ寄せるときに上へ残す余白(本文の見える高さに対する比)。
 * 探しているのはその下に続く節なので、かたまりより浅く、切れていないと分かるだけの余白にする。
 */
const HEADING_LEAD = 0.08;

/** 見出しの行へ寄せる(アウトラインから飛ぶ)。飛び方はかたまりと同じ */
export const scrollToHeading = (scroller: HTMLElement | null, at: number): void => {
  if (!scroller) return;
  const head = rowElement(scroller, at);
  if (!head) return;
  const top = offsetWithin(head, scroller) - scroller.clientHeight * HEADING_LEAD;
  scroller.scrollTo({ top: Math.max(0, top), behavior: "instant" });
};
