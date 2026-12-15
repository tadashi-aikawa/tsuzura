<script setup lang="ts">
defineProps<{ ahead?: number | null; behind?: number | null; describe?: boolean }>();
</script>

<template>
  <span v-if="ahead" class="ahead" :aria-label="describe ? `先行 ${ahead}件` : undefined">↑{{ ahead }}</span>
  {{ ahead && behind ? ' ' : '' }}
  <span v-if="behind" class="behind" :aria-label="describe ? `遅れ ${behind}件` : undefined">↓{{ behind }}</span>
</template>

<style scoped>
.ahead { color: var(--tracking-ahead, var(--ahead)); }
.behind { color: var(--tracking-behind, var(--behind)); }
</style>
