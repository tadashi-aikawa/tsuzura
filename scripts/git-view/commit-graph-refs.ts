import type { CommitGraph, GraphRef } from "./commit-graph";

export const shortGraphRef = (ref: string) => ref.replace(/^refs\/(heads|remotes|tags)\//, "");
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
  const paired = new Set<string>();
  const priority = (ref: string) => {
    if (ref === graph.branch) return 0;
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
      checkedOut: ref === graph.branch,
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
  if (!graph.branch && graph.head) {
    add(graph.head, { ref: "HEAD", name: "HEAD", title: "detached HEAD", kind: "detached" });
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
