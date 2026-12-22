import { expect, test } from "vitest";
import { folderStages, tree, treeMatches } from "./diff-tree";

test("閉じた子の変更も親フォルダのステージの印に含める", () => {
  const files = ["src/sub/a", "src/b", "src2/c"].map((path, i) =>
    ({ path, status: "modified" as const, deletions: 0, stage: i === 0 ? "unstaged" as const : "staged" as const }));
  const nodes = tree(files);
  expect(folderStages(nodes).get(nodes[0])).toBe("partial");
  expect(folderStages(nodes).get(nodes[1])).toBe("staged");
  files[0].stage = "staged";
  expect(folderStages(nodes).get(nodes[0])).toBe("staged");
});

test("子によって一致の始まりが違っても、共通のフォルダ名で一致した部分をすべて強調する", () => {
  const nodes = tree(["a/b/a/b/a/b/c", "a/b/a/b/c"].map(path => ({ path, status: "added", deletions: 0 })));
  const matches = treeMatches(nodes, { 0: [4, 13], 1: [0, 9] });
  expect(nodes[0].name).toBe("a/b/a/b");
  expect(matches.get(nodes[0])).toEqual([0, 7]);
  expect(treeMatches(nodes, { 0: [4, 13] }).get(nodes[0])).toEqual([4, 7]);
});
