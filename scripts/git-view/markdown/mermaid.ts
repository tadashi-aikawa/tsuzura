/**
 * 本文の ```` ```mermaid ```` フェンスを**図にするための1箇所**。
 * 描くのは Mermaid ではなく **Pele**(Mermaidの記法を読み、自前のレイアウトでSVGを出すレンダラー)。
 *
 * parliamentの `mermaid.ts` から写した。TSUZURAで変えた所には `TSUZURA:` を付ける。
 *
 * - 出すのは `<img src="data:image/svg+xml,…">` だけ。PeleのSVGをDOMへ差し込まない
 *   ── 図はページと同じ文書の中で動かず、書いた字がページのDOMや規則に混ざらない
 * - **失敗は投げる**。呼ぶ側(`MermaidFigure.vue`)がコードブロックへ縮退させる
 */

import type { ParsedDiagramModel } from "pele";

/** 描けた図。`width` / `height` は **`viewBox` から読んだ寸法**(縦横比をコンテナへ渡すために要る) */
export type MermaidDrawing = { url: string; width: number; height: number };

/**
 * 図の配色。キーはPeleのCSS変数(`--pele-*`)。
 *
 * TSUZURA: 写した元は色をparliamentのトークンから写した固定の値で持つ。TSUZURAの色はSwiftが
 * システムの色からページへ渡すので、描く時点のページから読む(`MermaidFigure.vue` の `pagePalette`)。
 */
export type PelePalette = Readonly<Record<string, string>>;

type Pele = typeof import("pele");

/** `click` を含む図が使う `xlink:` を、単体のSVG画像でも解釈できるようにする。 */
export const withXlinkNamespace = (svg: string): string => {
  if (!svg.includes("xlink:")) return svg;
  return svg.replace(/<svg\b[^>]*>/, (root) =>
    /(?:^|\s)xmlns:xlink\s*=/.test(root)
      ? root
      : `${root.slice(0, -1)} xmlns:xlink="http://www.w3.org/1999/xlink">`,
  );
};

/** 図の中の字は本文と同じ見た目で読ませる。`<img>` の中では外部フォントが読めないので総称で締める */
const FONT_FAMILY =
  '-apple-system, BlinkMacSystemFont, "Hiragino Sans", "Noto Sans JP", "Segoe UI", sans-serif';
const FONT_FAMILY_MONO =
  'ui-monospace, SFMono-Regular, Menlo, Consolas, "Noto Sans Mono", monospace';

/**
 * Peleの配色と、それぞれを読むページのCSS変数。
 *
 * TSUZURA: 対応は写した元の `PELE_PALETTE` のコメントにある色トークンと同じ。背景(`--pele-bg`)だけは
 * Markdownプレビューの背景 `--background` にし、図の枠(`.msg-mermaid`)と同じ色にする。
 * `--done` と `--alert` はTSUZURAに無いので、リンクの色 `--link` と、コミットグラフの
 * 遅れの赤 `--behind` を使う。系列色 `--pele-series-*` はPeleの既定のまま(区別しやすい8色)。
 */
export const PELE_TOKENS: Readonly<Record<string, string>> = {
  "--pele-bg": "--background",
  "--pele-fg": "--fg",
  "--pele-muted": "--fg-mid",
  "--pele-line": "--fg-mid",
  "--pele-surface": "--line-soft",
  "--pele-surface-alt": "--line",
  "--pele-border": "--fg-dim",
  "--pele-accent": "--link",
  "--pele-critical": "--behind",
  "--pele-error": "--behind",
};

/**
 * TSUZURA: Markdownプレビュー(`preview-mermaid.ts`)の配色と、それぞれを読むページのCSS変数。
 *
 * 図の見た目は描画差分にそろえる。プレビューに無い色は、描画差分と同じ色をSwiftの `WebPreview` が
 * `--mermaid-*` として渡す(`--mermaid-alert` だけは `markdown-preview.css` の値)。背景は
 * プレビューの背景にし、図の枠(`.mermaid`)と同じ色にする。
 */
export const PREVIEW_PELE_TOKENS: Readonly<Record<string, string>> = {
  "--pele-bg": "--background",
  "--pele-fg": "--text",
  "--pele-muted": "--secondary",
  "--pele-line": "--secondary",
  "--pele-surface": "--inset",
  "--pele-surface-alt": "--mermaid-line",
  "--pele-border": "--mermaid-dim",
  "--pele-accent": "--link",
  "--pele-critical": "--mermaid-alert",
  "--pele-error": "--mermaid-alert",
};

/**
 * TSUZURA: 図の配色を、ページのCSS変数から読む。`<img>` の中のSVGへは外のCSS変数が届かないので、
 * 値で焼き込む。`light-dark()` を含む変数もあるので、変数の字ではなく色として解いた値を読む
 * (見えない要素の `color` に当てて、計算された値を取る)。
 */
