/** ファイル名の完全一致。拡張子より先に引く */
const BY_NAME: Record<string, string> = {
  "package.json": "nodejs",
  "package-lock.json": "nodejs",
  "tsconfig.json": "tsconfig",
  "vite.config.ts": "vite",
  "biome.json": "biome",
  "bun.lock": "bun",
  "bun.lockb": "bun",
  "bunfig.toml": "bun",
  "readme.md": "readme",
  "changelog.md": "changelog",
  "agents.md": "agent",
  license: "license",
  dockerfile: "docker",
  makefile: "makefile",
  justfile: "just",
  ".gitignore": "git",
  ".editorconfig": "editorconfig",
};

/** 拡張子(先頭の `.` を除く)。`spec.ts` のような複合の拡張子も同じ表に置く */
const BY_EXTENSION: Record<string, string> = {
  ts: "typescript",
  "d.ts": "typescript-def",
  "spec.ts": "test-ts",
  "test.ts": "test-ts",
  tsx: "react_ts",
  js: "javascript",
  mjs: "javascript",
  cjs: "javascript",
  jsx: "react",
  vue: "vue",
  md: "markdown",
  json: "json",
  jsonc: "json",
  yaml: "yaml",
  yml: "yaml",
  toml: "toml",
  xml: "xml",
  plist: "xml",
  html: "html",
  css: "css",
  scss: "sass",
  svg: "svg",
  png: "image",
  jpg: "image",
  jpeg: "image",
  gif: "image",
  webp: "image",
  avif: "image",
  ico: "image",
  mp4: "video",
  mov: "video",
  webm: "video",
  mp3: "audio",
  wav: "audio",
  pdf: "pdf",
  csv: "table",
  tsv: "table",
  sql: "database",
  zip: "zip",
  gz: "zip",
  ttf: "font",
  woff2: "font",
  sh: "console",
  bash: "console",
  zsh: "console",
  fish: "console",
  py: "python",
  rs: "rust",
  go: "go",
  swift: "swift",
  lua: "lua",
  rb: "ruby",
  java: "java",
  c: "c",
  h: "h",
  cpp: "cpp",
  lock: "lock",
  diff: "diff",
  patch: "git",
  ini: "settings",
  conf: "settings",
  log: "log",
  txt: "document",
  applescript: "applescript",
  nix: "nix",
  gd: "godot",
  tscn: "godot-assets",
};

/** 表に当たらないときのアイコン */
export const FALLBACK_FILE_ICON = "file";

const lookup = (table: Record<string, string>, key: string): string | undefined =>
  Object.hasOwn(table, key) ? table[key] : undefined;

/** パス(`a/b/c.ts`)からアイコンの名前を引く */
export const fileIconName = (path: string): string => {
  const base = (path.split("/").pop() ?? "").toLowerCase();
  const byName = lookup(BY_NAME, base);
  if (byName) return byName;
  /* 先頭の `.` は拡張子の区切りではない(`.zshrc` に拡張子は無い) */
  const parts = base.replace(/^\.+/, "").split(".");
  for (let i = 1; i < parts.length; i++) {
    const hit = lookup(BY_EXTENSION, parts.slice(i).join("."));
    if (hit) return hit;
  }
  return FALLBACK_FILE_ICON;
};
