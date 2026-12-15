/**
 * callout の**種別 → 見た目**(本文の admonition / callout をコンテナとして描く)。
 *
 * コンテナそのものは種別の字面を運ぶ(`MessageBlock` の `callout.type`)。**色とアイコンを
 * 決めるのは描く側の判断**なので、対応表はトークナイザではなくここに置く
 * ── 描画差分のキー(`blockKey`)は字面のままの種別を見るので、
 * ここで畳んだ結果が「変わった / 変わっていない」の判断に混ざらない。
 *
 * ## 見た目が5つしかない理由
 *
 * 色相を増やすほど差分の緑と赤や見出しの藍と競うので、琥珀・赤・藍・緑の4つ + 無彩色に絞る。
 * だから GitHub の alert 5種(note / tip / important / warning / caution)を骨格にして、
 * MkDocs と Obsidian の語彙をそこへ寄せる。
 *
 * ## 表に載っていない種別はnoteの見た目で描く
 *
 * TSUZURA: 写した元は無彩色(`unknown`)へ縮退する。TSUZURAはMarkdownプレビューが未知の種別に
 * noteの色とアイコンを使うのにそろえ、描画差分でも同じ種別が同じ見た目になるようにした。
 * `unknown` は型に残すが、`calloutFace` は返さない。
 */

/** コンテナが着る見た目。**色とアイコンの単位**で、種別の字面そのものではない */
export type CalloutFace = "note" | "tip" | "important" | "warning" | "caution" | "unknown";

/**
 * 種別の字面 → 見た目。**両処理系が文書で定義している語だけ**を載せる。
 *
 * 迷いどころは3つあって、いずれも**強い側へ倒す**(見落とすより強く出るほうが害が小さい):
 *
 * - `caution` は琥珀ではなく赤。Obsidianは warning の別名として扱うが、
 *   GitHub の alert では最も強い赤で、**アイコン(八角形の停止標識)もそちら**
 * - `bug` / `failure` / `error` は赤。どれも「壊れている」を言う語
 * - `question` / `example` / `quote` は藍(note と同じ背景でアイコンだけが違う)。
 *   **無彩色にしない**のは、無彩色を「知らない種別」の印として取ってあるから
 */
const FACES: Record<string, CalloutFace> = {
  /* 藍。補足・引用・例 */
  note: "note",
  info: "note",
  abstract: "note",
  summary: "note",
  tldr: "note",
  todo: "note",
  /*
   * TSUZURA: 質問の語は琥珀、例は栞へ寄せる。Markdownプレビュー(`markdown-preview.js` の `calloutColor`)と
   * 同じ色で描き、同じファイルがプレビューと差分で別の色に見えないようにする
   */
  question: "warning",
  help: "warning",
  faq: "warning",
  example: "important",
  quote: "note",
  cite: "note",
  /* 緑。うまくいく話 */
  tip: "tip",
  hint: "tip",
  success: "tip",
  check: "tip",
  done: "tip",
  /* 藍(栞のアイコン)。「先に読む」 */
  important: "important",
  /* 琥珀。気をつける */
  warning: "warning",
  attention: "warning",
  /* 赤。戻せない・壊れている */
  caution: "caution",
  danger: "caution",
  error: "caution",
  failure: "caution",
  fail: "caution",
  missing: "caution",
  bug: "caution",
};

/**
 * その種別が着る見た目。**表に無ければ `note`**(TSUZURA: 写した元は `unknown`。下のコメントを参照)。
 *
 * 種別は `message-tokens.ts` が小文字化して運んでいるが、**ここでももう1度落とす**
 * ── この関数は種別の字面を受け取る誰からでも呼べる形にしておく(表の引き方を2つ持たない)。
 */
/*
 * TSUZURA: 表に無い種別はnoteの色とアイコンで描く。Markdownプレビューが未知の種別にnoteの色を使うのに
 * そろえる(`unknown` の無彩色は使わない)
 */
export const calloutFace = (type: string): CalloutFace => FACES[type.toLowerCase()] ?? "note";
