<script setup lang="ts">
/**
 * 見出しのアウトライン。左の列の**下段**、ファイルツリーの下に置く目次で、材料は `markdown-outline.ts` が組んだ項目。
 * parliamentの `MarkdownOutline.vue` を写した(仕様はparliamentの `docs/diff-view-screen.md` の「見出しのアウトライン」)。
 *
 * TSUZURAで変えたもの:
 * - ツリーとの間の境目のドラッグは写していない。ツリーは列の55%で頭打ちにし、残りを目次へ配る(`diff.css`)
 *
 * ## 重ねず、本文の幅も変えない
 *
 * 「フローティング」が要求しているのは**流れずに付いてくる**ことなので、本文に重ねなくても満たせる。
 * 本文を隠さず、本文の幅も変えない置き方がツリーの下だった。
 *
 * ## 既に在る道具と役割が重ならない
 *
 * ガター=その行が何か / 栞=いま何個目か。
 * 目次だけが答えるのは**変更の無い場所へ行く手段**と、**節ごとの変更の集まり方**。
 *
 * ## 押せるものは行そのもの
 *
 * 項目は `<button>`(ファイルツリーの行と同じ作り)。キーでも辿れて、押せることが
 * 姿を見なくても分かる ── 目次は「読むもの」ではなく「行くもの」。
 */
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from "vue";
import { currentOutlineAt, type OutlineItem, outlineTitle } from "./markdown-outline";