export const readPalette = (tokens: Readonly<Record<string, string>>): PelePalette => {
  const probe = document.createElement("span");
  probe.style.display = "none";
  document.body.append(probe);
  try {
    const palette: Record<string, string> = {};
    for (const [name, token] of Object.entries(tokens)) {
      probe.style.color = `var(${token})`;
      palette[name] = getComputedStyle(probe).color;
    }
    return palette;
  } finally {
    probe.remove();
  }
};

/**
 * 配色と書体を根の `style` の**先頭**へ値で足す。Peleは根の `style` で `var(--pele-*, 既定)` を引くので、
 * 同じ要素に宣言した値がそのまま効く。**書体は計測(`fontFamily`)と同じものを渡す**
 * ── ずれると字が箱からはみ出す。
 */
export const withPelePalette = (svg: string, palette: PelePalette): string => {
  const values = {
    ...palette,
    "--pele-font": FONT_FAMILY,
    "--pele-font-mono": FONT_FAMILY_MONO,
  };
  const declarations = Object.entries(values)
    .map(([name, value]) => `${name}:${value.replaceAll('"', "&quot;")};`)
    .join("");
  return svg.replace(/<svg\b[^>]*>/, (root) =>
    /\sstyle="/.test(root)
      ? root.replace(/\sstyle="/, (head) => `${head}${declarations}`)
      : `${root.slice(0, -1)} style="${declarations}">`,
  );
};

const unescapeAttribute = (value: string): string =>
  value
    .replaceAll("&lt;", "<")
    .replaceAll("&gt;", ">")
    .replaceAll("&quot;", '"')
    .replaceAll("&#39;", "'")
    .replaceAll("&apos;", "'")
    .replaceAll("&amp;", "&");

/**
 * ganttの**黙った欠け**を見つける。Peleは `dateFormat X` で期間がすべて単位なしの `0` の図などを、
 * エラーにせずタイトルだけの図として返す ── 例外にならないので、コードブロックへの縮退に乗らない。
 *
 * - 照合するのは**`vert` 以外のタスクのid**と、SVGの `pele-task` 要素の `data-id`
 * - 件数では比べない。`vert` は `pele-task` ではなく `pele-vert` として出るので、正常な図を欠け扱いする
 * - タイトル・軸・セクション名の字でも判定しない。タイトルにタスク名が入った図を見逃す
 */
export const ganttTasksMissing = (
  tasks: readonly { id: string; vert: boolean }[],
  svg: string,
): boolean => {
  const drawn = new Set<string>();
  for (const match of svg.matchAll(/<[^>]*\bclass="pele-task(?:\s[^"]*)?"[^>]*>/g)) {
    const id = /\sdata-id="([^"]*)"/.exec(match[0])?.[1];
    if (id !== undefined) drawn.add(unescapeAttribute(id));
  }
  return tasks.some((task) => !task.vert && !drawn.has(task.id));
};

/** SVGを `<img>` で読むデータURL。`btoa` はLatin-1しか受けないので、日本語のラベルで例外になる */
export const svgDataUrl = (text: string): string =>
  `data:image/svg+xml;charset=utf-8,${encodeURIComponent(text)}`;

/** 図の縦横(比率を決めるためだけに使う。単位は持たない)。 */
export type SvgBox = { width: number; height: number };

/**
 * SVGの縦横を読む。**`viewBox` が第一で、無ければ `width`・`height` 属性**へ落ちる。
 * 読めなければ `null`(`%` や `calc()` のような相対指定も読めない扱い)。
 */
export const svgBoxOf = (text: string): SvgBox | null => {
  /* 見るのは**開きタグ1つだけ**。中の `<rect width="…">` を根の寸法と読み違えない */
  const end = text.indexOf(">");
  const head = end < 0 ? text : text.slice(0, end + 1);
  const box = attributeOf(head, "viewBox")
    ?.trim()
    .split(/[\s,]+/);
  if (box && box.length >= 4) {
    const fromBox = sizeOf(box[2], box[3]);
    if (fromBox) return fromBox;
  }
  return sizeOf(attributeOf(head, "width"), attributeOf(head, "height"));
};

/**
 * 属性を1つ引く。**名前の直前が空白であることを要求する**
 * ── `\b` で区切ると `stroke-width` の後半に当たり、線の太さを図の幅として読む。
 */
const attributeOf = (head: string, name: string): string | undefined =>
  head.match(new RegExp(`(?:^|\\s)${name}="([^"]*)"`, "i"))?.[1];

/** 数として読めた正の寸法だけを通す(`100px` は読む。`100%` は読まない) */
export const sizeOf = (width?: string, height?: string): SvgBox | null => {
  const w = numberOf(width);
  const h = numberOf(height);
  return w !== null && h !== null ? { width: w, height: h } : null;
};

const numberOf = (value?: string): number | null => {
  const matched = value?.trim().match(/^([0-9.]+)(px)?$/i);
  const parsed = matched ? Number(matched[1]) : Number.NaN;
  return Number.isFinite(parsed) && parsed > 0 ? parsed : null;
};

/**
 * Peleの入口。**1回だけ読む**(同じページで何枚描いても読み直さない)。
 *
 * TSUZURA: 写した元は `pele/lazy` で図種ごとのチャンクを後から読む。差分のページは1本のスクリプトで、
 * 通信も遮断しているので、Peleを丸ごと同梱する。動的importはバンドラーが同じスクリプトの中の
 * 遅延の初期化に変えるので、図を描くまでPeleの初期化は走らない。
 */
