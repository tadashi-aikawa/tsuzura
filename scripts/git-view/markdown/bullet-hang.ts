/**
 * 箇条書きの1項目のぶら下げ幅。
 *
 * 記号を**行の頭のインライン**に置き、行の左の余白をこの幅だけ取って、記号を同じ幅だけ左へ戻す。
 * 折り返した2行目は余白の位置から始まるので、記号の下へ回り込まない。
 *
 * flexで記号と本文を並べていた頃は、Chromeが2つを別の塊として扱い、
 * **選んでコピーした文字列で記号の後ろに改行が入った**(`"1.\n本文"`。実測)。
 * インラインに置けば `1. 本文` のまま写る。その代わり記号の幅を測れないので、ここで見積もる。
 */

/** 記号・チェックボックス・本文の間の空き(flexの `gap` だった頃と同じ) */
const GAP_EM = 0.35;
/** チェックボックスの丸の幅(`TaskCheckbox.vue` の `.task-checkbox`) */
const CHECKBOX_EM = 0.95;

export type BulletHang = {
  /** 記号を出すか。タスクリストは番号付きのときだけ記号も出す */
  showMarker: boolean;
  /** CSSの長さ。記号の字数は `ch` で見積もる(番号の数字は `0` と同じ幅) */
  width: string;
};

/**
 * 記号の幅を `ch` で見積もる。数字と中黒は1字、番号の後ろの `.` `)` は半字
 * ── 全部を1字で数えると、番号付きだけ本文が約0.25em右へずれた(実測)。
 */
const markerCh = (marker: string): number =>
  [...marker].reduce((sum, char) => sum + (char === "." || char === ")" ? 0.5 : 1), 0);

export const bulletHang = (bullet: {
  marker: string;
  ordered?: true;
  checked?: boolean;
}): BulletHang => {
  const hasCheckbox = bullet.checked !== undefined;
  const showMarker = !hasCheckbox || bullet.ordered === true;
  const parts: string[] = [];
  if (showMarker) parts.push(`${markerCh(bullet.marker)}ch`);
  if (hasCheckbox) parts.push(`${CHECKBOX_EM}em`);
  const gaps = parts.length * GAP_EM;
  parts.push(`${Math.round(gaps * 100) / 100}em`);
  return { showMarker, width: `calc(${parts.join(" + ")})` };
};
