export type GraphCommit = {
  hash: string;
  parents: string[];
  at: string;
  author: string;
  subject: string;
  /** TSUZURA: 作者の画像の番号。設定に当たる作者がいなければ無い。照らすのはSwift(`GitAuthorFaces`) */
  face?: number;
};

/** TSUZURA: 作者の画像。設定に作者が1件も無ければ列を出さない。`urls` は読めた画像だけで、キーは画像の番号 */
export type GraphFaces = { enabled: boolean; urls: Readonly<Record<string, string>> };

export type GraphRef = {
  ref: string;
  hash: string;
  upstream?: string;
  remote?: string;
  ahead?: number;
  behind?: number;
  /** ローカルブランチの先端が既定ブランチから辿れるか。分からなければ無い */
  merged?: boolean;
};

/** 同じリポジトリのworktree。Coreの `GitCommitGraph.Worktree`。並びは未コミット変更の行の順 */
export type GraphWorktree = {
  root: string;
  head?: string;
  branch?: string;
  primary: boolean;
  /** このGitビューの作業ツリー */
  current: boolean;
  /** 無いのは状態の取得失敗。行は出す */
  dirtyCount?: number;
};

export type CommitGraph = {
  hasRemote?: boolean;
  head?: string;
  branch?: string;
  defaultBranch?: string;
  dirtyCount?: number;
  /** 空か無ければ一覧を取れなかった。このGitビューの作業ツリーだけを `head` と `dirtyCount` で出す */
  worktrees?: GraphWorktree[];
  /** 消えたか、このリポジトリのものと照合できなかったworktreeのブランチ。取り込み済みに畳まないためだけに使う */
  unresolvedCheckoutRefs?: string[];
  commits: GraphCommit[];
  refs: GraphRef[];
  tags: GraphRef[];
  hasMore: boolean;
  unpushed: { name: string; kind: "tracked" | "noUpstream" | "detached"; commitIndices: number[] }[];
};

export type GraphLaneRow = {
  lane: number;
  /** この行のコミットが幹(既定ブランチかdevelop)の第1親の連なりに載る */
  trunk?: true;
  /**
   * `tint` はマージの第2親以降へ向かう線と、その親を待つためだけに開いたレーンを通る線の色を取るレーン。
   * 線は親の枝のものなので、親の丸が載るレーンを取る。親が取得範囲の外なら線の行き先のレーン
   * `mergeIn` はマージの行から第2親以降へ向かう線。画面は丸の横から水平に入れ、丸を指す矢じりを付ける
   * `trunk` は幹のコミットから第1親へ下りる線。画面は太く描く
   */
  edges: {
    from: number;
    to: number;
    parent: string;
    dashed: boolean;
    tint?: number;
    mergeIn?: true;
    trunk?: true;
  }[];
};

/** 線の色を決めるレーン。第2親以降へ向かう線は親の枝、それ以外は出どころの枝の線 */
export const graphEdgeLane = (edge: GraphLaneRow["edges"][number]) => edge.tint ?? edge.from;

/**
 * 線を幹の色で描くか。幹の線そのものと、親の丸が幹に載るマージの線が当たる。
 * 色はレーンではなく行で決める。developのレーンは幹から外れたあと別の枝が使う
 */
export const graphEdgeOnTrunk = (
  edge: GraphLaneRow["edges"][number],
  trunkCommits: ReadonlySet<string>,
) => !!edge.trunk || (edge.tint !== undefined && trunkCommits.has(edge.parent));

/**
 * 幹の色で描く親のコミット。幹の行と、幹の線が待つ親(取得範囲の外を含む)。
 * 範囲外の幹の親へ向かうマージの線も、行き先の幹の色にする
 */
export function graphTrunkCommits(
  commits: readonly Pick<GraphCommit, "hash">[],
  rows: readonly GraphLaneRow[],
  worktreeCount: number,
) {
  const trunk = new Set<string>();
  rows.forEach((row, i) => {
    const commit = commits[i - worktreeCount];
    if (row.trunk && commit) trunk.add(commit.hash);
    for (const edge of row.edges) if (edge.trunk) trunk.add(edge.parent);
  });
  return trunk;
}

