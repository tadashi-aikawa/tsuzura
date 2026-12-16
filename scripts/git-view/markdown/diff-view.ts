/**
 * Markdownの描画差分が使う純関数。**DOMもgitも見ない**。
 * frontmatterの差分、`.md` かどうか、削除と変更の無い節の畳み方、変更のかたまり。
 *
 * 移植元は parliament の 23bdd6d93e6134d804b59e83720d1c36f6947d08 の
 * `packages/web/src/diff-view.ts`。コミットの作者・作業場所・キーの一覧など、
 * 写した元の差分画面だけが使う関数は写していない。
 */
// TSUZURA: frontmatterの値の行も、本文と同じ計算量の予算の中で比べる(`diff-budget.ts`)。
import { boundedDiff } from "./diff-budget";
import { frontmatterFields } from "./frontmatter";
import type { BlockSpan, MarkdownDiffBlock } from "./markdown-diff";
import { inlineRuns, sideText } from "./markdown-diff";

/** frontmatterの全項目。`null` はキーが無い側、空文字はキーが在って値が空の側。 */
export type FrontmatterField = {
  key: string;
  old: string | null;
  new: string | null;
  status: "equal" | "modified" | "added" | "removed";
};

export type FrontmatterValueRow = {
  status: "equal" | "added" | "removed";
  text: string;
  runs: { text: string; changed: boolean }[];
};

/** 値の行を元の順に整列する。スカラー同士だけは従来どおり文字単位でも強調する。 */
export const frontmatterValueRows = (field: FrontmatterField): FrontmatterValueRow[] => {
  const oldLines = field.old === null ? [] : field.old.split("\n");
  const newLines = field.new === null ? [] : field.new.split("\n");
  if (field.status === "modified" && oldLines.length === 1 && newLines.length === 1) {
    const runs = inlineRuns(
      [{ kind: "text", text: oldLines[0] }],
      [{ kind: "text", text: newLines[0] }],
    );
    const side = (status: "removed" | "added"): FrontmatterValueRow => ({
      status,
      text: status === "removed" ? oldLines[0] : newLines[0],
      runs: runs
        .filter((run) => run.mark !== (status === "removed" ? "ins" : "del"))
        .map((run) => ({
          text: run.tokens.map((token) => token.text).join(""),
          changed: run.mark === (status === "removed" ? "del" : "ins"),
        })),
    });
    return [side("removed"), side("added")];
  }
  return boundedDiff(oldLines, newLines)!.flatMap((change): FrontmatterValueRow[] =>
    change.value.map((text) => ({
      status: change.removed ? "removed" : change.added ? "added" : "equal",
      text,
      runs: [{ text, changed: !!change.removed || !!change.added }],
    })),
  );
};

/**
 * 全キーを**新しい側の並び順**で出す。消えたキーは旧側の隣接キーを手掛かりに差し込む。
 *
 * 並びを新しい側に合わせるのは、読み手が見ているのが「いまのノート」だから
 * ── 旧側の順で出すと、キーを並べ替えただけの変更で全項目が動いたように見える。
 */
export const frontmatterDiffFields = (
  oldText: string | null,
  newText: string | null,
): FrontmatterField[] => {
  const oldFields = frontmatterFields(oldText);
  const newFields = frontmatterFields(newText);
  /*
   * TSUZURA: 写した元は消えたキーごとに、作りかけの一覧を先頭から探して差し込んでいた
   * (`findIndex` と `splice`)。数万キーを消すと二乗の時間がかかる(8万キーで約8秒)。
   * 差し込む先ごとに消えたキーをまとめ、最後に新しい側の順で1回だけ組み立てる。結果は写した元と同じ:
   * - 残ったキーの後ろで消えたキーは、旧側の順のまま、その残ったキーの直後へ
   * - 旧側で最初に残ったキーより前で消えたキーは、そのキーの直前へ(残ったキーが無ければ先頭へ)
   */
  const after = new Map<string, FrontmatterField[]>();
  const leading: FrontmatterField[] = [];
  let firstKept: string | null = null;
  let anchor: string | null = null;
  for (const [key, value] of oldFields) {
    if (newFields.has(key)) {
      firstKept ??= key;
      anchor = key;
      continue;
    }
    const field: FrontmatterField = { key, old: value, new: null, status: "removed" };
    if (anchor === null) leading.push(field);
    else {
      const group = after.get(anchor);
      if (group) group.push(field);
      else after.set(anchor, [field]);
    }
  }
  const fields: FrontmatterField[] = firstKept === null ? [...leading] : [];
  for (const [key, value] of newFields) {
    if (key === firstKept) for (const field of leading) fields.push(field);
    const before = oldFields.get(key) ?? null;
    fields.push({
      key,
      old: before,
      new: value,
      status: before === null ? "added" : before === value ? "equal" : "modified",
    });
    for (const field of after.get(key) ?? []) fields.push(field);
  }
  return fields;
};

