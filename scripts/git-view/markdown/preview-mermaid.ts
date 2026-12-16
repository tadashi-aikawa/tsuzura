/**
 * TSUZURA: Markdownプレビュー(`Resources/markdown-preview.js`)がmermaidの図を描く入口。写した元には無い。
 *
 * `bundle.mjs` がこのファイルを `Resources/markdown-mermaid.min.js` へまとめ、プレビューのページは
 * `previewMermaid.draw` だけを使う。描き方・再利用・描けない図の判定は描画差分と同じ `mermaid.ts`。
 * 描けなかった図は例外として返し、プレビューがコードブロックのまま残す。
 */
import { type MermaidDrawing, PREVIEW_PELE_TOKENS, type PelePalette, drawMermaid, readPalette } from "./mermaid";

/** 色は外観でしか替わらないので、外観ごとに1回だけ読み、すべての図で使い回す。 */
const palettes = new Map<string, PelePalette>();

const currentPalette = (): PelePalette => {
  const scheme = matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
  const known = palettes.get(scheme);
  if (known) return known;
  const palette = readPalette(PREVIEW_PELE_TOKENS);
  palettes.set(scheme, palette);
  return palette;
};

(globalThis as { previewMermaid?: unknown }).previewMermaid = {
  draw: (text: string): Promise<MermaidDrawing> => drawMermaid(text, currentPalette()),
};
