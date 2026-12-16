/**
 * Markdown描画差分の**見出しのアウトライン**。整列済みの行(`MarkdownDiffRow[]`)から目次の項目を組む**純関数**。
 * parliamentの `markdown-outline.ts` を写した(仕様はparliamentの `docs/diff-view-screen.md` の「見出しのアウトライン」)。
 * TSUZURAの描画差分は削除を畳まないので、消えた見出しも項目になる。
 *
 * ## 材料は整列済みの行そのもの
 *
 * 新旧の原文をもう一度読んで見出しを拾い直さない。**本文が見ているのと同じ `rows`**
 * を投影するので、「どこが変わったか」の判断が本文と目次で食い違うことが**原理的に起きない**
 * ── 拾い直すと、整列(`alignMarkdownBlocks`)が対にした見出しを目次だけが別物と読む、
 * といったずれが**気づけない形で**入る。
 *
 * 飛び先も同じ理由で行のキー(`MarkdownDiffRow.at` = DOMの `data-row`)にする。
 * 「n個目の見出し」で数えると、削除の畳みや展開で数え方が変わった瞬間に静かにずれる。
 *
 * ## 印は「その節に含まれる変更」
 *
 * 見出し**そのもの**の状態(追加・削除された見出し行)ではない。実測で追加された見出し行は
 * 1コミットあたり平均0.7個しかなく、見出しの状態だけを出すとほとんどの差分で1つも光らない
 * ── 読み手が知りたいのは**どの節に変更が集まっているか**のほう。
 *
 * **見出しの行自身もその節の一部**として数えるので、追加された見出しは必ず緑・
 * 削除された見出しは必ず赤になる(印の規則を2本持たずに済む)。
 *
 * ## 節は「次の見出しまで」(子の節を含めない)
 *
 * 見出しのレベルに関わらず、**次の見出しの手前まで**が1つの節。子孫まで含めると、
 * 全部が1つの `# 見出し` の下にあるノートで**目次の全部が光って何も指さなくなる**
 * ── 目次は畳めない(全項目が常に見えている)ので、子の変更は子の項目が答えれば足りる。
 *
 * 切り出しそのものは `diff-view.ts` の `markdownSections` に置いて**畳みと共有する**
 * ── 本文の畳みも節を単位にしているので、切り方が2本あると
 * **目次で1項目に見えているものが畳みでは2つに割れる**。
 *
 * ## 最初の見出しより前は項目にしない
 *
 * 冒頭の段落に変更があっても項目は生えない。**文書の先頭は目次が無くてもいちばん
 * 辿り着きやすい場所**(`gg` と、コンテナを上端まで送るだけ)なので、そのために
 * 「(冒頭)」のような**書かれていない見出し**を発明するほうが害が大きい。
 * 変更が在ること自体は右のバーが言う。
 */
import type { MarkdownDiffRow } from "./diff-view";
import { changedHunks, markdownSections } from "./diff-view";
import { sideText } from "./markdown-diff";

/**
 * 項目の印。**右のバー(`DiffChangeRail`)と同じ語彙**(緑=足した / 赤=消した / 両方)。
 * 変更が1つも無い節は `null` ── 色を持たないことが「ここは変わっていない」の返事。
 */
export type OutlineTone = "add" | "del" | "both" | null;

/** 目次の1項目。**1つの見出しと、その節の状態**を持つ */
export type OutlineItem = {
  /** 飛び先の行のキー(`data-row`)。見出しの行そのもの */
  at: number;
  /** 見出しのレベル(1〜6)。**書かれたままの値**(字下げには `depth` を使う) */
  level: number;
  /**
   * 字下げの段数(0起点)。**文書内の最小のレベルからの相対**で、上限は `MAX_DEPTH`
   * ── `##` から始まるノートで左に2段ぶんの空きを作らないため、
   * また深い見出しが狭い列の外へ流れ出さないため。
   */
  depth: number;
  /** 項目に出す字。**新しい側の見出し**(消えた見出しだけ旧側の字が出る) */
  text: string;
  /** 改名前の見出し。無ければ `null`(`title` に添える) */
  before: string | null;
  /** この見出し自体がこの版で消えたか(打ち消し線で出す) */
  removed: boolean;
  /** その節に含まれる変更 */
  tone: OutlineTone;
};

/**
 * 字下げの上限。**4段(0〜3)まで**。`###### ` まで素直に下げると、
 * 264pxの列で見出しの字が数文字しか残らない ── 深さはレベルの相対順で足りる。
 */
export const MAX_DEPTH = 3;

/** 組み立て中の項目。`add` / `del` を畳んでから `tone` にする */
type Draft = Omit<OutlineItem, "depth" | "tone"> & { add: boolean; del: boolean };

