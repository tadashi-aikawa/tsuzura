<script setup lang="ts">
// parliamentの `PinMark.vue` を写している。TSUZURA: バンドルのVueの読み込みが <script> の無い部品を断るため、空の節を置く
</script>

<template>
  <!-- 固定中の印。画鋲の頭と針。ブランチ一覧の名前の後ろに置く -->
  <svg class="pin-mark" width="12" height="12" viewBox="0 0 16 16" aria-hidden="true">
    <path d="M5.5 1.5h5l-.75 4.25L12.5 8.5v1h-9v-1l2.75-2.75z" fill="currentColor" />
    <path d="M8 9.5v5" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" fill="none" />
  </svg>
</template>
