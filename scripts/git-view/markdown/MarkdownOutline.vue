<script setup lang="ts">
// parliamentの MarkdownOutline.vue を元に、TSUZURAでは左サイドバーの「見出し」タブに表示する。
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from "vue";
import { currentOutlineAt, type OutlineItem, outlineTitle } from "./markdown-outline";
import { MatchedName } from "../matched-name";

const props = defineProps<{
  /** 目次の項目(`outlineItems`)。**空ならコンテナごと出さない**のは呼ぶ側の仕事 */
  items: OutlineItem[];
  matches: Record<number, number[]>;
  /**
   * いま居る行(`data-row`)。**移動でしか動かない**(栞と同じ約束)──
   * 本文をスクロールしても追従しない。`null` なら1つも光らない。
   */
  current: number | null;
}>();

const emit = defineEmits<{ goto: [at: number] }>();

/** 光らせる項目。**その行を含む節**は1つしかない(`currentOutlineAt`) */
const here = computed(() => currentOutlineAt(props.items, props.current));

/** コンテナ(流れる領域)。現在地を見える位置へ引き戻すために掴む */
const listEl = ref<HTMLElement | null>(null);

// 本文のスクロール位置を変えず、見出しが枠の外に出た分だけ一覧を動かす。
const revealHere = async (): Promise<void> => {
  const at = here.value;
  if (at === null) return;
  await nextTick();
  const box = listEl.value;
  const item = box?.querySelector<HTMLElement>(`[data-outline="${at}"]`);
  if (!box || !item) return;
  const view = box.getBoundingClientRect();
  const seat = item.getBoundingClientRect();
  if (seat.top < view.top) box.scrollTop += seat.top - view.top;
  else if (seat.bottom > view.bottom) box.scrollTop += seat.bottom - view.bottom;
};

// タブを開いたときもResizeObserverで現在地を表示範囲に戻す。
watch(() => here.value, revealHere);

let resize: ResizeObserver | null = null;
onMounted(() => {
  const box = listEl.value;
  if (!box || typeof ResizeObserver === "undefined") return;
  resize = new ResizeObserver(() => void revealHere());
  resize.observe(box);
});
onBeforeUnmount(() => resize?.disconnect());
</script>

<template>
  <div ref="listEl" class="outline">
    <ul class="outline-list">
      <li
        v-for="(item, index) in items"
        :key="item.at"
        :class="[
          `is-d${item.depth}`,
          item.tone ? `is-${item.tone}` : null,
          { 'is-here': item.at === here, 'is-gone': item.removed },
        ]"
      >
        <!--
          いま居る節は **`aria-current="location"` でも言う** ── 背景と字の濃さだけだと、
          読み上げの人には「どこに居るか」が1つも届かない。値が `location` なのは、
          これが並びの中の**現在位置**だから(`page` でも `step` でもない)。

          節の印(緑 / 赤)は `title` の側で字にしてある(`outlineTitle`)。
        -->
        <button
          type="button"
          :data-outline="item.at"
          :title="outlineTitle(item)"
          :aria-current="item.at === here ? 'location' : undefined"
          @click="emit('goto', item.at)"
        >
          <MatchedName :name="item.text" :offsets="matches[index]" />
        </button>
      </li>
    </ul>
  </div>
</template>

<style scoped>
.outline {
  flex: 1;
  min-height: 0;
  overflow-y: auto;
  overscroll-behavior: contain;
}
.outline-list {
  margin: 0;
  padding: 8px;
  list-style: none;
}

/*
 * 1項目。**行頭の3pxのバーがその節に含まれる変更**を言う ── 色の語彙は
 * ガター・右のバーと同じ(緑=足した / 赤=消した)で、新しい色相を1つも足していない。
 */
.outline-list li {
  position: relative;
}

.outline-list li::before {
  content: "";
  position: absolute;
  top: 3px;
  bottom: 3px;
  left: 0;
  width: 3px;
  border-radius: 1px;
}

.outline-list li.is-add::before {
  background: var(--diff-add);
}

.outline-list li.is-del::before {
  background: var(--diff-del);
}

/*
 * 追加と削除が同じ節に居る。**上下に割る**(右のバーは左右に割っているが、あちらは
 * 3pxの幅を1.5pxずつに分けても縦に長いので読める)── ここは幅が3pxしかないので、
 * 左右に割ると1.5pxずつになって**どちらの色も見えなくなる**。
 */
.outline-list li.is-both::before {
  background-image: linear-gradient(to bottom, var(--diff-del) 50%, var(--diff-add) 50%);
}

/*
 * 項目の字。**2行で打ち切る**(全文は `title`)── 見出しは1行に収まらないことが
 * 普通にあるが、3行を許すと1項目が本文並みの丈になって一覧としての速さが消える。
 */
.outline-list button {
  display: -webkit-box;
  overflow: hidden;
  width: 100%;
  padding: 3px 6px 3px 11px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  color: var(--fg-dim);
  font: inherit;
  font-size: 11.5px;
  line-height: 1.45;
  text-align: left;
  cursor: pointer;
  -webkit-box-orient: vertical;
  -webkit-line-clamp: 2;
}

.outline-list button:hover {
  background: var(--card-2);
  color: var(--fg-mid);
}

/*
 * レベルの字下げ。**11pxずつ**(ツリーのディレクトリと同じ歩幅)で、深いレベルは字も一段小さく。
 * 罫線は引かない ── ツリーのディレクトリの罫線と同じ列に2種類の縦線が並ぶと、
 * 行頭の変更のバーがそのどちらかに見える。
 */
.outline-list li.is-d1 button {
  padding-left: 22px;
  font-size: 11px;
}

.outline-list li.is-d2 button {
  padding-left: 33px;
  font-size: 11px;
}

.outline-list li.is-d3 button {
  padding-left: 44px;
  font-size: 11px;
}

/*
 * いま居る節。**地を持ち上げて字を濃くする**。藍は栞の色なので借りない
 * ── 同じ藍を2箇所で使うと、本文の栞と目次の現在地が同じものを指していると読める。
 *
 * **ファイルツリーの選択(`DiffFileTree` の `.file.on`)とは別の言い方にする**
 * (2026-09-01)。初版は両方が `--card` + 1px の縁 + 太字で**1文字も違わず**、
 * それが「ツリーと目次が同じ1枚の板に見える」の半分の原因だった ──
 * ツリーは反転(地と字を入れ替える)へ移したので、こちらは**持ち上げるだけ**に留める。
 *
 * ここが弱くならないのは、周りの項目が `--fg-dim` で並んでいるから
 * ── 字の濃さ(`--fg-dim` → `--fg`)そのものが差になる。
 * ツリーは全行が `--fg` なので、同じ手では太さしか残らなかった。
 */
/* TSUZURA: 列の背景が `--card` なので、一段沈めた `--card-2` で持ち上げる代わりにする */
.outline-list li.is-here button {
  background: var(--card-2);
  box-shadow: inset 0 0 0 1px var(--line);
  color: var(--fg);
  font-weight: 600;
}

/*
 * この版で消えた見出し。**打ち消し線**(色は赤のバーが既に言っている)。
 * 「削除を畳む」がONなら項目そのものが出ない(`outlineItems`)。
 */
.outline-list li.is-gone button {
  text-decoration: line-through;
  text-decoration-color: var(--diff-del);
}
</style>
