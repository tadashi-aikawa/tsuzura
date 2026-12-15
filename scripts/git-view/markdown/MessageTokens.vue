<script setup lang="ts">
/**
 * 行内トークン(`InlineToken[]`)を要素として積む。parliamentの `MessageTokens.vue` を
 * TSUZURAのGitビュー向けに縮めたもの。
 *
 * ## 押せる要素を1つも作らない
 *
 * Gitビューの差分はページのJavaScriptを無効にし、リンクの遷移も止めている。
 * `<a href>` を置くと、押しても何も起きないのに押せる見た目だけが残るので、
 * リンクは下線の付いた `span` で描き、行き先は表示しない。
 *
 * ## 画像はその版のものを表示する
 *
 * ローカルの画像は、そのフェイスの版の画像をSwiftのスキームのハンドラーから読む(`MessageImage.vue`)。
 * リモートの画像と、読めなかった画像は、代替テキスト(無ければパス)を画像の印と一緒に字で出す。
 * 読めなかったことは画像ごとに持つ(1枚の失敗で行の全部の画像を描き直さない)。
 *
 * ## HTMLを文字列として組み立てない
 *
 * `v-html` も `innerHTML` も使わない。生のHTMLはパーサー(`message-tokens.ts`)が
 * `<br>` とリストの印だけをトークンにし、残りは字として運ぶので、ここでは
 * テンプレートの補間(Vueがテキストノードとして入れる)だけで描ける。
 */
import { computed, inject } from "vue";
import { footnoteSideKey } from "./footnote-side";
import { listLayout } from "./html-list";
import type { InlineToken } from "./message-tokens";
import HtmlListItem from "./HtmlListItem.vue";
import MessageImage from "./MessageImage.vue";

const props = defineProps<{
  tokens: InlineToken[];
  footnoteSide?: "old" | "new";
}>();

const inheritedSide = inject(footnoteSideKey, computed(() => "new" as const));
const side = computed(() => props.footnoteSide ?? inheritedSide.value);

/** HTMLのリストを含むときだけ、地の文と項目の区間へ割る(`html-list.ts`) */
const listSegments = computed(() =>
  listLayout(props.tokens.map((token) => ({ token, mark: "equal" as const }))),
);

/** 脚注の番号。左のペインは変更前の定義の番号で数える(定義が消えていれば今の番号) */
const footnoteNumber = (token: Extract<InlineToken, { kind: "footnote" }>): string => {
  const definition = side.value === "old" ? (token.before ?? token.definition) : token.definition;
  return definition ? String(definition.number) : token.text;
};

</script>

<template>
  <template v-if="listSegments">
    <template v-for="(segment, index) in listSegments" :key="index">
      <HtmlListItem
        v-if="segment.kind === 'item'"
        :depth="segment.depth"
        :marker="segment.marker"
        :ordered="segment.ordered"
        :mark="segment.mark"
      ><MessageTokens
        :tokens="tokens.slice(segment.start, segment.end)"
        :footnote-side="footnoteSide"
      /></HtmlListItem>
      <MessageTokens
        v-else
        :tokens="tokens.slice(segment.start, segment.end)"
        :footnote-side="footnoteSide"
      />
    </template>
  </template>
  <template v-else><template v-for="(token, at) in tokens" :key="at">
    <sup v-if="token.kind === 'footnote'" class="tok-footnote">{{ footnoteNumber(token) }}</sup>
    <code v-else-if="token.kind === 'code' || token.kind === 'url'" class="tok-code">{{ token.text }}</code>
    <MessageImage
      v-else-if="token.kind === 'imageEmbed' || token.kind === 'imageLink'"
      :token="token"
      :side="side"
    />
    <span
      v-else-if="
        token.kind === 'plainLink' || token.kind === 'anchorLink' || token.kind === 'wikilink'
      "
      class="tok-link"
    >{{ token.text }}</span>
    <span v-else-if="token.kind === 'link'" class="tok-link"><component :is="token.decor ?? 'span'">{{ token.text }}</component></span>
    <strong v-else-if="token.kind === 'strong'">{{ token.text }}</strong>
    <em v-else-if="token.kind === 'em'">{{ token.text }}</em>
    <del v-else-if="token.kind === 'del'">{{ token.text }}</del>
    <br v-else-if="token.kind === 'break'" />
    <span v-else>{{ token.text }}</span>
  </template></template>
</template>

<style scoped>
/* TSUZURA: 地・角丸・書体はMarkdownプレビューの `:not(pre) > code` にそろえる(`markdown-tokens`) */
.tok-code {
  padding: var(--md-inline-code-padding);
  border-radius: var(--md-inline-code-radius);
  background: var(--inset);
  font-family: var(--md-mono);
  font-size: var(--md-code-size);
  overflow-wrap: anywhere;
  -webkit-box-decoration-break: clone;
  box-decoration-break: clone;
}

/*
 * TSUZURA: Markdownプレビューのリンクと同じ色にする。プレビューも遷移を無効にしたまま
 * リンクの色で描くので、押せないことは同じ
 */
.tok-link {
  color: var(--link);
  text-decoration: underline;
}

.tok-footnote {
  color: var(--fg-dim);
  font-size: 0.75em;
}
</style>