/** 幹として左から2番目に置くブランチの候補。既定ブランチと同じ名前は除く */
const DEVELOP_BRANCHES = ["refs/heads/develop", "refs/heads/development"];

/**
 * worktreeの一覧。一覧を取れなかったときは、このGitビューの作業ツリーだけを返す。
 * TSUZURA: 並びはCoreが決めて送る(parliamentの `graphWorktreeRows` の並べ替え)。行の添字をSwiftの選択と1対1に保つため
 */
export function graphWorktrees(graph: Pick<CommitGraph, "worktrees" | "head" | "branch" | "dirtyCount">): GraphWorktree[] {
  if (graph.worktrees?.length) return graph.worktrees;
  return [{ root: "", head: graph.head, branch: graph.branch, primary: true, current: true, dirtyCount: graph.dirtyCount }];
}

/** 未コミット変更の行。変更の無いworktreeは出さない。件数を調べられなかったworktreeは出す */
export function graphWorktreeRows(graph: Pick<CommitGraph, "worktrees" | "head" | "branch" | "dirtyCount">) {
  return graphWorktrees(graph).filter((tree) => tree.dirtyCount !== 0);
}

/** 既定ブランチ・developを使っているworktreeの行の添字。レーンの予約に使う(parliamentの `graphDefaultWorktreeIndex`) */
export function graphDefaultWorktreeIndex(trees: readonly Pick<GraphWorktree, "branch">[], ref: string | null | undefined) {
  return ref ? trees.findIndex((tree) => tree.branch === ref) : -1;
}

/** worktreeのディレクトリ名。主の作業ツリーのような名前の無いものは、渡した名前 */
export const graphWorktreeName = (tree: Pick<GraphWorktree, "root">, fallback: string) =>
  tree.root.replace(/\/+$/, "").split("/").pop() || fallback;

export function graphDevelopBranch(graph: Pick<CommitGraph, "refs" | "defaultBranch">) {
  return (
    DEVELOP_BRANCHES.find(
      (ref) => ref !== graph.defaultBranch && graph.refs.some((r) => r.ref === ref),
    ) ?? null
  );
}

