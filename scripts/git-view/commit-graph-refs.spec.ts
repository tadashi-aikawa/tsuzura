import { describe, expect, it } from "vitest";
import { graphWorktreeRows, type GraphRef, type GraphWorktree } from "./commit-graph";
import { filterGraphRefs, graphBranchList, graphBranchState, graphRefLabels } from "./commit-graph-refs";

const ref = (name: string, hash: string, rest: Partial<GraphRef> = {}): GraphRef => ({ ref: name, hash, ...rest });

describe("graphBranchList", () => {
  const refs = [
    ref("refs/heads/topic", "a", { merged: false }),
    ref("refs/heads/done", "b", { merged: true }),
    ref("refs/heads/main", "c", { merged: true, upstream: "refs/remotes/origin/main", ahead: 0, behind: 0 }),
    ref("refs/heads/work", "d", { merged: true }),
    ref("refs/heads/pushed", "e", { merged: true, upstream: "refs/remotes/origin/pushed", ahead: 1, behind: 0 }),
    ref("refs/remotes/origin/main", "c"),
    ref("refs/remotes/origin/pushed", "f"),
    ref("refs/remotes/origin/HEAD", "c"),
    ref("refs/remotes/origin/other", "g"),
  ];
  const list = graphBranchList({ refs, branch: "refs/heads/work", defaultBranch: "refs/heads/main" });

  it("今のブランチ、既定ブランチ、ほかの順に並べ、同じ順位ではrefsの順を保つ", () => {
    expect(list.local.map(r => r.ref)).toEqual(["refs/heads/work", "refs/heads/main", "refs/heads/topic", "refs/heads/pushed"]);
  });

  it("既定ブランチから辿れて追跡先と同じか追跡先の無いブランチだけを取り込み済みに分ける", () => {
    // 今のブランチと既定ブランチは取り込み済みでも分けない。先行しているブランチも分けない
    expect(list.merged.map(r => r.ref)).toEqual(["refs/heads/done"]);
  });

  it("どのローカルの追跡先でもないリモートだけをリモートのみに出し、HEADは省く", () => {
    expect(list.remote.map(r => r.ref)).toEqual(["refs/remotes/origin/other"]);
  });

  it("状態の欄の字はparliamentと同じ", () => {
    const byRef = new Map(list.local.map(r => [r.ref, r.status]));
    expect(byRef.get("refs/heads/main")).toEqual({ label: "最新" });
    expect(byRef.get("refs/heads/pushed")).toEqual({ ahead: 1 });
    expect(byRef.get("refs/heads/topic")).toEqual({});
  });
});

