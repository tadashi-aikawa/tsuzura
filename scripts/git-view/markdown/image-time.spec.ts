import { expect, test } from "vitest";
import { bindEmbedImages, type DiffFile } from "./diff-embed";
import { imagePlan, imageResolver } from "./image-source";
import { alignMarkdownBlocks } from "./markdown-diff";
import { inlineTokens, messageBlockEntries } from "./message-tokens";
import { alignMarkdownDiff } from "./render-diff";

/*
 * 画像の解決と結びの時間。**既定の `npm test` では走らせない**(`npm run test:time`)。
 *
 * 回帰テストの本体は、読んだ回数で確かめる(`image-source.spec.ts`・`diff-embed.spec.ts`)。
 * 時間の絶対値は機械の混み具合で揺れるので、ここは手元で桁を確かめるための計測(2段目のレビュー(3周目)の5)。
 */

const changed = (path: string): DiffFile => ({ path, oldPath: null, status: "modified" });

const blocksOf = (text: string) =>
  alignMarkdownBlocks(messageBlockEntries(text), messageBlockEntries(text)).blocks;

const embedOf = (markdown: string) => {
  const token = inlineTokens(markdown).find((t) => t.kind === "imageEmbed");
  if (!token || token.kind !== "imageEmbed") throw new Error(`画像にならない: ${markdown}`);
  return token;
};

test("同じ画像50,000件の解決", () => {
  const base = `tsuzura-git-image://d7-0-new/${"d/".repeat(450)}readme.md`;
  const text = Array.from({ length: 50_000 }, () => "![](../a.webp)").join("\n\n");
  const aligned = alignMarkdownDiff(text, text);
  if (aligned.limit !== undefined) throw new Error("上限に当たった");
  const started = performance.now();
  const resolve = imageResolver({ old: base, new: base }, aligned.bindings);
  imagePlan(aligned.blocks, resolve);
  const token = embedOf("![](../a.webp)");
  for (let i = 0; i < 50_000; i++) resolve(token, "new");
  expect(performance.now() - started).toBeLessThan(300);
});

test("埋め込み2,000件と変更ファイル20,000件の結び", () => {
  const files = Array.from({ length: 20_000 }, (_, i) => changed(`images/${i}/a${i}.webp`));
  const blocks = blocksOf(Array.from({ length: 2_000 }, (_, i) => `![[a${i * 7}.webp]]`).join("\n\n"));
  const started = performance.now();
  expect(bindEmbedImages(blocks, files).size).toBe(2_000);
  expect(performance.now() - started).toBeLessThan(1_000);
});

test("450段の下のノートで、別々の画像50,000件の結び", () => {
  const notePath = `${"d/".repeat(450)}note.md`;
  const blocks = blocksOf(Array.from({ length: 50_000 }, (_, i) => `![](../i${i}.webp)`).join("\n"));
  const files = [changed(`${"d/".repeat(449)}i7.webp`)];
  const started = performance.now();
  expect(bindEmbedImages(blocks, files, { notePath }).size).toBe(1);
  expect(performance.now() - started).toBeLessThan(400);
});

/* 2段目のレビュー(3周目)の2の再現の入力。直す前は4,000件・8,000件で約1.5秒 */
test("同じ公開パスの候補8,000件と、別々の base の埋め込み4,000件の結び", () => {
  const files = Array.from({ length: 8_000 }, (_, i) => changed(`p${i}/public/a.webp`));
  const blocks = blocksOf(Array.from({ length: 4_000 }, (_, i) => `![](/site${i}/a.webp)`).join("\n\n"));
  const started = performance.now();
  expect(bindEmbedImages(blocks, files, { repoRoot: "/Users/me/git/site", homeDir: "/Users/me" }).size).toBe(0);
  expect(performance.now() - started).toBeLessThan(400);
});