/**
 * 目次の項目を組む。**入力は畳む前の行**(`foldRemovedBlocks` 済み・`foldUnchangedRows` の前)。
 *
 * 「削除を畳む」がONのとき、消えた見出しは `folded` の1行へ吸われて**項目にならない**
 * ── 畳みは「消えた側を読まない」という選択なので、目次だけがそこへ飛べるのは筋が通らない。
 * 節の印が赤くなる形で、消えた本文が在ったことは残る。
 *
 * **字を持たない見出し**(`## ` のように記号のあとが空白だけの行)は項目にしない
 * ── 押しても何も名乗らない項目は目印にならず、目次の丈だけを食う。
 *
 * **空白の無い `##` は見出しではない**。`message-tokens.ts` の `HEADING` が
 * 記号のあとの空白を必須にしているので、あれは「`##` と書かれた段落」として描かれる
 * ── 本文がそう描いている以上、目次も節を切らない(2026-08-30 Codexレビュー2周目で
 * 「切るべき」と指摘されたが、**目次は本文の投影**という線のほうを採った。
 * ここで切ると、見出しに見えない行で節が変わる)。
 */
export const outlineItems = (rows: readonly MarkdownDiffRow[]): OutlineItem[] => {
  const drafts: Draft[] = [];
  /*
   * 節の切り出しは**畳みと同じ関数**(`markdownSections`)。字を持たない見出しは
   * 項目にならないが**節はそこで切れる**ので(2026-08-30 Codexレビュー P1)、
   * 名前の無い節に足された段落がその手前の見出しの印を光らせることはない
   * ── 「項目にしない」と「節を区切らない」は別の判断で、後者は共有の側が持つ。
   */
  for (const section of markdownSections(rows)) {
    if (section.head === null) {
      /*
       * **消えた見出しの節は、赤を手前の項目が引き受ける**(2026-08-30)。
       * 節としては切れる(本文の畳みが手前の節を巻き込まないため)が、
       * 目次には項目が生えないので、ここで赤を渡さないと**消えた本文が
       * 目次から丸ごと消える** ── 「消えた側を読まない」は飛び先を持たないという意味で、
       * 消えたことまで黙る意味ではない。
       *
       * 冒頭・字を持たない見出しの節は**渡さない** ── あちらは在る見出しの下なので、
       * 手前の項目へ付け替えると**書かれている節の印が別の節の変更で光る**。
       */
      const first = rows[section.from];
      const previous = drafts.at(-1);
      if (first?.kind === "folded" && previous) previous.del = true;
      continue;
    }
    const head = rows[section.from];
    if (head?.kind !== "block" || head.block.kind !== "heading") continue;
    const block = head.block;
    const after = sideText(block.runs, "new");
    const before = sideText(block.runs, "old");
    const change = changedHunks(rows.slice(section.from, section.to)).reduce(
      (total, hunk) => ({
        add: total.add || hunk.tone !== "del",
        del: total.del || hunk.tone !== "add",
      }),
      { add: false, del: false },
    );
    drafts.push({
      at: head.at,
      level: block.level,
      text: after || before,
      before: after !== "" && before !== "" && after !== before ? before : null,
      removed: block.status === "removed",
      add: change.add,
      del: change.del,
    });
  }
  const top = Math.min(...drafts.map((draft) => draft.level));
  return drafts.map(({ add, del, ...item }) => ({
    ...item,
    depth: Math.min(item.level - top, MAX_DEPTH),
    tone: add && del ? "both" : add ? "add" : del ? "del" : null,
  }));
};

/** 節の印の読み。**行頭の色のバーと同じことを字で言う**(`outlineTitle` が添える) */
const TONE_LABEL = {
  add: "この節に追加あり",
  del: "この節に削除あり",
  both: "この節に追加と削除あり",
} as const;

/**
 * 項目の `title`(2行で打ち切った字の全文 / 見出しの変化 / 節の印)。
 *
 * **3つを同じ1つに載せる** ── 別々の属性にすると、長い見出しが改名されたときに
 * どちらか一方しか読めない。
 *
 * **節の印を字でも言う**(2026-08-30 Codexレビュー P2)。行頭のバーは緑と赤の
 * 3pxしかなく、**色でしか語っていない** ── 読み上げにも色覚にも届かない。
 * 見える字(項目名)は名前のままにして、印は**説明**の側へ足す
 * ── `aria-label` で名前ごと差し替えると、画面に見えている字と読み上げが食い違う。
 */
export const outlineTitle = (item: OutlineItem): string => {
  /* 消えた見出しの「この節に削除あり」は、直前で言ったことの言い直しなので出さない */
  const tone = item.removed && item.tone === "del" ? null : item.tone;
  const notes = [
    item.removed ? "この版で削除された見出し" : item.before ? `変更前: ${item.before}` : null,
    tone ? TONE_LABEL[tone] : null,
  ].filter((note) => note !== null);
  return notes.length ? `${item.text}(${notes.join(" / ")})` : item.text;
};

/**
 * いま居る節の項目(`at`)。**その行を含む節**、つまり `at` を超えない最後の見出し。
 *
 * `null` = 現在地なし ── 現在地そのものが無いとき(`gg` / `G` の直後)と、
 * 最初の見出しより前に居るときの2つ。**どちらでも項目は1つも光らない**
 * (光らせる相手が居ないのに、いちばん近い項目を選ぶのは推定を確定として出すこと)。
 */
export const currentOutlineAt = (
  items: readonly OutlineItem[],
  at: number | null,
): number | null => {
  if (at === null) return null;
  let found: number | null = null;
  for (const item of items) {
    if (item.at > at) break;
    found = item.at;
  }
  return found;
};
