/**
 * 箇条書きの行頭の「ラベル: 」。
 *
 * `- 理由: …` `- 検証: …` の形は、箇条書きで多く使われる。
 * ラベルを塗りで描き、拾い読みできるようにする。1段目は灰の塗りに白抜きの字、2段目以降は淡い塗りに
 * 本文の字の色(色は `markdown.css`)。
 *
 * **字としての `:` は残す**。描く側はコロンを見せないだけで、選んでコピーした文字列は `理由: …` のまま。
 *
 * 書き手が太字にした `**理由**: ` `**理由:** ` も同じ塗りで描く。
 * 太字のラベルだけ素の太字に残すと、同じ本文の中で塗りと太字のラベルが混ざって並ぶ。
 */
import type { BlockStatus, MarkedRun } from "./markdown-diff";
import type { InlineToken } from "./message-tokens";

/**
 * この字数を超えるラベルは、塗りのまま行の中で折り返してよい。
 * 短いラベルは折り返しで塗りが割れないよう1かたまりで描く(`markdown.css` の `.is-long`)。
 */
const NOWRAP_LABEL_CHARS = 12;

/**
 * 行頭から `:` まで。ラベルの後ろは空白1つか行末(子項目の見出しとしての `- 選択肢:`)。
 * ここで見る「行末」は**このトークンの字の終わり**でしかないので、行の終わりかは呼ぶ側が確かめる。
 *
 * `18:43` や `https://` はコロンの後ろに空白が無いので拾わない。
 * ラベルにコロン・括弧・記号類・句読点を含めない。
 * 句読点は `推奨はA。理由: …` `無料プランの上限。出典: …` のような文を外す。
 *
 * **字数と空白は問わない**。`GitHub Release: …` `docs/credits.md を新設: …` もラベル。
 * コマンドはインラインコードで書かれ、先頭がコードの行はそもそも拾わないので、空白で外す必要がない。
 * 数字だけ(`0: …`)もラベル。番号を振った問いへの回答で、同じ並びの `4〜9: …` と揃える。
 */
const LABEL = /^([^\n:：()（）[\]`*_~<>"'|。、，．！？!?「」『』]+):( |$)/u;

export type BulletLabel = {
  /** 塗りの中に出す字(コロンを含まない) */
  label: string;
  /** 長いラベル。塗りのまま折り返してよい */
  long: boolean;
  /** ラベルと `:` を除いた残り。後ろの空白は残す(コピーで `理由: …` に戻るため) */
  tokens: InlineToken[];
};

/**
 * 先頭の字列がラベルで始まれば、ラベルと `:` を切り出した残りの字列を返す。
 *
 * `lineEnds` は「この字列の後ろに行の続きが無いか」。`:` が字列の終わりに来たとき、
 * **後ろに別のトークン・差分の印が続くなら行末ではない** ── `理由:**遅い**` の先頭トークンは
 * `理由:` で終わるが、行は空白なしで続いている。
 */
const splitLabelText = (
  text: string,
  lineEnds: boolean,
): { label: string; long: boolean; rest: string } | null => {
  const match = LABEL.exec(text);
  if (!match) return null;
  const label = match[1]!;
  /* `foo : …` のように空白で始まる・終わるものは、ラベルの切れ目が読めない */
  if (label.trim() !== label) return null;
  if (match[2] === "" && !lineEnds) return null;
  const long = [...label].length > NOWRAP_LABEL_CHARS;
  return { label, long, rest: text.slice(label.length + 1) };
};

/** 切り出した残りの字列を、後ろのトークンの前へ戻す(空なら足さない) */
const withRest = (rest: string, tail: InlineToken[]): InlineToken[] =>
  rest ? [{ kind: "text", text: rest }, ...tail] : tail;

/**
 * 太字で書かれたラベル(`**理由**: …` / `**理由:** …`)を切り出す。
 *
 * 太字の中身と、続く地の文の頭をつないで同じ規則で判定し、**ラベルが太字の中身とちょうど一致するときだけ**
 * 拾う ── `**理**由: …` のように太字がラベルの途中で切れる行は、どこまでがラベルか書き手の意図が読めない。
 * 塗りの中は太字にしない。太字だったことは、塗りに置き換わって消える。
 */
const splitStrongLabel = (
  head: Extract<InlineToken, { kind: "strong" }>,
  tail: InlineToken[],
  lineEnds: boolean,
): BulletLabel | null => {
  const [next, ...after] = tail;
  const follows = next?.kind === "text" ? next.text : "";
  const rest = next?.kind === "text" ? after : tail;
  const split = splitLabelText(head.text + follows, lineEnds && rest.length === 0);
  if (!split) return null;
  if (split.label !== head.text && `${split.label}:` !== head.text) return null;
  return { label: split.label, long: split.long, tokens: withRest(split.rest, rest) };
};

/** トークンの先頭からラベルを切り出す。`lineEnds` はトークン列の後ろに行の続きが無いか */
const splitLabelTokens = (tokens: InlineToken[], lineEnds: boolean): BulletLabel | null => {
  const [head, ...tail] = tokens;
  if (head?.kind === "strong") return splitStrongLabel(head, tail, lineEnds);
  if (head?.kind !== "text") return null;
  const split = splitLabelText(head.text, lineEnds && tail.length === 0);
  if (!split) return null;
  return { label: split.label, long: split.long, tokens: withRest(split.rest, tail) };
};

/** 箇条書きの1行のトークンからラベルを切り出す。ラベルで始まらなければ `null` */
export const bulletLabel = (tokens: InlineToken[]): BulletLabel | null =>
  splitLabelTokens(tokens, true);

export type BulletRunsLabel = { label: string; long: boolean; runs: MarkedRun[] };

/**
 * 描画差分の1行(`MarkedRun[]`)からラベルを切り出す。`status` はその行のブロックの状態。
 *
 * **ラベルとコロンが変わっていない印(`equal`)に収まるときだけ**拾う。一部だけ変わった行で
 * ラベル自体を足した・消した・書き換えたものは、塗りを描かずに素の字のまま出す
 * ── 塗りの上に `ins` / `del` を重ねると、何が変わったのかが塗りに埋もれる。
 *
 * **行がまるごと追加・削除されたブロック(`added` / `removed`)は印に関わらず拾う**。
 * 行全体が変わっているので、塗りに埋もれる「どこ」が無い。切り出した残りは元の印のまま返す。
 */
export const bulletRunsLabel = (runs: MarkedRun[], status: BlockStatus): BulletRunsLabel | null => {
  const [head, ...tail] = runs;
  if (!head) return null;
  const whole = status === "added" || status === "removed";
  // TSUZURA: 装飾を変えたラベルも、行内の強調が消えないように本文のまま描く。
  if ((head.mark !== "equal" || head.before) && !whole) return null;
  /* `理由:遅い` → `理由:重い` は `equal` が `理由:` で切れる。後ろに印が続くなら行末ではない */
  const split = splitLabelTokens(head.tokens, tail.length === 0);
  if (!split) return null;
  return {
    label: split.label,
    long: split.long,
    runs: split.tokens.length ? [{ mark: head.mark, tokens: split.tokens }, ...tail] : tail,
  };
};
