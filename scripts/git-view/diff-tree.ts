type FileEntry = {
  path: string;
  status: "modified" | "renamed" | "added" | "deleted";
  additions?: number;
  deletions: number;
};

type Directory = {
  kind: "dir";
  index: number;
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
export function tree(files: FileEntry[]): DiffTreeNode[] {
  const roots: DiffTreeNode[] = [];
  const directories: Directory[] = [];
  files.forEach((file, index) => {
    const parts = file.path.split("/");
    const name = parts.pop()!;
    let nodes = roots;
    for (const part of parts) {
      let dir = nodes.at(-1);
      if (dir?.kind !== "dir" || dir.name !== part) {
        dir = { kind: "dir", name: part, index, children: [], fileCount: 0 };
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
    const child = dir.children[0];
    if (dir.children.length === 1 && child.kind === "dir") {
      dir.name += "/" + child.name;
      dir.children = child.children;
    }
  }
  return roots;
}