const props = defineProps<{
  /** 目次の項目(`outlineItems`)。**空ならコンテナごと出さない**のは呼ぶ側の仕事 */
  items: OutlineItem[];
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

/**
 * 現在地が**枠の外に出たら見える位置へ寄せる**。見出しの多い目次では、`]` で本文を進めても
 * **光っている項目が枠の外に居る**ことが普通に起きる ── 現在地の印は
 * 「見えていて初めて現在地」なので、印だけ付けて放っておくのは何も言っていないのと同じ。
 *
 * - **見えているときは動かさない**。読み手が目次を自分で送っている最中に
 *   毎回引き戻すと、**目次を眺める**という操作ができなくなる
 * - 寄せ方は `nearest`(中央へは寄せない)── 1つ隣の節へ進んだだけで
 *   目次が半画面ぶん飛ぶと、いま見えていた並びを見失う
 * - **`scrollIntoView` は使わない**。あれは祖先のコンテナまで一緒に動かすので、
 *   目次を揃えたつもりで**本文の読みかけの位置が動く**(`diff-scroll.ts` と同じ判断)
 * - **上へ寄せるときはバッジのぶんを空ける**。バッジは `sticky` でコンテナの上端に貼り付いているので、
 *   上端ぴったりへ送ると**現在地がバッジの下に隠れる**
 *
 * 位置は `getBoundingClientRect` で測る ── `offsetTop` は最も近い位置指定の祖先が起点で、
 * ここでは項目の `<li>`(`position: relative`)が基準になってしまう。
 */
const revealHere = async (): Promise<void> => {
  const at = here.value;
  if (at === null) return;
  await nextTick();
  const box = listEl.value;
  const item = box?.querySelector<HTMLElement>(`[data-outline="${at}"]`);
  if (!box || !item) return;
  const view = box.getBoundingClientRect();
  const seat = item.getBoundingClientRect();
  const head = box.querySelector<HTMLElement>(".outline-head")?.offsetHeight ?? 0;
  if (seat.top < view.top + head) box.scrollTop += seat.top - view.top - head;
  else if (seat.bottom > view.bottom) box.scrollTop += seat.bottom - view.bottom;
};

/*
 * 寄せ直す契機は3つ。**現在地が変わったときだけでは足りない**
 * ── ウィンドウを縮めて目次が狭くなったときと、畳んでいる間に `]` で動いてから開いたときは、
 * 現在地は動いていないのに**枠のほうが動く**。
 */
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
  <!--
    **畳めるのは目次だけ**(ツリーは畳めない)。列を狭くしたときに手放してよいのは
    後から足したこちらで、ファイルを選ぶ領域は画面の軸だから。

    `<details>` に持たせるので**開閉を自分で書かない** ── キーで開けて、
    畳んだ状態も見た目で分かる。**幅で自動的に畳まない**のは、掴んで幅を変えている
    最中に読んでいたものが消えるため(閉じるかどうかは読み手が決める)。
  -->
  <details ref="listEl" class="outline" open @toggle="revealHere()">
    <summary class="outline-head">
      見出し
      <span class="outline-count">{{ items.length }}</span>
    </summary>
    <ul class="outline-list">
      <li
        v-for="item in items"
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
          {{ item.text }}
        </button>
      </li>
    </ul>
  </details>
</template>

<style scoped>
/*
 * コンテナ。**残りの空きを全部もらい、その中で流れる**。
 *
 * 初版は逆で、目次に `max-height: 45%` を持たせて伸びない側(`flex: none`)へ回していた
 * ── 「ツリーを55%で頭打ち」をツリーに書くと、見出しが3つしかないノートでも
 * ツリーが55%で止まって空きを取り上げる、という読みだった。
 *
 * **その読みが成り立っていたのは、目次が流れなかったから**(2026-08-30 タダシFB
 * 「見出しが多い(74)と目次が枠に入り切らない」)。45%は「そこで**切る**」の意味に
 * なっていて、ファイルが5つのコミットでは**列の下半分が空いたまま目次だけが切れていた**。
 *
 * 目次が自分で流れるようになった以上、上限の役目は**ツリーの取り分の保証**だけ
 * ── だから上限は**ツリーの側**(`.side-scroll` の `max-height: 55%`)へ移し、
 * 目次は残りを全部もらう:
 *
 * - ツリーが短い … 目次が残り全部をもらう(74項目でも空きが出ない)
 * - ツリーが長い … ツリーが55%で止まり、目次に45%が残る
 * - 目次が短い … コンテナは伸びるが**項目はツリーの真下から並ぶ**ので、見た目は変わらない
 *   (地も罫線も持たないコンテナなので、伸びていることは見えない)
 */
/*
 * **基準の丈は 0**(`flex-basis: 0`)。`auto` にすると基準が中身の丈(数千px)になり、
 * コンテナに入らない時点で**ツリーまで一緒に縮む** ── ファイルが5つのコミットで
 * ツリーが 191px から 86px へ潰れた(実機で拾った)。0から伸ばす形にすれば、
 * 縮む相手はツリーの中身ではなく**空き**になる。
 */
.outline {
  display: flex;
  flex: 1 1 0;
  flex-direction: column;
  min-height: 0;
  /*
   * **流すのはこのコンテナそのもの**(2026-08-30 タダシFB「見出しが多い(74)と枠に入り切らない」)。
   *
   * 中の `<ul>` に `overflow-y: auto` を持たせていたが**効かなかった**
   * ── `<details>` は中身を**匿名の箱**(`::details-content`)で包むので、
   * `<ul>` はこの flex の子ではなく、`flex-shrink` も `min-height: 0` も届かない。
   * 実機で `.outline` は45%(419px)に収まっているのに `<ul>` が2,119pxのまま伸びていた。
   *
   * `::details-content` を直接組む手もあるが、**コンテナの内側の匿名の箱に頼らない**ほうを採った
   * ── 流す責任を外側の1つへ寄せれば、`<details>` の実装差に依らない。
   * バッジは `position: sticky` で上に残すので、「バッジは残して項目だけ流れる」姿は変わらない。
   */
  overflow-y: auto;
  /* TSUZURA: ツリーとの境目のつまみを持たないので、境の線はここが引く */
  border-top: 1px solid var(--line);
  overscroll-behavior: contain;
}

/*
 * **畳んだら領域を手放す**。伸ばす側のまま畳むと、中身だけ消えて**列に大きな空白が残る**
 * ── 狭い列で手放してよいのは目次のほうだ、という畳める理由そのものが成り立たなくなる。
 * ツリーの上限も外れる(`diff.css` の `.side.has-outline:has(...)`)。
 */
.outline:not([open]) {
  flex: none;
}

/*
 * 見出しのバッジ。**ツリーとの境を名乗るだけ**なので、字は最小・色は薄く。
 * 件数を添えるのは、畳んだときに「何項目を畳んだか」が残るため。
 */
.outline-head {
  display: flex;
  position: sticky;
  z-index: 1;
  top: 0;
  flex: none;
  align-items: center;
  gap: 6px;
  padding: 7px 10px 5px;
  /* TSUZURA: 左の列の背景(`diff.css` の `.side`)と同じ */
  background: var(--card);
  color: var(--fg-dim);
  font-size: 10.5px;
  letter-spacing: 0.04em;
  cursor: pointer;
  list-style: none;
}

.outline-head::marker,
.outline-head::-webkit-details-marker {
  display: none;
}

/* 開閉の三角。**ツリーの節点と同じ字**(同じ列の中で開閉の記号を2つ作らない) */
.outline-head::before {
  content: "▸";
  display: inline-block;
  width: 8px;
  font-size: 9px;
}

.outline[open] > .outline-head::before {
  content: "▾";
}

.outline-count {
  color: var(--fg-dim);
  font-variant-numeric: tabular-nums;
  opacity: 0.75;
}

/* 項目の並び。**流すのはコンテナのほう**(上の `.outline` の注)── ここは中身ぶん伸びる */
.outline-list {
  margin: 0;
  padding: 0 8px 8px;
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
