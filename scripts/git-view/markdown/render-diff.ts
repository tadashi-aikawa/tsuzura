/**
 * 描画差分の計算を1か所にまとめる。TSUZURAで足した部品で、parliamentでは
 * `CommitDiffView.vue` の computed に散っていた計算を、計算量の予算の中で順に行う。
 *
 * 予算(`diff-budget.ts`)を超えたら `{ limit }` を返し、呼び出し側は理由を出して
 * ソース差分へ案内する。表のセルの数は2回数える。解析では埋める前に(`message-tokens.ts`)、
 * 描画では整列のあと、左右の行の対を作る前に(`drawnTableCells`)。どちらも配列を作る前に止める。
 *
 * 計算は2段に分ける。
 *
 * 1. `alignMarkdownDiff` … 解析と整列。重いのはここで、本文が替わったときだけ計算し直す
 * 2. `viewMarkdownDiff` … 変更の無い区間の畳み(`fold-code.ts`)と、描く要素の数の見積もり。
 *    畳んだ区間を開くたびにここだけを計算し直す。どちらも行の数に比例する
 */
import {
  checkDrawnCells,
  type DiffLimits,
  MARKDOWN_DIFF_CELLS,
  MARKDOWN_DIFF_WORK,
  type MarkdownDiffLimit,
  MarkdownDiffLimitError,
  withDiffBudget,
} from "./diff-budget";
import {
  changedHunks,
  foldRemovedBlocks,
  type FrontmatterField,
  type FrontmatterValueRow,
  frontmatterDiffFields,
  frontmatterValueRows,
  type MarkdownDiffRow,
} from "./diff-view";
import {
  bindEmbedImages,
  type DiffEmbedSides,
  type DiffFile,
  markEmbedChanges,
} from "./diff-embed";
import { drawnElements, MARKDOWN_DIFF_ELEMENTS } from "./drawn-elements";
import { foldDiffRows } from "./fold-code";
import { splitFrontmatter } from "./frontmatter";
import { alignMarkdownBlocks, drawnTableCells, type MarkdownDiffBlock } from "./markdown-diff";
import { type MessageBlockEntry, messageBlockEntries } from "./message-tokens";

export type RenderedMetaField = FrontmatterField & { rows: FrontmatterValueRow[] };

/** 止まったときも、そこまでに使った手間と埋めたセルの数を返す(上限の手前で止まったことをテストが確かめる) */
export type LimitedDiff = { limit: MarkdownDiffLimit; spent: number; cells: number };

/** 解析と整列の結果。`rows` は畳む前の全部の行 */
export type AlignedDiff = {
  metaFields: RenderedMetaField[];
  metaHasChanges: boolean;
  /** 整列して画像の変更の印を付けたブロック(画像を読む数を数える `imagePlan` が読む) */
  blocks: MarkdownDiffBlock[];
  /** 埋め込み画像の結び先(`diff-embed.ts`)。変更ファイル一覧を渡さなければ空 */
  bindings: DiffEmbedSides;
  rows: MarkdownDiffRow[];
  changed: boolean;
  spent: number;
  /** 解析で埋めた表のセルの数 */
  cells: number;
  /** 左右に並べて描く表のセルの数 */
  drawn: number;
  limit?: never;
};

export type RenderedDiff =
  | (Omit<AlignedDiff, "rows"> & {
      /** 描く行。変更の無い区間を畳んだあと(`fold: false` なら全部の行) */
      rows: MarkdownDiffRow[];
      /** 描く要素の数の見積もり(`drawnElements`)。開いている行だけを数える */
      elements: number;
    })
  | LimitedDiff;

/** `elements` は描く要素の数の上限。省くと `MARKDOWN_DIFF_ELEMENTS` */
export type RenderLimits = DiffLimits & { elements?: number };

/**
 * 描き方。`fold` は変更の無い区間を畳むか(既定は畳む。parliamentの既定と同じ)。
 * `expanded` はCoreが持つ開いた区間のキー(`fold-code.ts`)
 */
export type RenderView = { fold?: boolean; expanded?: ReadonlySet<string> };

const DEFAULT_LIMITS: RenderLimits = { work: MARKDOWN_DIFF_WORK, cells: MARKDOWN_DIFF_CELLS };

/**
 * 埋め込み画像を結ぶ文脈。変更ファイル一覧と、新旧それぞれのMarkdownのパス
 * (相対パスの基準。改名なら側ごとに違う)
 */
export type EmbedContext = {
  files: readonly DiffFile[];
  oldPath: string | null;
  newPath: string | null;
  /** 作業ツリーのルートとホームの絶対パス。`/` 始まりのパスを写した元と同じく見分ける(`rootedPathOf`) */
  repoRoot?: string | null;
  homeDir?: string | null;
};

/**
 * 新旧の本文を解析して整列する。その版に無い側は `null`。
 *
 * `""` に潰さないのは、`messageBlockEntries("")` が空行1つを返し、存在しない1行目が生えるため。
 *
 * 変更ファイル一覧(`embeds`)を渡すと、写した元の `CommitDiffView.vue` と同じく、一覧に結ばれた
 * 埋め込み画像を抱えるブロックへ変更の印を付けてから畳む(`diff-embed.ts`)。
 */
