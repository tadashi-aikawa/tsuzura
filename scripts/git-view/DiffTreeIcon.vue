<script lang="ts">

// v-html に渡すのはバンドルに含めた SVG だけ。リポジトリの文字列は含めない。
const icons: Record<string, string> = FILE_ICONS;
const svgOf = (name: string) => Object.hasOwn(icons, name) ? icons[name] : "";
const monochrome = (svg: string): string => svg.replace(/fill="#[0-9a-fA-F]+"/g, 'fill="currentColor"');
</script>

<script setup lang="ts">

import { computed } from "vue";

const props = defineProps<{

  name: string;

  mono?: boolean;
}>();

const html = computed(() => {
  const svg = svgOf(props.name);
  return props.mono ? monochrome(svg) : svg;
});
</script>

<template>

  <span class="tree-icon" aria-hidden="true" v-html="html" />
</template>

<style scoped>
.tree-icon {
  display: inline-flex;
  flex: none;
  width: 14px;
  height: 14px;
}

.tree-icon :deep(svg) {
  display: block;
  width: 14px;
  height: 14px;
}
</style>