/**
 * 描画差分の1行ぶん。**畳んだ削除は「何行畳んだか」だけを持つ**
 * ── 中身を持たせると、畳んだのに描画のコストが減らないうえ、
 * 「畳んである」ことの表示が本文と同じ重さで並ぶ。
 */
/**
 * 差分の並べ方。1列(`unified`)と左右(`split`)で、描画差分とソース差分で共通の1つ。
 * 持つのはSwiftで、全Gitビューで共有する。
 */
export type DiffLayout = "split" | "unified";

export type MarkdownDiffRow =
  /** `span` は原文での位置(行番号の列が読む)。**畳みの計算にも使う**(バーに出す行数) */
  | { kind: "block"; at: number; block: MarkdownDiffBlock; span: BlockSpan | null }
  /** 畳んだ削除。`span` は**旧側だけ**(まとめた先頭の行から、合計の行数) */
  | {
      kind: "folded";
      at: number;
      count: number;
      span: BlockSpan | null;
      /**
       * まとめた先頭が**見出しだったか**。消えた見出しは本文として描かれないが、
       * **節はそこで切れる**(`markdownSections`)── 見えないことと、
       * 節の区切りが無いことは別。
       */
      heading: boolean;
    }
  /**
   * 変更の無い節なので**畳んだ区間**(`foldUnchangedRows`)。
   * `at` は**畳んだ先頭のブロックの位置**で、描いている行はそこに居ないので
   * `data-row` は他のどの行とも当たらない ── 展開すると同じ `at` の本文が出る。
   */
  | {
      kind: "gap";
      at: number;
      /** 飲み込んだ**行(整列済みブロック)の数**。`gapCovering` が畳む前の並びを歩く歩幅 */
      count: number;
      /** 飲み込んだ**節の数**。バーの字はこれで名乗る(読み手が数えるのは節のほう) */
      sections: number;
      /** 飲み込んだ**原文の行数**。位置が無ければ 0(バーは行数を名乗らない) */
      lines: number;
    };

/**
 * 削除ブロックを畳む(**既定は畳まない**)。
 *
 * **連続する削除をまとめて1行にする**。1つずつ「削除1行」と出すと、畳んだのに
 * 行数が変わらず、**畳んだ意味が無い**まま印だけが増える。
 *
 * 畳んでも**何も無かったことにはしない** ── 「n個 畳んだ」と件数を出す。
 * 黙って消すと、読み手は消えた側があったことに気づけない。
 */
export const foldRemovedBlocks = (
  blocks: readonly MarkdownDiffBlock[],
  fold: boolean,
  spans: readonly BlockSpan[] = [],
): MarkdownDiffRow[] => {
  const rows: MarkdownDiffRow[] = [];
  blocks.forEach((block, at) => {
    const span = spans[at] ?? null;
    if (!fold || block.status !== "removed" || block.kind === "footnote") {
      rows.push({ kind: "block", at, block, span });
      return;
    }
    /*
     * **消えた見出しは必ず新しい1行を起こす**(手前の削除へ混ぜない)。
     * 見出しは節の切れ目なので、混ぜると**切れ目が1行の中に埋まって消える**
     * ── 消えた節が手前の節に吸われ、変更の無い節まで丸ごと描かれる。
     */
    const heading = block.kind === "heading";
    const last = rows.at(-1);
    if (last?.kind === "folded" && !heading) {
      last.count += 1;
      /* まとめた1行が名乗るのは**先頭の番号と合計の丈**(何行ぶんが視界の外か) */
      if (last.span)
        last.span = { ...last.span, oldLines: last.span.oldLines + (span?.oldLines ?? 0) };
      return;
    }
    rows.push({ kind: "folded", at, count: 1, span, heading });
  });
  return rows;
};

