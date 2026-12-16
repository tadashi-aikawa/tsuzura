// parliamentの `packages/shared/src/commit-graph-focus.ts` を写している。TSUZURAで変えた所には `TSUZURA:` のコメントを付ける。
import type { GraphCommit, GraphLaneRow } from "./commit-graph";

type CommitParents = Pick<GraphCommit, "hash" | "parents">;

/**
 * 表示中のコミットのうち、tipから辿れるもの(tip自身を含む)。parliamentの `commit-graph.ts` の `visibleAncestors`。
 * TSUZURA: 範囲を比べる計算はCore(`GitCommitGraph.visibleAncestors`)にあるので、ここに置く
 */
export function visibleAncestors(commits: readonly CommitParents[], tip: string) {
  const pending = new Set([tip]);
  const visible = new Set<string>();
  for (const { hash, parents } of commits) {
    if (!pending.delete(hash)) continue;
    visible.add(hash);
    for (const parent of parents) pending.add(parent);
  }
  return visible;
}

/**
 * 履歴で指しているもの。ブランチは先端のref、コミットはhash。
 * ブランチは指した枝だけのコミットを、コミットはそこから上へ辿れるコミットを濃く残す
 */
export type GraphFocus = { kind: "branch"; ref: string } | { kind: "commit"; hash: string };

/** 濃く残す行と線。`edges` は `commitGraphLanes` の行と同じ並びで、各行の線ごとに濃く残すか */
export type GraphFocusView = { commits: ReadonlySet<string>; edges: boolean[][] };

/**
 * 各行の線が、`lit` のコミットから出た線を含むか。未コミット変更の点線は含まない。
 * 線はレーンの単位で、マージで空いたレーンは別の枝が使い回すので、レーン番号では枝を決められない。
 * 行の丸から出た線(`from` が行のレーン)はそのコミット、通り抜ける線はそのレーンを開いたコミットから出ている。
 * 既に同じ親を待つレーンへ入った線は、そこから先、先に開いたコミットと一緒にそのレーンを通る。
 * 出どころの一覧は持たず、レーンごとに「含むか」だけを持つ。合流の多い履歴でも線の数に比例する
 */
export function graphEdgesFrom(
  commits: readonly CommitParents[],
  rows: readonly GraphLaneRow[],
  worktreeCount: number,
  lit: ReadonlySet<string>,
) {
  const owned: boolean[] = [];
  return rows.map((row, index) => {
    const commit = index < worktreeCount ? undefined : commits[index - worktreeCount]?.hash;
    const own = commit !== undefined && lit.has(commit);
    const flags = row.edges.map((edge) => (edge.from === row.lane ? own : !!owned[edge.from]));
    // 次の行の丸へ着地する線は、着地先の丸が自分の線で上書きするので数えない
    const passing = new Set(
      row.edges.filter((e) => e.from !== row.lane && e.from === e.to).map((e) => e.to),
    );
    for (const edge of row.edges) {
      if (edge.from !== row.lane) continue;
      owned[edge.to] = passing.has(edge.to) ? !!owned[edge.to] || own : own;
    }
    return flags;
  });
}

/** 表示中のコミットのうち、hashから上へ辿れるもの(hash自身を含む) */
export function visibleDescendants(commits: readonly CommitParents[], hash: string) {
  const found = new Set<string>();
  const start = commits.findIndex((c) => c.hash === hash);
  if (start < 0) return found;
  found.add(hash);
  for (let i = start - 1; i >= 0; i--) {
    if (commits[i].parents.some((p) => found.has(p))) found.add(commits[i].hash);
  }
  return found;
}

/**
 * 指したものに関わる行と線を求める。指していなければnull。
 * - ブランチ: 先端から辿れて、ほかの幹(既定ブランチ・develop)の先端からは辿れないコミット。
 *   幹へ取り込み済みで残らなければ先端だけ。線はそのコミットから出た線(分岐元への線を含む)
 *   幹と同じ先端を指す別のref(切った直後のブランチ・タグ・リモート追跡ref)も、幹の履歴は残さず先端だけになる
 * - コミット: そこから上へ辿れるコミット。線は、その中のコミットどうしを結ぶ線
 */
export function graphFocusView(
  commits: readonly CommitParents[],
  rows: readonly GraphLaneRow[],
  worktreeCount: number,
  focus: GraphFocus | null,
  refs: readonly { ref: string; hash: string }[],
  trunkRefs: readonly (string | null)[],
): GraphFocusView | null {
  if (!focus) return null;
  const visible = new Set(commits.map((c) => c.hash));
  const tipOf = (ref: string | null) => refs.find((r) => r.ref === ref)?.hash;
  let lit: Set<string>;
  if (focus.kind === "branch") {
    const tip = tipOf(focus.ref);
    if (!tip || !visible.has(tip)) return null;
    lit = visibleAncestors(commits, tip);
    for (const ref of trunkRefs) {
      const trunk = ref === focus.ref ? undefined : tipOf(ref);
      if (!trunk) continue;
      for (const hash of visibleAncestors(commits, trunk)) lit.delete(hash);
    }
    if (!lit.size) lit.add(tip);
    return { commits: lit, edges: graphEdgesFrom(commits, rows, worktreeCount, lit) };
  }
  if (!visible.has(focus.hash)) return null;
  lit = visibleDescendants(commits, focus.hash);
  // コミットのときは、残すコミットどうしを結ぶ線だけ。外の親へ向かう線は薄くする
  const from = graphEdgesFrom(commits, rows, worktreeCount, lit);
  return {
    commits: lit,
    edges: rows.map((row, i) => row.edges.map((edge, j) => from[i][j] && lit.has(edge.parent))),
  };
}
