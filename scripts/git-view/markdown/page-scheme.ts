/**
 * TSUZURA: ページの外観(ライト・ダーク)と、図に焼き込む配色。写した元には無い。
 *
 * Swiftはページの色を `prefers-color-scheme` で切り替えるCSS変数で渡す。値で焼き込む図
 * (`MermaidFigure.vue`)は、外観が変わったら描き直す契機をここから受け取る。
 */
import { ref } from "vue";
import { PELE_TOKENS, type PelePalette } from "./mermaid";

const media =
  typeof matchMedia === "function" ? matchMedia("(prefers-color-scheme: dark)") : null;

export const pageScheme = ref<"light" | "dark">(media?.matches ? "dark" : "light");

media?.addEventListener("change", (event) => {
  pageScheme.value = event.matches ? "dark" : "light";
});

/**
 * 図の配色。Swiftがページへ渡したCSS変数から読む。`<img>` の中のSVGへは外のCSS変数が届かないので、
 * 値で焼き込む。`light-dark()` を含む変数もあるので、変数の字ではなく色として解いた値を読む
 * (見えない要素の `color` に当てて、計算された値を取る)。
 *
 * 色は外観でしか替わらないので、外観ごとに1回だけ読み、すべての図で使い回す。
 */
const palettes = new Map<string, PelePalette>();

export const pagePalette = (): PelePalette => {
  const scheme = pageScheme.value;
  const known = palettes.get(scheme);
  if (known) return known;
  const probe = document.createElement("span");
  probe.style.display = "none";
  document.body.append(probe);
  try {
    const palette: Record<string, string> = {};
    for (const [name, token] of Object.entries(PELE_TOKENS)) {
      probe.style.color = `var(${token})`;
      palette[name] = getComputedStyle(probe).color;
    }
    palettes.set(scheme, palette);
    return palette;
  } finally {
    probe.remove();
  }
};