/**
 * 節1つ ── **見出しから次の見出しの手前まで**(`markdownSections`)。
 *
 * `from` / `to` は `rows` の**添字**(`at` ではない)。半開区間で、`to` は含まない。
 */
export type MarkdownSection = {
  /**
   * その節の見出しの行(`MarkdownDiffRow.at`)。**`null` は見出しを持たない節**で、
   * 起こるのは2つ ── 文書の冒頭(最初の見出しより前)と、字を持たない見出し(`## `)の下。
   */
  head: number | null;
  /** 節の最初の行の添字 */
  from: number;
  /** 節の終わりの次の添字 */
  to: number;
};

/**
 * 整列済みの行を**節へ割る**。目次(`outlineItems`)と畳み(`foldUnchangedRows`)が
 * **この1つを共有する** ── 節の切り方を2本持つと、目次で1項目に見えているものが
 * 畳みでは2つに割れる、といったずれが**気づけない形で**入る。
 *
 * ## 切るのは見出しの行、深さは見ない
 *
 * `###` は `##` の節を閉じる。子孫を親の節へ含めない理由は目次と同じで、
 * 全部が1つの `#` の下にあるノートで**節が1つしかない**ことになるため
 * ── そうなると畳みは「全部描く」か「全部畳む」の2択に潰れる。
 *
 * ## 字を持たない見出し・消えた見出しでも節は切れる
 *
 * `## ` のように記号のあとが空白だけの行は**目次の項目にはならない**が、
 * **節はそこで切れる**(`head: null`)。目次の項目にしないのは「押しても何も名乗らない」
 * からで、本文の切れ目が無いという意味ではない。
 *
 * 「削除を畳む」で**消えた見出しが畳まれた1行**(`folded` の `heading`)も同じ扱い
 * ── 見えなくなっても節の切れ目は在る。切らないと、消えた節が**手前の節へ吸われ**、
 * 変更の無い長い節まで丸ごと描かれる。
 *
 * ## 冒頭も1つの節として扱う
 *
 * 最初の見出しより前の行も `head: null` の節にする。**見出しが1つも無い文書**は
 * この節が1つあるだけの姿になり、畳みの規則が**そのまま1本で通る**
 * ── 「節の無い文書」のための場合分けを持たずに済む。
 */
export const markdownSections = (rows: readonly MarkdownDiffRow[]): MarkdownSection[] => {
  const sections: MarkdownSection[] = [];
  rows.forEach((row, index) => {
    /* 畳まれて見えない見出しは**名前を持たない節**を起こす(飛び先にできないので `head` は無し) */
    if (row.kind === "folded" && row.heading) {
      sections.push({ head: null, from: index, to: index + 1 });
      return;
    }
    const heading = row.kind === "block" && row.block.kind === "heading" ? row.block : null;
    if (heading) {
      const text = sideText(heading.runs, "new") || sideText(heading.runs, "old");
      sections.push({ head: text === "" ? null : row.at, from: index, to: index + 1 });
      return;
    }
    const last = sections.at(-1);
    if (!last) {
      sections.push({ head: null, from: index, to: index + 1 });
      return;
    }
    last.to = index + 1;
  });
  return sections;
};

/**
 * 畳むに値する最小のブロック数。**これ未満なら畳まずにそのまま描く**。
 *
 * **数えるのは節ではなくブロック**。
 * 畳んで得るものは「消える行数」なので、**釣り合いを測る物差しは行のまま**
 * ── 節で数えると、見出し1行だけの短い節を2つ畳んで、消える2行と引き換えに
 * バーが1本立つ。1〜2ブロックしか隠れないなら、**読める本文が「押さないと読めないバー」へ
 * 化ける**ぶんだけ損になる。変更が続く区間でバーが何本も並ぶ縞もこれで消える。
 */
export const MIN_FOLDED_BLOCKS = 3;

/**
 * **丸ごと描いてよい節の大きさ**。これを超える節は、
 * 中でも「変更の前後 `INNER_CONTEXT` ブロック」まで畳む。
 *
 * 40は**コンテナの丈が1000pxのときに1画面に収まる行数**(本文1行は24px前後)。
 * 節を丸ごと描く理由が「1つの読む単位だから」である以上、**画面に収まらない節は
 * もう1つの単位ではない** ── 上限の根拠を「重いから」ではなく
 * 「読む単位でなくなるから」に置いてあるので、コンテナが広くなっても数の意味が変わらない。
 */
