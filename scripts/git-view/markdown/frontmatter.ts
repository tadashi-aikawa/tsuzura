/**
 * frontmatterの字面を読む純関数。**差分画面のバーとノート詳細のパネルが共有する**
 * (読み方が2箇所に分かれると、同じノートが画面ごとに違うキーの並びで見える)。
 *
 * **YAMLとして解釈しない** ── どちらの画面も「ノートに何が書かれているか」を見せるのが役目で、
 * 解釈した値を並べるとそこからずれる。
 */

/**
 * frontmatterを剥がす。**`---` で始まり `---` で閉じる先頭ブロックだけ**を見る。
 *
 * 本文に混ぜないのは、あれが「読む文書」ではなく**ノートの属性表**だからで、
 * 描画差分に流すと `status: doing` の1文字が段落の変更と同じ重さで並ぶ
 * (属性は本文の上のバーへ出す)。
 *
 * 閉じ `---` が無ければ**frontmatterではない**と読む(本文が丸ごと消えるほうが害が大きい)。
 * 区切りの行は前後の空白を許すが、`--- ` の後ろに字があるものは水平線として本文へ残す。
 *
 * `bodyLine` は**本文の1行目がファイルの何行目か**(1始まり)。行番号の列に出す数は
 * ソースタブと同じ**ファイルの行番号**でなければならないので、剥がした丈をここで返す
 * ── 本文の中で数え直すと、属性表の行数だけ全部の番号がずれる。
 */
export const splitFrontmatter = (
  text: string,
): { frontmatter: string | null; body: string; bodyLine: number } => {
  const lines = text.split("\n");
  if (lines[0]?.trim() !== "---") return { frontmatter: null, body: text, bodyLine: 1 };
  const close = lines.findIndex((line, at) => at > 0 && line.trim() === "---");
  if (close === -1) return { frontmatter: null, body: text, bodyLine: 1 };
  return {
    frontmatter: lines.slice(1, close).join("\n"),
    body: lines.slice(close + 1).join("\n"),
    bodyLine: close + 2,
  };
};

/** frontmatterの1項目。値は**書かれたままの文字列**(空文字はキーが在って値が空) */
export type FrontmatterEntry = { key: string; value: string };

/**
 * frontmatterのキーと値を**書かれた順に、重複も潰さず**並べる。
 *
 * 続く行(リストの項目・折り返し)は**直前のキーの値に改行で足す**。
 * 行頭のインデントだけを落とし、項目の区切りと `- ` は残す。
 *
 * 重複を潰さないのは、ノート詳細のパネルが**生値を確かめる場所**だから ── 同じキーが
 * 2回書かれているノートこそ確かめたいノートで、後勝ちで1つに畳むと書き間違いが見えなくなる。
 */
export const frontmatterEntries = (text: string | null): FrontmatterEntry[] => {
  const entries: FrontmatterEntry[] = [];
  if (text === null) return entries;
  for (const line of text.split("\n")) {
    const head = /^([^\s:#][^:]*):(.*)$/.exec(line);
    if (head) {
      entries.push({ key: head[1].trim(), value: head[2].trim() });
      continue;
    }
    const last = entries.at(-1);
    if (!last || !line.trim()) continue;
    last.value = last.value ? `${last.value}\n${line.trim()}` : line.trim();
  }
  return entries;
};

/**
 * キー→値の辞書。**差分画面が「このキーの字面が変わった」を引くための形**で、
 * 同じキーが2回あれば後勝ちになる(`Map` の性質のまま)。
 */
export const frontmatterFields = (text: string | null): Map<string, string> =>
  new Map(frontmatterEntries(text).map((entry) => [entry.key, entry.value]));
