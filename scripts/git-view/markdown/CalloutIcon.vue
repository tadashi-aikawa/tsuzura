<script setup lang="ts">
/**
 * calloutの種別の印(`callout.ts` の `CalloutFace`)。
 *
 * **絵文字は使わない**。あれは自分の色を持ち込むので、コンテナが「色は題の行だけ」と決めた
 * 面積の約束を絵文字1個で破ることになる ── 線画を `currentColor` で描き、
 * 色はコンテナの `--adm-ink` から降ってくる形にする。
 *
 * **SVGはテンプレートの要素として書く**(文字列 + `v-html` にしない)。
 * 本文の描画が「HTMLの文字列がどこにも現れない」形で通っているので、
 * コンテナの飾りのためにその線を跨がない ── 6個ぶんテンプレートが長くなるだけの代償で済む。
 */
import type { CalloutFace } from "./callout";

defineProps<{ face: CalloutFace }>();
</script>

<template>
  <span class="msg-callout-icon" aria-hidden="true">
    <!-- 補足: 丸の中の i -->
    <svg v-if="face === 'note'" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5">
      <circle cx="8" cy="8" r="6.4" />
      <path d="M8 7.1v4.2" stroke-linecap="round" />
      <path d="M8 4.6v.1" stroke-linecap="round" stroke-width="1.9" />
    </svg>
    <!-- 近道: 電球 -->
    <svg v-else-if="face === 'tip'" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5">
      <path
        d="M8 1.8a4.4 4.4 0 0 1 2.7 7.9c-.5.4-.8 1-.8 1.6H6.1c0-.6-.3-1.2-.8-1.6A4.4 4.4 0 0 1 8 1.8Z"
        stroke-linejoin="round"
      />
      <path d="M6.4 13.4h3.2" stroke-linecap="round" />
    </svg>
    <!-- 先に読む: 栞 -->
    <svg
      v-else-if="face === 'important'"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.5"
    >
      <path d="M4 1.9h8v12.2L8 11.2l-4 2.9z" stroke-linejoin="round" />
    </svg>
    <!-- 気をつける: 三角の中の ! -->
    <svg
      v-else-if="face === 'warning'"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.5"
    >
      <path d="M8 2.2 14.4 13.4H1.6z" stroke-linejoin="round" />
      <path d="M8 6.4v3.2" stroke-linecap="round" />
      <path d="M8 11.5v.1" stroke-linecap="round" stroke-width="1.9" />
    </svg>
    <!-- 戻せない: 八角形の中の ! -->
    <svg
      v-else-if="face === 'caution'"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.5"
    >
      <path d="M5.6 1.7h4.8l3.9 3.9v4.8l-3.9 3.9H5.6L1.7 10.4V5.6z" stroke-linejoin="round" />
      <path d="M8 4.8v3.4" stroke-linecap="round" />
      <path d="M8 10.7v.1" stroke-linecap="round" stroke-width="1.9" />
    </svg>
    <!-- 知らない種別: 四角の中の ?(色は当てない) -->
    <svg v-else viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5">
      <rect x="2" y="2" width="12" height="12" rx="2.4" />
      <path d="M6.3 6.2a1.75 1.75 0 1 1 1.9 2.5v1" stroke-linecap="round" stroke-linejoin="round" />
      <path d="M8.1 11.4v.1" stroke-linecap="round" stroke-width="1.9" />
    </svg>
  </span>
</template>