/** 子が親より先に並ぶ履歴。edges はこの行の中心から次の行の中心までを結ぶ。 */
export const commitGraphLanes = (
  commits: readonly Pick<GraphCommit, "hash" | "parents">[],
  worktreeHeads: readonly (string | null)[] = [],
  defaultTip: string | null = null,
  defaultWorktreeIndex = -1,
  developTip: string | null = null,
  developWorktreeIndex = -1,
): GraphLaneRow[] => {
  // merge は、マージの第2親を待つためだけに開いたレーン。trunk は幹の第1親を待つレーン
  type Target = { parent: string; dashed: boolean; merge?: true; trunk?: true };
  type Edge = GraphLaneRow["edges"][number];
  // 親の丸が載るレーンで色を決める線。親の行が決まってから最後にまとめて引く
  const tinted: Edge[] = [];
  const visible = new Set(commits.map((c) => c.hash));
  // 幹は左から順にレーンを予約する。firstParent は次に幹へ載るコミット、worktree はまだ置いていない未コミット変更の行
  type Trunk = { lane: number; firstParent: string | null; worktree: number };
  const trunks: Trunk[] = [];
  const mainline = new Set<string>();
  for (const [tip, worktree] of [
    [defaultTip, defaultWorktreeIndex],
    [developTip, developWorktreeIndex],
  ] as const) {
    if (!tip) continue;
    const inRange = visible.has(tip);
    const own = worktreeHeads[worktree] === tip ? worktree : -1;
    // 先に予約した幹の連なりに載る先端は、その幹と同じ線なので別のレーンを取らない
    if ((!inRange && own < 0) || mainline.has(tip)) continue;
    trunks.push({ lane: trunks.length, firstParent: inRange ? tip : null, worktree: own });
    let next: string | undefined = tip;
    for (const { hash, parents } of commits) {
      if (hash !== next) continue;
      mainline.add(hash);
      next = parents[0];
    }
  }
  const lanes: (Target | null)[] = Array.from({ length: Math.max(1, trunks.length) }, () => null);
  const rows: GraphLaneRow[] = [];
  const reserved = (col: number) =>
    trunks.some((t) => t.lane === col && (t.firstParent !== null || t.worktree >= 0));
  const freeLane = (start = 0) => {
    for (let col = start; col < lanes.length; col++) {
      if (!lanes[col] && !reserved(col)) return col;
    }
    return lanes.length;
  };
  const sideLane = (own: number) => {
    const free = freeLane();
    return free === own ? freeLane(own + 1) : free;
  };
  const passThrough = () => {
    const edges: Edge[] = [];
    lanes.forEach((target, col) => {
      if (!target) return;
      const edge: Edge = { from: col, to: col, parent: target.parent, dashed: target.dashed };
      if (target.trunk) edge.trunk = true;
      if (target.merge) tinted.push(edge);
      edges.push(edge);
    });
    return edges;
  };
  for (const [index, head] of worktreeHeads.entries()) {
    const own = trunks.find((t) => t.worktree === index);
    if (own) own.worktree = -1;
    const lane = own ? own.lane : freeLane();
    if (head) lanes[lane] = { parent: head, dashed: true };
    rows.push({ lane, edges: passThrough() });
  }
  for (const { hash, parents } of commits) {
    const incoming = lanes.findIndex((t) => t?.parent === hash && !t.dashed);
    const waiting = incoming < 0 ? lanes.findIndex((t) => t?.parent === hash) : incoming;
    const onTrunk = trunks.find((t) => t.firstParent === hash);
    // developが既定ブランチの連なりへ着いたら、そこから下は既定ブランチの幹だけが続く
    for (const t of trunks) if (t !== onTrunk && t.firstParent === hash) t.firstParent = null;
    const lane = onTrunk ? onTrunk.lane : waiting < 0 ? freeLane() : waiting;
    // この丸を待つ線は、途中で合流させず、この行でまとめて丸に着地させる。
    // 1つのコミットから分かれた枝が、そのコミットの行から一気に分かれて見える。
    if (waiting >= 0) {
      for (const edge of rows[rows.length - 1].edges) {
        if (edge.parent !== hash) continue;
        lanes[edge.to] = null;
        edge.to = lane;
      }
    }
    lanes[lane] = null;
    const edges = passThrough();
    for (const [index, parent] of [...new Set(parents)].entries()) {
      // 第1親は自分のレーンのまま親の行まで下ろす。第2親以降は、その親を既に待つ実線があれば
      // そこへすぐ入る。幹のコミットを作業ブランチへ取り込むマージは、右へ回らず左の幹から入る
      // 範囲外の第1親は着地する行が無い。レーンを増やし続けないよう、同じ親を待つ実線へ合流する
      const existing =
        index > 0
          ? lanes.findIndex((t) => t?.parent === parent && !t.dashed)
          : onTrunk || visible.has(parent)
            ? -1
            : lanes.findIndex((t, col) => !reserved(col) && t?.parent === parent && !t.dashed);
      // 第1親が合流して自分のレーンが空いても、第2親はそこを使わない。
      // 使うと真下へ下りる線になり、横から入る線と矢じりにならない
      const to = existing >= 0 ? existing : index === 0 ? lane : sideLane(lane);
      const trunkLine = onTrunk && index === 0;
      // 既に同じ親を待つレーンは、待ち始めた事情(第2親を待つためだけに開いたか)を保つ
      lanes[to] ??= {
        parent,
        dashed: false,
        ...(index > 0 && { merge: true as const }),
        ...(trunkLine && { trunk: true as const }),
      };
      const edge: Edge = { from: lane, to, parent, dashed: false };
      if (index > 0) edge.mergeIn = true;
      if (trunkLine) edge.trunk = true;
      if (index > 0) tinted.push(edge);
      edges.push(edge);
    }
    if (onTrunk) onTrunk.firstParent = parents[0] ?? null;
    rows.push(onTrunk ? { lane, trunk: true, edges } : { lane, edges });
  }
  const laneOf = new Map(commits.map((c, i) => [c.hash, rows[worktreeHeads.length + i].lane]));
  for (const edge of tinted) edge.tint = laneOf.get(edge.parent) ?? edge.to;
  return rows;
};