export const alignMarkdownDiff = (
  oldSource: string | null,
  newSource: string | null,
  limits: DiffLimits = DEFAULT_LIMITS,
  embeds: EmbedContext | null = null,
): AlignedDiff | LimitedDiff => {
  /*
   * TSUZURA: 行へ分ける前にCRLFをLFへそろえる。写した元は行を `\n` だけで割るので、CRLFの文書では
   * 行末に `\r` が残り、見出し・箇条書き・frontmatterの区切りが記法として読まれない。
   * TSUZURAのMarkdownプレビューはCRLFでも記法として描くので、同じファイルが食い違わないようにそろえる。
   * LFだけの文書は何も変わらない(写した元との突き合わせはLFの文書で行う)。改行に続かない `\r` は残す。
   * Coreの1行の長さの数え方(`GitDiffContent.markdownRenderBlock`)も改行の直前の `\r` を数えない
   */
  const oldText = oldSource === null ? null : oldSource.replaceAll("\r\n", "\n");
  const newText = newSource === null ? null : newSource.replaceAll("\r\n", "\n");
  try {
    const { value, spent, cells } = withDiffBudget(limits, () => {
      const oldNote = splitFrontmatter(oldText ?? "");
      const newNote = splitFrontmatter(newText ?? "");
      /** frontmatterの丈を足してから数える。行番号の列がソース差分と同じファイルの行番号を出すため */
      const entries = (text: string | null, note: { body: string; bodyLine: number }) =>
        text === null ? ([] as MessageBlockEntry[]) : messageBlockEntries(note.body, note.bodyLine);
      const oldEntries = entries(oldText, oldNote);
      const newEntries = entries(newText, newNote);
      /*
       * frontmatterは**本文にしない**。全キーを本文の上のバーに出し、変わった値だけ上下に並べる。
       * 値はMarkdownとして解釈しない。
       */
      const metaFields = frontmatterDiffFields(
        oldText === null ? null : oldNote.frontmatter,
        newText === null ? null : newNote.frontmatter,
      ).map((field) => ({ ...field, rows: frontmatterValueRows(field) }));
      const aligned = alignMarkdownBlocks(oldEntries, newEntries);
      const drawn = drawnTableCells(aligned.blocks);
      checkDrawnCells(drawn);
      /* 左右で別々に結ぶ。相対パスはノートの場所が基準で、改名されていれば旧側は旧い場所から読む */
      const side = (notePath: string | null) =>
        embeds ? bindEmbedImages(aligned.blocks, embeds.files, { notePath, repoRoot: embeds.repoRoot, homeDir: embeds.homeDir }) : new Map();
      const bindings = { old: side(embeds?.oldPath ?? embeds?.newPath ?? null), new: side(embeds?.newPath ?? null) };
      const blocks = markEmbedChanges(aligned.blocks, new Map([...bindings.old, ...bindings.new]));
      const rows = foldRemovedBlocks(blocks, false, aligned.spans);
      return {
        metaFields,
        metaHasChanges: metaFields.some((field) => field.status !== "equal"),
        blocks,
        bindings,
        rows,
        changed: changedHunks(rows).length > 0,
        drawn,
      };
    });
    return { ...value, spent, cells };
  } catch (error) {
    if (error instanceof MarkdownDiffLimitError)
      return { limit: error.limit, spent: error.spent, cells: error.cells };
    throw error;
  }
};

/**
 * 整列した行を畳み、描く要素の数を見積もる。Vueが要素を作る前に、開いている行だけを数え、
 * 上限を超えたら `null` を返す(呼び出し側が理由を出す)。
 */
export const viewMarkdownDiff = (
  aligned: AlignedDiff,
  view: RenderView = {},
  elementLimit = MARKDOWN_DIFF_ELEMENTS,
): { rows: MarkdownDiffRow[]; elements: number } | null => {
  const rows =
    view.fold === false ? aligned.rows : foldDiffRows(aligned.rows, view.expanded ?? new Set());
  const elements = drawnElements(rows, aligned.metaFields, elementLimit);
  return elements > elementLimit ? null : { rows, elements };
};

/** 解析・整列・畳み・見積もりを通して行う(テストと計測の入口) */
export const renderMarkdownDiff = (
  oldText: string | null,
  newText: string | null,
  limits: RenderLimits = DEFAULT_LIMITS,
  view: RenderView = {},
  embeds: EmbedContext | null = null,
): RenderedDiff => {
  const aligned = alignMarkdownDiff(oldText, newText, limits, embeds);
  if (aligned.limit !== undefined) return aligned;
  const drawn = viewMarkdownDiff(aligned, view, limits.elements ?? MARKDOWN_DIFF_ELEMENTS);
  if (!drawn) return { limit: "elements", spent: aligned.spent, cells: aligned.cells };
  return { ...aligned, ...drawn };
};