export const MAX_SECTION_BLOCKS = 40;

/**
 * 大きすぎる節の中で、変更の前後に残す量。
 *
 * 2では**空行1つと本文1行**で尽きて文脈にならない。6にすると、空行を挟んでも**前後1段落ぶん**が残る
 * ── 節を丸ごと出せない場所で、いちばん小さい「読める塊」がこの丈。
 */
export const INNER_CONTEXT = 6;

/** その行が変更か。**畳んだ削除も変更**(`folded`)、畳んだ区間は変更なし(`gap`) */
const isChangedRow = (row: MarkdownDiffRow): boolean =>
  row.kind === "folded" || (row.kind === "block" && row.block.status !== "equal");

/**
 * その行が視界から外れると**原文の何行が隠れるか**。新しい側で数え、片側にしか無い行は
 * 在るほうで数える ── 畳むのは変更の無い節なので、常のところ新旧は同じ数になる。
 * 位置を持たない行(整列の位置を渡していないとき)は 0(バーは行数を名乗らない)。
 */
const foldedLines = (row: MarkdownDiffRow): number =>
  row.kind === "gap" ? row.lines : ((row.span?.newLines || row.span?.oldLines) ?? 0);

/**
 * **変更を含む節を丸ごと描き、変更の無い節を畳む**(既定ON)。
 *
 * 描画の時間はDOMノード数にほぼ比例するので、**描く行を減らすことだけが**
 * JS・style・layout・paintの4つ全部を同時に軽くする ── 画面外の行を遅延させる
 * `content-visibility` がstyle/layoutしか削れず、しかも実寸を仮の高さで代用するせいで
 * `j` の着地と右のバーを壊したのに対し、こちらは**描いたものが実寸そのもの**なので
 * 移動の正確さを1つも手放さない。
 *
 * ## なぜ単位が節なのか(前は変更の前後2ブロックだった)
 *
 * 初版は「変更の行の前後2ブロック」を残していたが、**ブロックは1行**なので
 * 実態は前後2行 ── 空行1つと本文1行で尽きて、**文脈がほぼ無い**ままバーだけが並んだ。
 *
 * 行数を増やす手(前後6行など)を採らなかったのは、**どこで切っても切れ目が文の途中に来る**
 * から ── 読む単位は行ではなく節なので、単位を読み手のものへ合わせるほうが、
 * 数を調整し続けるより収まりがよい。畳む理由が「変更から遠い」ではなく
 * **「この節は変わっていない」**になるので、バーの字も理由をそのまま言える。
 *
 * - **見出しは畳んだ節の側に居る**。変更のある節の親見出しがバーに隠れることはあるが、
 *   いま居る場所は**左の目次**が常に全部の見出しで示している
 *   ── 同じことを本文と目次の2箇所で言わない
 * - **変更が1つも無いファイルも畳む**(節がいくつあっても全部が畳まれてバー1本になる)
 * - 畳んだ数は**節と行で出す**(黙って消さない)。押せば展開する ── `expanded` は
 *   その区間の `at` の集合で、**覚えるのは画面だけ**(差分を移ったら捨てる)
 *
 * ## 大きすぎる節は、中でも畳む
 *
 * 節を丸ごと描くのは**節が `MAX_SECTION_BLOCKS` に収まるとき**だけ。超える節は
 * **見出しの行 + 変更の前後 `INNER_CONTEXT` ブロック**へ落とす。
 *
 * 節単位だけにすると、1つの節が数百行ある文書では**畳みONがOFFとほぼ同じ**になる。
 * 2節しか無く片方が伸び続けるノートでも、**追記のたびにその節の全文を描く**ことになる。
 *
 * 上限を「画面1枚」に置くのは、**節を丸ごと描く理由が「1つの読む単位だから」**なので
 * ── 画面に収まらない節は、読み手にとって既に1つの単位ではない。
 * 中で畳むときも**見出しの行だけは必ず描く**(どの節を読んでいるかは本文の側でも要る)。
 *
 * 代金は**ブラウザ内検索が畳んだ本文に届かない**こと。トグルをOFFにすれば全文が戻る。
 */
