type FileEntry = {
  stage?: "staged" | "partial" | "unstaged";
  workingCopy?: boolean;
  path: string;
  status: "modified" | "renamed" | "added" | "deleted";
  additions?: number;
  deletions: number;
};

type Directory = {
  kind: "dir";
  index: number;
  depth: number;
  name: string;
  children: DiffTreeNode[];
  fileCount: number;
};
export type DiffTreeNode = Directory | {
  kind: "file";
  index: number;
  name: string;
  path: string;
  file: FileEntry;
};

// Core が各階層をフォルダ優先で整列済み。同名に見えるファイルも添字ごとに残す。
export function tree(files: FileEntry[], selected?: { first: number; depth: number } | null): DiffTreeNode[] {
  const roots: DiffTreeNode[] = [];
  const directories: Directory[] = [];
  files.forEach((file, index) => {
    const parts = file.path.split("/");
    const name = parts.pop()!;
    let nodes = roots;
    for (const [i, part] of parts.entries()) {
      let dir = nodes.at(-1);
      if (dir?.kind !== "dir" || dir.name !== part) {
        dir = { kind: "dir", name: part, index, depth: i + 1, children: [], fileCount: 0 };
        nodes.push(dir);
        directories.push(dir);
      }
      dir.fileCount++;
      nodes = dir.children;
    }
    nodes.push({ kind: "file", name, index, path: file.path, file });
  });
  // 分岐のないフォルダは a/b/c の1行にまとめる。
  for (const dir of directories.reverse()) {
    // 更新で分岐が消えても、選択中のフォルダを子の行にまとめると操作対象が見えなくなる。
    if (selected?.first === dir.index && selected.depth === dir.depth) continue;
    const child = dir.children[0];
    if (dir.children.length === 1 && child.kind === "dir") {
      dir.name += "/" + child.name;
      dir.depth = child.depth;
      dir.children = child.children;
    }
  }
  return roots;
}

// 閉じたフォルダも含め、配下がすべて同じ状態のときだけその印を使う。
export function folderStages(nodes: DiffTreeNode[]) {
  type Stage = NonNullable<FileEntry["stage"]>;
  const result = new Map<DiffTreeNode, Stage>();
  function visit(rows: DiffTreeNode[]): Stage | undefined {
    let stage: Stage | undefined;
    for (const node of rows) {
      const child = node.kind === "dir" ? visit(node.children) : node.file.stage;
      if (!child) continue;
      if (node.kind === "dir") result.set(node, child);
      stage = stage && stage !== child ? "partial" : child;
    }
    return stage;
  }
  visit(nodes);
  return result;
}

// 相対パスの一致を表示中の名前ごとに切り分ける。親フォルダの同じ位置は子の数だけ重ねない。
export function treeMatches(nodes: DiffTreeNode[], matches: Record<string, number[]>) {
  const result = new Map<DiffTreeNode, number[]>();
  if (!Object.keys(matches).length) return result;
  function visit(rows: DiffTreeNode[], start: number) {
    for (const node of rows) {
      const end = start + node.name.length;
      const count = node.kind === "dir" ? node.fileCount : 1;
      for (let i = node.index; i < node.index + count; i++) {
        const offsets = matches[i];
        if (!offsets) continue;
        const local: number[] = [];
        for (let j = 0; j < offsets.length && offsets[j] < end; j += 2) {
          if (offsets[j + 1] > start) {
            local.push(Math.max(start, offsets[j]) - start, Math.min(end, offsets[j + 1]) - start);
          }
        }
        // フォルダ内で完結する一致は全パスで共通。子にまたがる最後の一致は最も長いものを残す。
        if (!local.length) continue;
        const previous = result.get(node);
        if (!previous || local.length > previous.length ||
            (local.length === previous.length && local.at(-2)! < previous.at(-2)!)) {
          result.set(node, local);
        }
      }
      if (node.kind === "dir") visit(node.children, end + 1);
    }
  }
  visit(nodes, 0);
  return result;
}
