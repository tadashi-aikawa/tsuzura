// parliamentの `packages/shared/src/commit-graph-focus.spec.ts` を写している。
import { expect, test } from "vitest";
import { commitGraphLanes } from "./commit-graph";
import { graphEdgesFrom, graphFocusView, visibleDescendants } from "./commit-graph-focus";

const row = (hash: string, ...parents: string[]) => ({ hash, parents });
// git-flowの履歴。developはM0から分かれ、feature/xはD1から、feature/yはD2から分かれた
const gitFlow = [
  row("X2", "X1"),
  row("D3", "D2"),
  row("Y1", "D2"),
  row("X1", "D1"),
  row("D2", "D1"),
  row("M1", "M0"),
  row("D1", "M0"),
  row("M0"),
];
const refs = [
  { ref: "refs/heads/feature/x", hash: "X2" },
  { ref: "refs/heads/develop", hash: "D3" },
  { ref: "refs/heads/feature/y", hash: "Y1" },
  { ref: "refs/heads/main", hash: "M1" },
];
const rows = commitGraphLanes(gitFlow, [], "M1", -1, "D3");
const trunks = ["refs/heads/main", "refs/heads/develop"];
// 濃く残す線を「行番号:出どころのレーン→行き先のレーン」で並べる
const litEdges = (edges: boolean[][]) =>
  edges.flatMap((flags, i) =>
    flags.flatMap((on, j) => (on ? [`${i}:${rows[i].edges[j].from}>${rows[i].edges[j].to}`] : [])),
  );

test("線の出どころは、行の丸から出た線ならそのコミット、通り抜ける線ならレーンを開いたコミット", () => {
  // X1の行: developの幹(D3から)、feature/yの着地(Y1から)、X1自身の線
  expect(graphEdgesFrom(gitFlow, rows, 0, new Set(["D3"]))[3]).toEqual([true, false, false]);
  expect(graphEdgesFrom(gitFlow, rows, 0, new Set(["Y1"]))[3]).toEqual([false, true, false]);
  expect(graphEdgesFrom(gitFlow, rows, 0, new Set(["X1"]))[3]).toEqual([false, false, true]);
  // M1の行: developの幹はD2から出ている(D3の線はD2の丸で終わる)
  expect(graphEdgesFrom(gitFlow, rows, 0, new Set(["D2"]))[5]).toEqual([true, false, false]);
});

test("根に着いて空いたレーンを別の先端が使うと、そこから先の出どころはその先端になる", () => {
  const commits = [row("M", "A", "B"), row("A"), row("X", "Y"), row("B"), row("Y")];
  const lanes = commitGraphLanes(commits);
  expect(graphEdgesFrom(commits, lanes, 0, new Set(["M"]))[2]).toEqual([true, false]);
  expect(graphEdgesFrom(commits, lanes, 0, new Set(["X"]))[2]).toEqual([false, true]);
});

test("未コミット変更の点線は、どのコミットからも出ていない", () => {
  const commits = [row("M", "R"), row("R")];
  const lanes = commitGraphLanes(commits, ["M"], "M", 0);
  expect(graphEdgesFrom(commits, lanes, 1, new Set(["M", "R"]))).toEqual([[false], [true], []]);
});

test("既に同じ親を待つレーンへ入った線は、そこから先、先に開いたコミットと一緒に通る", () => {
  // mainのMとfeatureのBが同じ親Pを持つ。BのPへの線はmainのレーンへ入る
  const commits = [row("M", "P"), row("B", "X", "P"), row("X", "R"), row("P", "R"), row("R")];
  const lanes = commitGraphLanes(commits, [], "M");
  const pass = (i: number) => lanes[i].edges.findIndex((e) => e.parent === "P" && e.from === 0);
  expect(graphEdgesFrom(commits, lanes, 0, new Set(["M"]))[2][pass(2)]).toBe(true);
  expect(graphEdgesFrom(commits, lanes, 0, new Set(["B"]))[2][pass(2)]).toBe(true);
  const refsBM = [
    { ref: "refs/heads/main", hash: "M" },
    { ref: "refs/heads/feature", hash: "B" },
  ];
  const focus = { kind: "branch", ref: "refs/heads/feature" } as const;
  const view = graphFocusView(commits, lanes, 0, focus, refsBM, ["refs/heads/main"]);
  // Bから第2親Pまでの線は、mainのレーンへ入ったあとも濃いまま
  expect(view?.edges[2][pass(2)]).toBe(true);
  // 合流前のmainのレーンは薄い
  expect(view?.edges[1][pass(1)]).toBe(false);
});

