import { h } from "vue";

// Coreが返すUTF-16の開始位置・終了位置の組で、表示名の一致部分だけを強調する。
export function MatchedName({ name, offsets }: { name: string; offsets?: number[] }) {
  if (!offsets) return h("span", name);
  const parts = [];
  let from = 0;
  for (let i = 0; i < offsets.length; i += 2) {
    parts.push(name.slice(from, offsets[i]), h("mark", name.slice(offsets[i], offsets[i + 1])));
    from = offsets[i + 1];
  }
  parts.push(name.slice(from));
  return h("span", parts);
}