let loading: Promise<Pele> | null = null;
const load = async (): Promise<Pele> => {
  loading ??= import("pele");
  return loading;
};

/** 同じ原文と配色で作った画像は、描画差分を描き直しても再利用する。大きな図による常駐量を抑える。 */
const drawings = new Map<string, MermaidDrawing>();
let drawingChars = 0;
const MAX_DRAWINGS = 64;
const MAX_DRAWING_CHARS = 8_000_000;

const drawingCharsOf = (key: string, drawing: MermaidDrawing): number =>
  key.length + drawing.url.length;

const cachedDrawing = (key: string): MermaidDrawing | null => {
  const drawing = drawings.get(key);
  if (!drawing) return null;
  /* Map の末尾を最近使った項目にする。 */
  drawings.delete(key);
  drawings.set(key, drawing);
  return drawing;
};

const rememberDrawing = (key: string, drawing: MermaidDrawing): void => {
  const chars = drawingCharsOf(key, drawing);
  if (chars > MAX_DRAWING_CHARS) return;
  /* 同じキーの上書きで使用量を二重に数えない */
  const previous = drawings.get(key);
  if (previous) drawingChars -= drawingCharsOf(key, previous);
  drawings.delete(key);
  drawings.set(key, drawing);
  drawingChars += chars;
  while (drawings.size > MAX_DRAWINGS || drawingChars > MAX_DRAWING_CHARS) {
    const oldest = drawings.keys().next().value;
    if (oldest === undefined) break;
    const oldDrawing = drawings.get(oldest);
    if (oldDrawing) drawingChars -= drawingCharsOf(oldest, oldDrawing);
    drawings.delete(oldest);
  }
};

/** 配色を描画結果のキーへ入れる形。キーの順に並べ、同じ配色は同じ字にする */
const paletteKey = (palette: PelePalette): string =>
  Object.keys(palette)
    .sort()
    .map((name) => `${name}:${palette[name]}`)
    .join(";");

/**
 * TSUZURA: 描いている途中の図。図の結果がDOMへ着くまでを持つ(`MermaidFigure.vue` が登録する)。
 *
 * 図はマウントと同じタスクの中で描き終えるが、描き終える順は、同じタスクのほかの待ちより後になりうる
 * (再利用の上限を超える数の図や、描けない図)。スクロール位置を戻す側は、これを待ってから戻す
 * ── 先に戻すと、待ちの丈のままの本文で位置が切り詰められる。
 */
const inFlight = new Set<Promise<unknown>>();

export const trackDrawing = (drawing: Promise<unknown>): void => {
  inFlight.add(drawing);
  const done = (): void => {
    inFlight.delete(drawing);
  };
  drawing.then(done, done);
};

/** 今描いている図が、すべて結果を出すまで待つ。待つ間に増えた図も待つ */
export const drawingsSettled = async (): Promise<void> => {
  while (inFlight.size) await Promise.allSettled([...inFlight]);
};

/** テスト用: 描画結果の再利用を空にする */
export const forgetDrawings = (): void => {
  drawings.clear();
  drawingChars = 0;
};

/**
 * 1枚描く。**構文エラー(`PeleError`)は例外として上がる**(呼ぶ側が字のまま見せる)。
 *
 * Peleの `render()` はDOMを触らない同期の純関数。
 */
export const drawMermaid = async (text: string, palette: PelePalette): Promise<MermaidDrawing> => {
  const key = `${paletteKey(palette)}\0${text}`;
  const cached = cachedDrawing(key);
  if (cached) return cached;
  const pele = await load();
  /* 読み込みを待つ間に、同時に呼ばれた同じ図が先に描き終えていれば描き直さない */
  const ready = cachedDrawing(key);
  if (ready) return ready;
  const result = pele.render(text, {
    fontFamily: FONT_FAMILY,
    fontFamilyMono: FONT_FAMILY_MONO,
    /*
     * idは**固定の接頭辞**。図は1枚ずつ別の `<img>` 文書になるので、図をまたいだid衝突が起きない
     * ── 時刻や乱数・通し番号を使わず、同じ原文からは同じSVGが出る。
     */
    idPrefix: "pm",
    /* 横に広がる図を本文幅で組み直させる。**固定値**なのでペインの幅ごとに描き分けず、再利用がそのまま効く */
    maxWidth: 640,
  });
  if (result.type === "gantt") {
    const model: ParsedDiagramModel = pele.parse(text);
    if (model.type === "gantt" && ganttTasksMissing(model.tasks, result.svg)) {
      throw new Error("ganttのタスクが描かれていない");
    }
  }
  const image = withPelePalette(withXlinkNamespace(result.svg), palette);
  const box = svgBoxOf(image);
  const drawing = { url: svgDataUrl(image), width: box?.width ?? 0, height: box?.height ?? 0 };
  rememberDrawing(key, drawing);
  return drawing;
};