test("幹と同じ先端を指す別のrefは、幹の履歴を残さず先端だけを残す", () => {
  const commits = [row("M", "R"), row("R")];
  const lanes = commitGraphLanes(commits, [], "M");
  const sameTip = [
    { ref: "refs/heads/main", hash: "M" },
    { ref: "refs/heads/feature/new", hash: "M" },
  ];
  const focus = { kind: "branch", ref: "refs/heads/feature/new" } as const;
  const view = graphFocusView(commits, lanes, 0, focus, sameTip, ["refs/heads/main"]);
  expect([...(view?.commits ?? [])]).toEqual(["M"]);
  // 幹そのものを指せば、幹の履歴を残す
  const trunk = { kind: "branch", ref: "refs/heads/main" } as const;
  const own = graphFocusView(commits, lanes, 0, trunk, sameTip, ["refs/heads/main"]);
  expect([...(own?.commits ?? [])]).toEqual(["M", "R"]);
});

test("ブランチを指すと、幹から辿れないその枝のコミットと、分岐元への線だけを濃く残す", () => {
  const focus = { kind: "branch", ref: "refs/heads/feature/x" } as const;
  const view = graphFocusView(gitFlow, rows, 0, focus, refs, trunks);
  expect([...(view?.commits ?? [])]).toEqual(["X2", "X1"]);
  expect(litEdges(view?.edges ?? [])).toEqual([
    "0:2>2",
    "1:2>2",
    "2:2>2",
    "3:2>2",
    "4:2>2",
    "5:2>1",
  ]);
});

test("developを指すと、既定ブランチから辿れないdevelopのコミットを残す", () => {
  const focus = { kind: "branch", ref: "refs/heads/develop" } as const;
  const view = graphFocusView(gitFlow, rows, 0, focus, refs, trunks);
  expect([...(view?.commits ?? [])].sort()).toEqual(["D1", "D2", "D3"]);
  // D1から既定ブランチの丸へ着地する線も残す
  expect(litEdges(view?.edges ?? [])).toContain("6:1>0");
});

test("幹へ取り込み済みで枝だけのコミットが無いブランチは、先端だけを残す", () => {
  const merged = [...refs, { ref: "refs/heads/old", hash: "D1" }];
  const focus = { kind: "branch", ref: "refs/heads/old" } as const;
  const view = graphFocusView(gitFlow, rows, 0, focus, merged, trunks);
  expect([...(view?.commits ?? [])]).toEqual(["D1"]);
  expect(litEdges(view?.edges ?? [])).toEqual(["6:1>0"]);
});

test("コミットを指すと、そこから上へ辿れるコミットと、その間の線だけを残す", () => {
  const view = graphFocusView(gitFlow, rows, 0, { kind: "commit", hash: "D2" }, refs, trunks);
  expect([...(view?.commits ?? [])].sort()).toEqual(["D2", "D3", "Y1"]);
  expect(litEdges(view?.edges ?? [])).toEqual(["1:1>1", "2:1>1", "2:3>3", "3:1>1", "3:3>1"]);
});

test("範囲外・不明の対象は指していない扱い", () => {
  expect(graphFocusView(gitFlow, rows, 0, null, refs, trunks)).toBeNull();
  expect(graphFocusView(gitFlow, rows, 0, { kind: "commit", hash: "Z" }, refs, trunks)).toBeNull();
  const missing = { kind: "branch", ref: "refs/heads/none" } as const;
  expect(graphFocusView(gitFlow, rows, 0, missing, refs, trunks)).toBeNull();
});

test("上へ辿れるコミットは、子が親より先に並ぶ順の中で親から子へ広げる", () => {
  expect([...visibleDescendants(gitFlow, "D1")].sort()).toEqual([
    "D1",
    "D2",
    "D3",
    "X1",
    "X2",
    "Y1",
  ]);
  expect([...visibleDescendants(gitFlow, "Z")]).toEqual([]);
});
