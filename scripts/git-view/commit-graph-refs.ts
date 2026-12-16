import { graphWorktrees, type CommitGraph, type GraphRef, type GraphWorktree } from "./commit-graph";

export const shortGraphRef = (ref: string) => ref.replace(/^refs\/(heads|remotes|tags)\//, "");

/**
 * チェックアウトしたブランチの照合の鍵。大文字小文字とNFC・NFDを区別しないファイルシステムでは、
 * worktreeのHEADに書かれた名前とrefの名前の表記がずれうる(parliamentの `checkoutRefKey`)
 */
export const checkoutRefKey = (ref: string) =>
  ref.normalize("NFD").toLowerCase().toUpperCase().normalize("NFD");
type TrackingCounts = Pick<GraphRef, "ahead" | "behind">;

export type GraphRefLabel = {
  ref: string;
  name: string;
  title: string;
  kind: "local" | "remote" | "tag" | "detached";
  primary?: boolean;
  checkedOut?: boolean;
  /** 同じhashの追跡先を1ラベルにまとめたときの追跡先。`ref` は完全なref名(指したときの対象) */
  upstream?: { name: string; fullName: string; ref: string };
  count?: TrackingCounts;
};

export function graphRefLabels(
  graph: CommitGraph,
) {
  const labels = new Map<string, GraphRefLabel[]>();
  const refs = new Map(graph.refs.map(({ ref, hash }) => [ref, hash]));
  const trees = graphWorktrees(graph);
  // どれかのworktreeで使っているブランチ。塗ったラベルにし、先に並べる(parliamentと同じ)
  const checkedOut = new Set(trees.map((tree) => tree.branch));
  const paired = new Set<string>();
  const priority = (ref: string) => {
    if (checkedOut.has(ref)) return ref === graph.defaultBranch ? 0 : 1;
    return ref === graph.defaultBranch ? 2 : 3;
  };
  const add = (hash: string, label: GraphRefLabel) => {
    const row = labels.get(hash) ?? [];
    row.push(label);
    labels.set(hash, row);
  };
  const local = graph.refs
    .filter(({ ref }) => ref.startsWith("refs/heads/"))
    .sort((a, b) => priority(a.ref) - priority(b.ref));
  for (const branch of local) {
    const { ref, hash } = branch;
    const name = shortGraphRef(ref);
    const label: GraphRefLabel = {
      ref, name, title: name, kind: "local",
      primary: ref === graph.defaultBranch,
      checkedOut: checkedOut.has(ref),
    };
    const upstream = branch.upstream;
    if (upstream && refs.has(upstream)) {
      if (isRemoteRef(upstream) && refs.get(upstream) === hash) {
        const fullName = shortGraphRef(upstream);
        const remote = branch.remote;
        label.upstream = {
          name: remote && fullName === `${remote}/${name}` ? remote : fullName,
          fullName,
          ref: upstream,
        };
        paired.add(upstream);
      } else {
        const { ahead, behind } = branch;
        if (ahead || behind) {
          label.count = { ahead, behind };
          const counts = [ahead ? `↑${ahead}` : "", behind ? `↓${behind}` : ""]
            .filter(Boolean)
            .join(" ");
          label.title += ` · ${shortGraphRef(upstream)} ${counts}`;
        }
      }
    }
    add(hash, label);
  }
  // worktreeのdetached HEAD。同じコミットを指すworktreeは1つのラベルにまとめ、ツールチップにルートを並べる
  const detached = new Map<string, string[]>();
  for (const { branch, head, root } of trees) {
    if (branch || !head) continue;
    detached.set(head, [...(detached.get(head) ?? []), root].filter(Boolean));
  }
  for (const [hash, roots] of detached) {
    add(hash, { ref: "HEAD", name: "HEAD", title: ["detached HEAD", ...roots].join("\n"), kind: "detached" });
  }
  for (const { ref, hash } of graph.refs) {
    if (!isRemoteRef(ref) || paired.has(ref)) continue;
    const name = shortGraphRef(ref);
    add(hash, { ref, name, title: name, kind: "remote" });
  }
  for (const { ref, hash } of graph.tags) {
    const name = shortGraphRef(ref);
    add(hash, { ref, name, title: `tag: ${name}`, kind: "tag" });
  }
  return labels;
}

function isRemoteRef(ref: string) {
  return ref.startsWith("refs/remotes/") && !/^refs\/remotes\/.+\/HEAD$/.test(ref);
}

// 語末のΣは小文字化でςになり、語の途中のσと食い違う。同じ字として比べる
const foldRefName = (text: string) => text.toLowerCase().replaceAll("ς", "σ");

/**
 * ブランチ・タグの一覧の絞り込み。parliamentの `filterGraphRefs` を写している。
 * 一覧に出している短い名前だけを見る。空白で割った語をすべて含む行を、大文字小文字を区別せずに残す。
 */
export function filterGraphRefs<T extends { ref: string }>(rows: readonly T[], query: string): T[] {
  const terms: string[] = [];
  for (const word of foldRefName(query).trim().split(/\s+/)) {
    if (word && !terms.includes(word)) terms.push(word);
  }
  if (!terms.length) return [...rows];
  return rows.filter((row) => {
    const name = foldRefName(shortGraphRef(row.ref));
    return terms.every((term) => name.includes(term));
  });
}

/**
 * 追跡先との関係。parliamentの `pushState` のうち、TSUZURAで判じられるものだけ。
 * TSUZURAはpushしないので、先行しているブランチは `ahead` と呼ぶ(parliamentの `ready`)。
 */
export type GraphBranchState = "noUpstream" | "gone" | "upToDate" | "ahead" | "behind" | "diverged" | "unknown";

export function graphBranchState(branch: GraphRef, refs: ReadonlySet<string>): GraphBranchState {
  if (!branch.upstream) return "noUpstream";
  // 追跡先のrefは件数の上限でも落とさない(`GitViewRead.branches`)ので、無ければ消えている
  if (!refs.has(branch.upstream)) return "gone";
  const { ahead, behind } = branch;
  if (ahead == null || behind == null) return "unknown";
  if (ahead && behind) return "diverged";
  if (ahead) return "ahead";
  return behind ? "behind" : "upToDate";
}

export const GRAPH_UPSTREAM_GONE_LABEL = "追跡先消失";

/** 一覧の行の右に出す状態。parliamentの `branchStatus` と同じ字 */
export function graphBranchStatus(branch: GraphRef, state: GraphBranchState, merged: boolean): Partial<TrackingCounts> & { label?: string } {
  switch (state) {
    case "gone":
      return { label: GRAPH_UPSTREAM_GONE_LABEL };
    case "upToDate":
      return merged ? {} : { label: "最新" };
    case "behind":
      return { behind: branch.behind };
    case "diverged":
      return { label: "分岐", ahead: branch.ahead, behind: branch.behind };
    case "ahead":
      return { ahead: branch.ahead };
    default:
      return {};
  }
}

export type GraphBranchRow = {
  ref: string;
  hash: string;
  branch: GraphRef;
  /** このブランチを使っているworktree */
  worktrees: GraphWorktree[];
  status: ReturnType<typeof graphBranchStatus>;
  merged: boolean;
};

/**
 * ブランチとタグの一覧の「ブランチ」。parliamentの `graphBranchList` を写している。
 * - ローカルは今のブランチ、既定ブランチ、ほかのworktreeのブランチ、ほかの順。同じ順位ではrefsの先端日時の降順を保つ
 *   TSUZURA: parliamentは主のworktreeのブランチを先頭にする。TSUZURAはGitビューを開いた作業ツリーのブランチを先頭にする
 * - 既定ブランチから辿れて、追跡先と同じか追跡先の無いブランチは「取り込み済み」に分ける。
 *   既定ブランチと、どれかのworktreeで使っているブランチは分けない
 * - リモートのみは、どのローカルブランチの追跡先でもないリモート追跡ref
 */
export function graphBranchList(
  graph: Pick<CommitGraph, "refs" | "branch" | "defaultBranch" | "worktrees" | "unresolvedCheckoutRefs" | "head" | "dirtyCount">,
) {
  const names = new Set(graph.refs.map((r) => r.ref));
  const upstreams = new Set(graph.refs.map((r) => r.upstream));
  const trees = new Map<string, GraphWorktree[]>();
  // 畳まない判定は表記の違いを丸めて照らし、照合できなかったworktreeのブランチも含める(parliamentと同じ)
  const checkedOut = new Set(graph.unresolvedCheckoutRefs?.map(checkoutRefKey));
  for (const tree of graphWorktrees(graph)) {
    if (!tree.branch) continue;
    checkedOut.add(checkoutRefKey(tree.branch));
    trees.set(tree.branch, [...(trees.get(tree.branch) ?? []), tree]);
  }
  const rank = (ref: string) =>
    ref === graph.branch ? 0 : ref === graph.defaultBranch ? 1 : trees.has(ref) ? 2 : 3;
  const local: GraphBranchRow[] = graph.refs
    .filter((r) => r.ref.startsWith("refs/heads/"))
    .map((branch) => {
      const state = graphBranchState(branch, names);
      const merged = branch.ref !== graph.defaultBranch && !checkedOut.has(checkoutRefKey(branch.ref)) && branch.merged === true &&
        (state === "upToDate" || state === "noUpstream");
      return {
        ref: branch.ref, hash: branch.hash, branch, worktrees: trees.get(branch.ref) ?? [],
        status: graphBranchStatus(branch, state, merged), merged,
      };
    })
    .sort((a, b) => rank(a.ref) - rank(b.ref));
  const remote = graph.refs.filter((r) => isRemoteRef(r.ref) && !upstreams.has(r.ref));
  return { local: local.filter((r) => !r.merged), merged: local.filter((r) => r.merged), remote };
}