export const foldUnchangedRows = (
  rows: readonly MarkdownDiffRow[],
  fold: boolean,
  expanded: ReadonlySet<number> = new Set(),
): MarkdownDiffRow[] => {
  if (!fold) return [...rows];
  // 文末の脚注は未変更・削除も含めて常時表示する。本文の畳みとは分ける。
  const footnoteAt = rows.findIndex((row) => row.kind === "block" && row.block.kind === "footnote");
  if (footnoteAt >= 0)
    return [
      ...foldUnchangedRows(rows.slice(0, footnoteAt), true, expanded),
      ...rows.slice(footnoteAt),
    ];
  const out: MarkdownDiffRow[] = [];
  /* 溜めている変更なしの節。**連続するぶんは1本のバーへまとめる**(節ごとにバーを立てない) */
  let run: MarkdownSection[] = [];
  /**
   * 変更なしの区間を1本のバーにする(節をまたぐバーは `flush` から、節の中のバーは直に)。
   * **畳むに値しないときと開かれているときは本文のまま**返す。
   */
  const band = (swallowed: readonly MarkdownDiffRow[], sections: number): void => {
    const head = swallowed[0];
    if (!head) return;
    if (swallowed.length < MIN_FOLDED_BLOCKS || expanded.has(head.at)) {
      /* TSUZURA: 展開(`push(...)`)しない。行が十数万あると引数の数の上限で落ちる */
      for (const row of swallowed) out.push(row);
      return;
    }
    out.push({
      kind: "gap",
      at: head.at,
      count: swallowed.length,
      sections,
      lines: swallowed.reduce((total, row) => total + foldedLines(row), 0),
    });
  };
  /** 溜めた変更なしの節を1本のバーへ吐く */
  const flush = (): void => {
    const first = run[0];
    const last = run.at(-1);
    const sections = run.length;
    run = [];
    if (first && last) band(rows.slice(first.from, last.to), sections);
  };
  for (const section of markdownSections(rows)) {
    const body = rows.slice(section.from, section.to);
    if (!body.some(isChangedRow)) {
      run.push(section);
      continue;
    }
    flush();
    if (body.length <= MAX_SECTION_BLOCKS) {
      for (const row of body) out.push(row);
      continue;
    }
    /*
     * 大きすぎる節。**見出しの行(先頭)と変更の前後だけ**を残す(上の注)。
     * バーは `sections: 0` で出す ── 隠しているのは節ではなく節の一部なので、
     * 「n 節」と名乗ると読み手が数える単位が2つになる。
     */
    const keep = body.map((_, index) => index === 0);
    body.forEach((row, index) => {
      if (!isChangedRow(row)) return;
      const from = Math.max(0, index - INNER_CONTEXT);
      const to = Math.min(body.length - 1, index + INNER_CONTEXT);
      for (let at = from; at <= to; at += 1) keep[at] = true;
    });
    let index = 0;
    while (index < body.length) {
      if (keep[index]) {
        out.push(body[index]);
        index += 1;
        continue;
      }
      let end = index;
      while (end < body.length && !keep[end]) end += 1;
      band(body.slice(index, end), 0);
      index = end;
    }
  }
  flush();
  return out;
};

/**
 * その行を隠している**畳んだ区間のキー**(展開に渡す `at`)。描かれていれば `null`。
 *
 * 目次(`markdown-outline.ts`)が畳んだ節へ飛ぶときに使う ── 押した先の行がDOMに居ないと
 * **飛べずに何も起きない**ので、展開してから着地させる。「畳みは描く量を減らす仕掛けで、
 * 行き先を消す仕掛けではない」を守るのがこの関数の役目。
 *
 * 畳む前(`rows`)と描く行(`viewRows`)を**同じ向きに並べて歩く**。`gap` は
 * `count` 行ぶんをまとめた1行なので、その数だけ畳む前の側を進めれば、
 * どの区間がどの行を飲み込んだかが**数えずに分かる**
 * ── `at` の連番から推測すると、畳んだ削除で番号が飛ぶ並びで当たらなくなる。
 */
export const gapCovering = (
  rows: readonly MarkdownDiffRow[],
  viewRows: readonly MarkdownDiffRow[],
  at: number,
): number | null => {
  let index = 0;
  for (const view of viewRows) {
    if (view.kind === "gap") {
      if (rows.slice(index, index + view.count).some((row) => row.at === at)) return view.at;
      index += view.count;
      continue;
    }
    if (view.at === at) return null;
    index += 1;
  }
  return null;
};

