<script setup lang="ts">
// TSUZURA: 本文のSVGをページのDOMに入れず、mermaidと同じく画像として読む。
// 親が原文をキーにしているので、読み込みの失敗はこの版の図にだけ残る。
import { computed, ref } from "vue";
import { svgDataUrl } from "./mermaid";
import { inlineSvgSize } from "./inline-svg";
import { pagePalette } from "./page-scheme";

const props = defineProps<{ text: string }>();
const failed = ref(false);

// 開始タグの属性だけを見る。子の寸法や、引用符の中の「>」や属性らしい字を拾わない。
const source = props.text.trimStart();
const root = source.match(/^<svg(?:[^>"']|"[^"]*"|'[^']*')*>/)?.[0] ?? "";
const attributes = new Map<string, string>();
for (const match of root.matchAll(/\s([^\s"'=<>]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/g)) {
  attributes.set(match[1], match[2] ?? match[3]);
}

const fontSize = parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--md-font-size"));
const size = inlineSvgSize(attributes, fontSize);

// HTMLの中で省略できる名前空間と、本文から継承していた文字色・書体だけを補う。
// SVG自身の指定を優先するため、styleを上書きせずプレゼンテーション属性を使う。
const url = computed(() => {
  const defaults = [];
  if (!attributes.has("xmlns")) defaults.push('xmlns="http://www.w3.org/2000/svg"');
  if (source.includes("xlink:") && !attributes.has("xmlns:xlink"))
    defaults.push('xmlns:xlink="http://www.w3.org/1999/xlink"');
  if (!attributes.has("color")) defaults.push(`color="${pagePalette()["--pele-fg"]}"`);
  if (!attributes.has("font-family")) defaults.push('font-family="-apple-system, sans-serif"');
  if (!attributes.has("font-size")) defaults.push(`font-size="${fontSize}px"`);
  return svgDataUrl(source.replace(/^<svg/, `<svg ${defaults.join(" ")}`));
});
</script>

<template>
  <pre v-if="failed" class="msg-code">{{ text }}</pre>
  <img v-else class="msg-svg" :src="url" :width="size.width" :height="size.height"
    :style="size.style"
    alt="" decoding="async" @error="failed = true" />
</template>
