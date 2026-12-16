<script setup lang="ts">
import type { GraphRefLabel } from "./commit-graph-refs";
import { onMounted, onBeforeUnmount, ref, useTemplateRef, watch } from "vue";
import GraphRefIcon from "./GraphRefIcon.vue";
import GraphTrackingCounts from "./GraphTrackingCounts.vue";
import PinMark from "./PinMark.vue";

/** `pinned`: 履歴で固定中のref。そのラベルの名前の後ろにピンを出す */
const props = defineProps<{ labels: GraphRefLabel[]; pinned?: string | null }>();
const strip = useTemplateRef<HTMLElement>("strip");
const digit = useTemplateRef<HTMLElement>("digit");
const visible = ref(1);
let observer: ResizeObserver | undefined;

function fit() {
  const el = strip.value;
  if (!el?.parentElement || !digit.value) return;
  // 件名にも幅を残す。先頭のrefだけは長くても全文を出す。
  const budget = el.parentElement.clientWidth * 0.62;
  const labels = el.querySelectorAll<HTMLElement>(".ref");
  const digitWidth = digit.value.getBoundingClientRect().width;
  let used = 0;
  let count = 0;
  for (const label of labels) {
    used += (count ? 3 : 0) + label.getBoundingClientRect().width;
    const rest = labels.length - count - 1;
    const more = rest ? 3 + (1 + String(rest).length) * digitWidth : 0;
    if (count && used + more > budget) break;
    count++;
  }
  visible.value = count;
}
watch(() => [props.labels, props.pinned], fit, { flush: "post" });
onMounted(() => {
  if (!strip.value?.parentElement) return;
  observer = new ResizeObserver(fit);
  observer.observe(strip.value.parentElement);
  fit();
});
onBeforeUnmount(() => observer?.disconnect());
</script>

<template>
  <span ref="strip" class="ref-list" :title="labels.map(label => [label.title, label.upstream?.fullName].filter(Boolean).join(' │ ')).join('\n')">
    <span ref="digit" class="measure" aria-hidden="true">0</span>
    <!-- 押すとそのブランチだけを濃く残す。detached HEADはブランチではないので除く(`CommitHistory` が拾う)。
      まとめた追跡先の部分は、追跡先のrefを指す -->
    <span v-for="(label, i) in labels" :key="label.ref" class="ref"
      :data-focus-ref="label.kind === 'detached' ? undefined : label.ref"
      :class="[label.kind, { primary: label.primary, 'checked-out': label.checkedOut, paired: label.upstream, measure: i >= visible }]" :aria-hidden="i >= visible">
      <span class="ref-name">
        <GraphRefIcon v-if="label.kind !== 'detached'" :kind="label.kind" />
        {{ label.name }}
        <span v-if="label.count" class="count"><GraphTrackingCounts :ahead="label.count.ahead" :behind="label.count.behind" /></span>
        <PinMark v-if="pinned === label.ref" />
      </span>
      <span v-if="label.upstream" class="upstream" :data-focus-ref="label.upstream.ref">
        <GraphRefIcon kind="remote" />
        {{ label.upstream.name }}
        <PinMark v-if="pinned === label.upstream.ref" />
      </span>
    </span>
    <span v-if="visible < labels.length">+{{ labels.length - visible }}</span>
  </span>
</template>

<style scoped>
.ref-list { position: relative; display: inline-flex; flex: none; align-items: center; gap: 3px; font: 11px ui-monospace, SFMono-Regular, Menlo, monospace; }
.ref { display: inline-flex; flex: none; align-items: stretch; box-sizing: border-box; height: 17px; border: 1px solid var(--fg-mid); border-radius: 8px; }
.ref-name, .upstream { display: inline-flex; align-items: center; gap: 3px; padding: 0 5px; }
.ref.primary { font-weight: bold; border-color: currentColor; }
.ref.tag { border-radius: 2px; border: 1px dashed var(--fg-dim); }
.ref.remote, .ref.detached { border-color: var(--fg-dim); color: var(--remote-ref-color, var(--fg-mid)); }
.ref.checked-out { border-color: var(--ref-fill, var(--fg)); }
.checked-out .ref-name {
  background: var(--ref-fill, var(--fg)); color: var(--ref-fill-text, var(--card)); border-radius: 6px;
  --tracking-ahead: var(--ref-fill-ahead, var(--ahead-ink));
  --tracking-behind: var(--ref-fill-behind, var(--behind-ink));
}
.checked-out.paired .ref-name { border-radius: 6px 0 0 6px; }
.upstream { border-left: 1px solid var(--fg-dim); color: var(--remote-ref-color, var(--fg-mid)); font-weight: normal; }
.checked-out .upstream { border-color: var(--ref-fill, var(--fg)); }
.count { font: 600 11px system-ui, sans-serif; font-variant-numeric: tabular-nums; }
.measure { position: absolute; visibility: hidden; pointer-events: none; }
</style>