/**
 * 変更のかたまり(hunk)1つ。**`at` は先頭の行の `at`** で、DOMの `data-row` と同じキー
 * ── 移動も右のバーも、この1つの値でその行を名指しする。
 */
export type MarkdownDiffHunk = {
  /** 先頭の行。通常はブロックの `at`、表・コードブロックの中は `at:index`。行の並びで一意 */
  at: MarkdownRowKey;
  /** かたまりの末尾の行。**右のバーが印の丈を測る**のに要る(1行なら `at` と同じ) */
  endAt: MarkdownRowKey;
  /** 印の色。`both` は追加と削除が同じかたまりに居る(変更) */
  tone: "add" | "del" | "both";
};

/**
 * 通常のブロックは従来の数値キー、表・コードブロックの中は「ブロック:整列行」。
 * 小数への詰め込みは行数によって衝突するため使わない。原文の行番号も
 * 片側に無い行を指せないので、整列位置を使う(表は見出しと本文を通す)。
 * 畳みはブロックのまま、移動と描画だけがこの細かいキーを共有する。
 */
export type MarkdownRowKey = number | `${number}:${number}`;
export const innerRowKey = (at: number, row: number): MarkdownRowKey => `${at}:${row}`;
export const rowBlockAt = (key: MarkdownRowKey): number =>
  typeof key === "number" ? key : Number(key.split(":")[0]);
// 素のブロックキーを表内の先頭行より前へ置く。inHunkの境界判定もこの順序を使う。
const rowPart = (key: MarkdownRowKey): number =>
  typeof key === "number" ? -1 : Number(key.split(":")[1]);
export const compareRowKeys = (a: MarkdownRowKey, b: MarkdownRowKey): number =>
  rowBlockAt(a) - rowBlockAt(b) || rowPart(a) - rowPart(b);

/**
 * 本文直下で**中の行ごとにガター・移動先を持つ**コンテナの整列行。表は見出し→本文、
 * コードブロックはフェンスの中の行。それ以外のブロックは `null`(ブロックが1行)。
 *
 * 描く側(`MarkdownDiffTable` / `MarkdownDiffCode`)も同じ並びを同じ添字で使う。
 * 行の並びを2箇所で組むと、移動先と栞が別の行を指す。
 */
export const innerRows = (
  block: MarkdownDiffBlock,
): readonly { status: MarkdownDiffBlock["status"] }[] | null =>
  block.kind === "table"
    ? [...block.header, ...block.rows]
    : block.kind === "code"
      ? block.lines
      : null;

/**
 * 後処理や表の構造変更ではブロックの変更が行へ伝わるとは限らず、印を消さない。
 * 中の行を持つのに、変更なのに行が空か全 `equal` のときだけブロック全体へ戻す。
 */
export const rowsNeedBlockFallback = (block: MarkdownDiffBlock): boolean => {
  const inner = innerRows(block);
  return inner !== null && block.status !== "equal" && inner.every((row) => row.status === "equal");
};

/** 移動のためだけに表・コードブロックの中の行を展開する。レイアウトによる投影より前に数える。 */
export const navigationRows = (
  rows: readonly MarkdownDiffRow[],
): { at: MarkdownRowKey; status: MarkdownDiffBlock["status"] }[] =>
  rows.flatMap((row): { at: MarkdownRowKey; status: MarkdownDiffBlock["status"] }[] => {
    const inner =
      row.kind === "block" && !rowsNeedBlockFallback(row.block) ? innerRows(row.block) : null;
    if (inner)
      return inner.map((entry, index) => ({
        /* TSUZURA: 畳んだコードブロックは、畳む前の行で名指す(`DiffCodeLine.origin`) */
        at: innerRowKey(row.at, ("origin" in entry ? entry.origin : undefined) ?? index),
        status: entry.status,
      }));
    return [
      {
        at: row.at,
        status: row.kind === "folded" ? "removed" : row.kind === "gap" ? "equal" : row.block.status,
      },
    ];
  });

/** かたまりの色を足し合わせる。**片側だけなら緑か赤、両方が居れば `both`** */
const mergeTone = (
  current: "add" | "del" | "both" | null,
  add: boolean,
  del: boolean,
): "add" | "del" | "both" => {
  const hasAdd = add || current === "add" || current === "both";
  const hasDel = del || current === "del" || current === "both";
  return hasAdd && hasDel ? "both" : hasAdd ? "add" : "del";
};