describe("worktree", () => {
  const tree = (root: string, rest: Partial<GraphWorktree> = {}): GraphWorktree =>
    ({ root, primary: false, current: false, ...rest });
  const refs = [
    ref("refs/heads/old", "a", { merged: true }),
    ref("refs/heads/side", "b", { merged: true }),
    ref("refs/heads/main", "c", { merged: true }),
    ref("refs/heads/work", "d", { merged: false }),
  ];
  const worktrees = [
    tree("/repo", { primary: true, branch: "refs/heads/main", head: "c", dirtyCount: 0 }),
    tree("/repo-work", { current: true, branch: "refs/heads/work", head: "d", dirtyCount: 2 }),
    tree("/repo-side", { branch: "refs/heads/side", head: "b", dirtyCount: 1 }),
    tree("/repo-try", { head: "a" }),
  ];
  const graph = { refs, tags: [], branch: "refs/heads/work", defaultBranch: "refs/heads/main", worktrees,
    commits: [], hasMore: false, unpushed: [] };

  it("Gitビューのブランチ、既定ブランチ、ほかのworktreeのブランチ、ほかの順に並べる", () => {
    expect(graphBranchList(graph).local.map(r => r.ref))
      .toEqual(["refs/heads/work", "refs/heads/main", "refs/heads/side"]);
  });

  it("ほかのworktreeで使っているブランチは取り込み済みに畳まない", () => {
    expect(graphBranchList(graph).merged.map(r => r.ref)).toEqual(["refs/heads/old"]);
    expect(graphBranchList(graph).local.find(r => r.ref === "refs/heads/side")?.worktrees.map(t => t.root))
      .toEqual(["/repo-side"]);
  });

  it("どれかのworktreeで使っているブランチを塗り、detached HEADのworktreeにHEADを付ける", () => {
    const labels = graphRefLabels(graph);
    expect(labels.get("b")?.map(l => [l.name, l.checkedOut])).toEqual([["side", true]]);
    expect(labels.get("a")?.map(l => [l.name, l.checkedOut ?? false, l.title]))
      .toEqual([["old", false, "old"], ["HEAD", false, "detached HEAD\n/repo-try"]]);
  });

  it("チェックアウトの表記違いと、照合できなかったworktreeのブランチも畳まない", () => {
    const list = graphBranchList({
      ...graph,
      worktrees: [tree("/repo", { primary: true, current: true, branch: "refs/heads/Old", head: "a" })],
      branch: "refs/heads/Old",
      unresolvedCheckoutRefs: ["refs/heads/side"],
    });
    expect(list.merged.map(r => r.ref)).toEqual([]);
  });

  it("変更の無いworktreeの行は出さず、件数を調べられなかったworktreeは出す", () => {
    expect(graphWorktreeRows(graph).map(t => t.root)).toEqual(["/repo-work", "/repo-side", "/repo-try"]);
  });

  it("一覧を取れなかったときは、このGitビューの作業ツリーだけを出す", () => {
    expect(graphWorktreeRows({ head: "d", branch: "refs/heads/work", dirtyCount: 3 }))
      .toEqual([{ root: "", head: "d", branch: "refs/heads/work", primary: true, current: true, dirtyCount: 3 }]);
    expect(graphWorktreeRows({ head: "d", dirtyCount: 0, worktrees: [] })).toEqual([]);
  });
});

describe("graphBranchState", () => {
  const names = new Set(["refs/remotes/origin/a"]);
  it.each([
    [{}, "noUpstream"],
    [{ upstream: "refs/remotes/origin/gone" }, "gone"],
    [{ upstream: "refs/remotes/origin/a" }, "unknown"],
    [{ upstream: "refs/remotes/origin/a", ahead: 0, behind: 0 }, "upToDate"],
    [{ upstream: "refs/remotes/origin/a", ahead: 2, behind: 0 }, "ahead"],
    [{ upstream: "refs/remotes/origin/a", ahead: 0, behind: 3 }, "behind"],
    [{ upstream: "refs/remotes/origin/a", ahead: 1, behind: 1 }, "diverged"],
  ] as const)("%o は %s", (rest, state) => {
    expect(graphBranchState(ref("refs/heads/x", "1", rest), names)).toBe(state);
  });
});

describe("filterGraphRefs", () => {
  const rows = [ref("refs/heads/feature/Login", "1"), ref("refs/tags/v1.0", "2"), ref("refs/heads/ΣΊΣΥΦΟΣ", "3")];
  it("短い名前を、空白で割った語のすべてで大文字小文字を区別せずに照らす", () => {
    expect(filterGraphRefs(rows, "  login  FEAT ").map(r => r.ref)).toEqual(["refs/heads/feature/Login"]);
    // ref名の接頭辞は照らさない
    expect(filterGraphRefs(rows, "heads")).toEqual([]);
  });
  it("語末のΣも語の途中のσと同じ字として照らす", () => {
    expect(filterGraphRefs(rows, "σίσυφοσ").map(r => r.ref)).toEqual(["refs/heads/ΣΊΣΥΦΟΣ"]);
  });
  it("語が無ければそのまま返す", () => {
    expect(filterGraphRefs(rows, "   ")).toEqual(rows);
  });
});
