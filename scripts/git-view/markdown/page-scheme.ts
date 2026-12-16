/**
 * TSUZURA: ページの外観(ライト・ダーク)と、図に焼き込む配色。写した元には無い。
 *
 * Swiftはページの色を `prefers-color-scheme` で切り替えるCSS変数で渡す。値で焼き込む図
 * (`MermaidFigure.vue`)は、外観が変わったら描き直す契機をここから受け取る。
 */
import { ref } from "vue";
import { PELE_TOKENS, type PelePalette, readPalette } from "./mermaid";

const media =
  typeof matchMedia === "function" ? matchMedia("(prefers-color-scheme: dark)") : null;

export const pageScheme = ref<"light" | "dark">(media?.matches ? "dark" : "light");

media?.addEventListener("change", (event) => {
  pageScheme.value = event.matches ? "dark" : "light";
});

/**
 * 図の配色。Swiftがページへ渡したCSS変数から読む(`readPalette`)。
 *
 * 色は外観でしか替わらないので、外観ごとに1回だけ読み、すべての図で使い回す。
 */
const palettes = new Map<string, PelePalette>();

export const pagePalette = (): PelePalette => {
  const scheme = pageScheme.value;
  const known = palettes.get(scheme);
  if (known) return known;
  const palette = readPalette(PELE_TOKENS);
  palettes.set(scheme, palette);
  return palette;
};