/**
 * 変更を**かたまり(hunk)単位で数える**。`equal` でない行が連続する範囲を1つとする。
 *
 * 行で数えていたときは、段落を5行書き足しただけで `変更 5` になり、**次の変更へ5回押す**
 * ことになっていた ── 読み手が「次」と言うときに指しているのは、離れた別の場所であって
 * 同じ場所の2行目ではない。
 *
 * 畳んだ削除(`folded`)も1つの行として数える ── あれは既に「連続する削除」を1行へ
 * まとめたものなので、かたまりの数え方と食い違わない。
 */
export const changedHunks = (rows: readonly MarkdownDiffRow[]): MarkdownDiffHunk[] => {
  const hunks: MarkdownDiffHunk[] = [];
  let open = false;
  for (const row of navigationRows(rows)) {
    /*
     * 畳んだ変更なしの区間(`gap`)は **`equal` と同じ**。あそこに入るのは変更から
     * 遠い行だけなので、かたまりを跨がせも切りもしない ── 数が畳みで変わらないから、
     * **`変更 m/n` は畳んでも畳まなくても同じ数**になる。
     */
    const status = row.status;
    if (status === "equal") {
      open = false;
      continue;
    }
    const add = status === "added" || status === "modified";
    const del = status === "removed" || status === "modified";
    const last = hunks.at(-1);
    if (open && last) {
      last.endAt = row.at;
      last.tone = mergeTone(last.tone, add, del);
      continue;
    }
    hunks.push({ at: row.at, endAt: row.at, tone: mergeTone(null, add, del) });
    open = true;
  }
  return hunks;
};

/**
 * その行が**いま居るかたまりの中**か(**栞**。いま居るかたまりには栞を出す)。
 *
 * 範囲は `at` と `endAt` の**両端で閉じている**ので、間の行を数え直さない
 * ── かたまりは行の並びの上で連続した1続きなので、両端の間に居る行はすべてその中に居る。
 * 畳んだ削除で `at` が飛んでも、**飛んだ番号の行はそもそも存在しない**(数を持つ行が1つ)。
 *
 * `null` = 栞を出すかたまりが無い(変更が1つも無いファイル)。**どの行にも栞は出ない**。
 */
export const inHunk = (hunk: MarkdownDiffHunk | null, at: MarkdownRowKey): boolean =>
  hunk !== null && compareRowKeys(at, hunk.at) >= 0 && compareRowKeys(at, hunk.endAt) <= 0;

/**
 * ソース差分の変更のかたまり1つ。`at` / `endAt` は `@git-diff-view` が行に振る
 * **表示行の番号**(`data-line`)で、ファイルの行番号ではない。parliamentの `diff-view.ts` から写した。
 */
export type SourceHunk = {
  /** かたまりの先頭の表示行(`data-line`) */
  at: number;
  /** かたまりの末尾の表示行。栞が範囲を塗るのに要る(1行なら `at` と同じ) */
  endAt: number;
};

/**
 * ソース差分のかたまりを、**並んでいる表示行の番号から**組み立てる。
 * `@git-diff-view` は `@@` の外の行を畳んで描かないので、描かれている行の番号は
 * かたまりの切れ目で飛ぶ ── **番号が連続している範囲が1つのかたまり**(`@@` の塊)になる。
 * 展開すると番号の飛びが埋まってかたまりが繋がるのも、見えている姿と一致する。
 */
export const consecutiveRuns = (lines: readonly number[]): SourceHunk[] => {
  const hunks: SourceHunk[] = [];
  for (const line of lines) {
    const last = hunks.at(-1);
    if (last && line === last.endAt + 1) {
      last.endAt = line;
      continue;
    }
    hunks.push({ at: line, endAt: line });
  }
  return hunks;
};

/**
 * 描画差分を出すか。**拡張子だけで決める**。TSUZURAはプレビューと同じく `.md` と `.markdown` を対象にする。
 * 切り替えの状態はCoreが持ち、ここは描く側がSwiftの判定と食い違っていないかを確かめるために使う。
 *
 * **`.mdx` は含めない**。あれはJSXを混ぜる別の言語で、
 * `messageBlocks` に通すと**タグが地の文として出る**ので、描画差分の見た目が原文と食い違う。
 */
export const isMarkdownPath = (path: string): boolean => /\.(md|markdown)$/i.test(path);
