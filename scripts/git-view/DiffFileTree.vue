<script setup lang="ts">

import { MatchedName } from "./matched-name";
import { fileIconName } from "./file-icon";
import type { DiffTreeNode } from "./diff-tree";
import DiffTreeIcon from "./DiffTreeIcon.vue";

const STATUS_LABEL = { added: "追加", modified: "変更", deleted: "削除", renamed: "名前の変更" };
const STATUS_MARK = { added: "A", modified: "M", deleted: "D", renamed: "R" };
const STAGE_LABEL = { staged: "ステージ済み", partial: "一部ステージ済み", unstaged: "未ステージ" };

const props = defineProps<{
  nodes: DiffTreeNode[];
  matches: Map<DiffTreeNode, number[]>;
  stages: Map<DiffTreeNode, keyof typeof STAGE_LABEL>;
  enabled: boolean;
  selected: number;
  folder: { first: number; depth: number } | null;
}>();

const emit = defineEmits<{
  select: [index: number];
  folder: [first: number, depth: number];
  action: [action: { treeAction: string; index: number; depth?: number; detail?: number }];
}>();

function toggle(event: MouseEvent, node: DiffTreeNode) {
  if (!event.isTrusted || !props.enabled) return;
  emit("action", { treeAction: "toggle", detail: event.detail, index: node.index,
    ...(node.kind === "dir" ? { depth: node.depth } : {}) });
}
</script>

<template>
  <ul class="tree">
    <li v-for="node in nodes" :key="node.kind + node.index">
      <details v-if="node.kind === 'dir'" open>
        <summary
          class="dir"
          :data-first="node.index" :data-depth="node.depth"
          :class="{ on: folder?.first === node.index && folder.depth === node.depth }"
          @click="emit('folder', node.index, node.depth)"
        >
          <span v-if="stages.has(node)" class="stage-mark" :class="stages.get(node)"
            role="button" :aria-disabled="!enabled" :aria-label="STAGE_LABEL[stages.get(node)!]"
            :title="stages.get(node) === 'staged' ? 'アンステージ (Space)' : 'ステージ (Space)'"
            @click.stop.prevent="toggle($event, node)"></span>
          <DiffTreeIcon class="when-open" name="folder-open" mono />
          <DiffTreeIcon class="when-closed" name="folder" mono />
          <span class="dir-name"><MatchedName :name="node.name" :offsets="matches.get(node)" /></span>
          <span class="count">{{ node.fileCount }}</span>
        </summary>
        <DiffFileTree
          :nodes="node.children"
          :matches="matches"
          :stages="stages"
          :enabled="enabled"
          @action="emit('action', $event)"
          :selected="selected"
          :folder="folder"
          @folder="(first, depth) => emit('folder', first, depth)"
          @select="emit('select', $event)"
        />
      </details>
      <button
        v-else
        type="button"
        class="file"
        :class="{ on: !folder && node.index === selected }"
        :title="node.path"
        :data-index="node.index"
        @click="emit('select', node.index)"
        @dblclick="$event.isTrusted && emit('action', { treeAction: 'open', index: node.index })"
      >
        <span v-if="node.file.stage" class="stage-mark" :class="node.file.stage"
          role="button" :aria-disabled="!enabled" :aria-label="STAGE_LABEL[node.file.stage]"
          :title="node.file.workingCopy ? 'ステージ (Space)' : 'アンステージ (Space)'"
          @click.stop.prevent="toggle($event, node)" @dblclick.stop></span>
        <span class="badge" :class="`is-${node.file.status}`" :title="STATUS_LABEL[node.file.status]">
          {{ STATUS_MARK[node.file.status] }}
        </span>
        <DiffTreeIcon :name="fileIconName(node.path)" />
        <span class="name"><MatchedName :name="node.name" :offsets="matches.get(node)" /></span>
        <span v-if="node.file.additions || node.file.deletions" class="nums">
          <span v-if="node.file.additions" class="add">+{{ node.file.additions }}</span>
          <span v-if="node.file.deletions" class="del">−{{ node.file.deletions }}</span>
        </span>
      </button>
    </li>
  </ul>
</template>

<style scoped>
.tree {
  margin: 0;
  padding: 0;
  list-style: none;
}

.tree .tree {
  margin-left: 9px;
  border-left: 1px solid var(--line-soft);
  padding-left: 4px;
}

.dir {
  display: flex;
  align-items: center;
  gap: 6px;
  padding: 3px 6px;
  border-radius: 6px;
  color: var(--fg-mid);
  font-size: 11.5px;
  cursor: pointer;
  list-style: none;
}

.dir-name {
  overflow: hidden;
  flex: 1 1 auto;
  min-width: 0;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.count {
  flex: none;
  color: var(--fg-dim);
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
  font-size: 10.5px;
  font-variant-numeric: tabular-nums;
}

details[open] > .dir .count {
  display: none;
}

details:not([open]) > .dir:not(.on) {
  color: var(--fg-dim);
}

.dir::marker,
.dir::-webkit-details-marker {
  display: none;
}

details[open] > .dir > .when-closed,
details:not([open]) > .dir > .when-open {
  display: none;
}

.dir:hover {
  background: var(--card-2);
}

.file {
  display: flex;
  align-items: center;
  gap: 6px;
  width: 100%;
  padding: 3px 6px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  color: var(--fg);
  font: inherit;
  font-size: 12px;
  text-align: left;
  cursor: pointer;
}

.file:hover {
  background: var(--card-2);
}

.file.on {
  background: var(--fg);
  color: var(--bg);
  font-weight: 600;
}

.file.on .badge,
.file.on .add,
.file.on .del {
  color: var(--bg);
}

.file.on :deep(.tree-icon svg [fill]:not([fill="none"])),
.file.on :deep(.tree-icon svg [style*="fill"]) {
  fill: currentColor !important;
}

.file.on :deep(.tree-icon) {
  color: var(--bg);
}

.badge {
  flex: none;
  width: 1em;
  color: var(--fg-mid);
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
  font-size: 10.5px;
  font-weight: 700;
  text-align: center;
}

.badge.is-added {
  color: var(--diff-add);
}

.badge.is-modified {
  color: var(--diff-mod);
}

.badge.is-deleted {
  color: var(--diff-del);
}

.name {
  overflow: hidden;
  flex: 1 1 auto;
  min-width: 0;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.nums {
  display: flex;
  flex: none;
  gap: 4px;
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
  font-size: 10.5px;
  font-variant-numeric: tabular-nums;
}

.add {
  color: var(--diff-add);
}

.del {
  color: var(--diff-del);
}
</style>
