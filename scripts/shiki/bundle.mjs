import { readFile, readdir, writeFile } from "node:fs/promises";
import { build } from "esbuild";
import { gzipSync, strToU8 } from "fflate";
import { grammars as grammarSources } from "tm-grammars";
import { themes as themeSources } from "tm-themes";

process.chdir(import.meta.dirname);
const resources = "../../Resources";
const languages = [
    "c", "cpp", "css", "dart", "diff", "docker", "dotenv", "go", "graphql", "hcl", "html",
    "ini", "java", "javascript", "json", "jsonc", "jsonl", "jsx", "just", "kotlin", "lua", "make",
    "markdown", "mdx", "objective-c", "objective-cpp", "perl", "properties", "proto", "python", "ruby",
    "rust", "scss", "shellscript", "sql", "svelte", "swift", "terraform", "toml", "ts", "tsx",
    "vue", "xml", "yaml",
];
const grammars = new Map();
const languageDependencies = {};
for (const lang of languages) {
    // 各モジュールは埋め込みに必要な文法も順にエクスポートする。
    // C++内のGLSLは上流NOTICEにライセンスがなく、対応言語にも含めていない。
    const definitions = (await import("@shikijs/langs/" + lang)).default.filter(grammar => grammar.name !== "glsl");
    const language = definitions.at(-1);
    const names = [...new Set(definitions.map(grammar => grammar.name))];
    for (const alias of [lang, language.name, ...(language.aliases ?? [])]) languageDependencies[alias] = names;
    for (const grammar of definitions) {
        grammars.set(grammar.name, {
            ...grammar, embeddedLangs: grammar.embeddedLangs?.filter(name => name !== "glsl"),
        });
    }
}
const upstreamGrammars = [...grammars.keys()];
// Shikiに専用の文法がないGitの設定ファイル。共通のパスパターンと形式別の記号を扱う。
const pathPatterns = [
    { match: "^#.*$", name: "comment.line.number-sign" },
    { match: "\\\\.", name: "constant.character.escape" },
    { match: "[*?]|\\[[^\\]]+\\]", name: "keyword.operator.glob" },
];
for (const [name, rules] of [
    ["gitignore", [{ match: "^!", name: "keyword.operator.negation" }]],
    ["gitattributes", [
        { match: "^\\[attr\\][^\\s]+", name: "entity.name.function" },
        { match: "(?<=\\s)[-!]?[\\w.-]+", name: "entity.other.attribute-name" },
        { match: "=[^\\s]+", name: "string.unquoted.attribute" },
    ]],
]) {
    grammars.set(name, { name, scopeName: "source." + name, patterns: [...pathPatterns, ...rules] });
    languageDependencies[name] = [name];
}
const compressed = Object.fromEntries([...grammars].map(([name, grammar]) => {
    const bytes = gzipSync(strToU8(JSON.stringify(grammar)), { level: 9, mtime: 0 });
    return [name, Buffer.from(bytes).toString("base64")];
}));
const bundle = await build({
    entryPoints: ["highlighter.mjs"], outfile: resources + "/shiki.min.js",
    define: { GRAMMARS_GZIP: JSON.stringify(compressed), LANGUAGE_DEPENDENCIES: JSON.stringify(languageDependencies) },
    format: "iife", globalName: "previewSyntax", platform: "browser", target: "safari26",
    bundle: true, minify: true, metafile: true, legalComments: "inline",
});

// 最終バンドルへコードが入った依存だけを、自分自身のライセンスとともに列挙する。
const packages = new Set(["shiki", "@shikijs/langs", "@shikijs/themes"]);
for (const output of Object.values(bundle.metafile.outputs)) {
    for (const [path, input] of Object.entries(output.inputs)) {
        const name = /^node_modules\/((?:@[^/]+\/)?[^/]+)\//.exec(path)?.[1];
        if (name && input.bytesInOutput) packages.add(name);
    }
}
const notices = ["TSUZURA — gitignore, gitattributes\n\nThese grammars are part of TSUZURA. See TSUZURA.txt."];
for (const name of [...packages].sort()) {
    const dir = "node_modules/" + name;
    const files = (await readdir(dir)).filter(file => /^(?:licen[cs]e|notice)(?:[.-]|$)/i.test(file)).sort();
    if (!files.length) throw new Error("Missing license: " + name);
    for (const file of files) notices.push(name + " — " + file + "\n\n" + await readFile(dir + "/" + file, "utf8"));
}
// Shiki自身が固定しているtm-grammars・tm-themesのNOTICEから、該当するライセンス全文を取る。
for (const [name, names] of [["tm-grammars", upstreamGrammars], ["tm-themes", ["github-light", "github-dark"]]]) {
    const remaining = new Set(Array.from(names, key => key + ".json"));
    const sources = (name === "tm-grammars" ? grammarSources : themeSources)
        .filter(source => remaining.has(source.name + ".json"))
        .map(source => source.name + ": " + source.source);
    notices.push(name + " — Sources\n\n" + sources.join("\n"));
    const notice = await readFile("node_modules/" + name + "/NOTICE", "utf8");
    for (const section of notice.split(/^={40,}\r?$/m)) {
        const files = /^Files: +(.+)$/m.exec(section)?.[1].split(", ") ?? [];
        const included = files.filter(file => remaining.delete(file));
        if (included.length) notices.push(name + "\n" + section.trim().replace(/^Files: +.+$/m, "Files:   " + included.join(", ")));
    }
    if (name === "tm-grammars" && ["toml.json", "yaml.json"].some(file => remaining.has(file))) {
        remaining.delete("toml.json");
        remaining.delete("yaml.json");
        notices.push(await readFile("textmate-notice.txt", "utf8"));
    }
    if (remaining.size) throw new Error("Missing upstream notices: " + [...remaining].join(", "));
}
await writeFile(resources + "/shiki-NOTICE.txt", notices.map(text => text.trimEnd().replace(/[ \t]+$/gm, "")).join("\n\n") + "\n");
