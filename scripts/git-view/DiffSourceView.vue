<script setup lang="ts">
import { DiffFile, DiffModeEnum, DiffView, getLang, highlighter } from "@git-diff-view/vue";
import { createTwoFilesPatch } from "diff";
import { computed } from "vue";

const props = defineProps<{
  oldPath: string;
  newPath: string;
  oldText: string;
  newText: string;
  theme: "light" | "dark";
}>();

// パッチの見出しは固定する。改行を含むパスが本文やハンクの区切りにならないようにする。
const diffFile = computed(() => {
  const detected = getLang(props.newPath);
  const lang = highlighter.hasRegisteredCurrentLang(detected) ? detected : "plaintext";
  const patch = createTwoFilesPatch("old", "new", props.oldText, props.newText, "", "");
  const file = new DiffFile(props.oldPath, props.oldText, props.newPath, props.newText, [patch], lang, lang);
  // DiffView は計算結果だけを複製する。テーマを含め、渡す前に組み立てる。
  file.initTheme(props.theme);
  file.initRaw();
  file.initSyntax({});
  file.buildSplitDiffLines();
  return file;
});
</script>

<template>
  <div class="src">
    <DiffView
      :key="`${newPath}:${theme}`"
      :diff-file="diffFile"
      :diff-view-mode="DiffModeEnum.Split"
      :diff-view-theme="theme"
      :diff-view-wrap="true"
      :diff-view-highlight="true"
      :diff-view-font-size="12.5"
      :diff-view-add-widget="false"
    />
  </div>
</template>

<style scoped>
.src {
  min-width: 0;
}

.src :deep(.diff-tailwindcss-wrapper[data-theme] .diff-style-root) {
  --diff-border--: var(--line);
  --diff-plain-content--: var(--card);
  --diff-empty-content--: var(--card-2);
  --diff-expand-content--: var(--card-2);
  --diff-hunk-content--: var(--card-2);
  --diff-hunk-content-color--: var(--fg-dim);
  --diff-add-content--: var(--diff-add-soft);
  --diff-del-content--: var(--diff-del-soft);

  --diff-add-content-highlight--: var(--diff-add-strong);
  --diff-del-content-highlight--: var(--diff-del-strong);
}

.src :deep(.diff-tailwindcss-wrapper) {
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
}
</style>
