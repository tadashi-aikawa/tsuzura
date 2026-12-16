// 移植元は parliament の 23bdd6d93e6134d804b59e83720d1c36f6947d08。
// scripts/git-view で npm ci --ignore-scripts と npm run bundle を実行する。
import { readFile, readdir, writeFile } from "node:fs/promises";
import { basename, dirname, join, relative } from "node:path";
import { build } from "esbuild";
import { parse, compileScript, compileStyle } from "@vue/compiler-sfc";

const resources = "../../Resources";
const styles = new Map();
const vue = {
    name: "vue",
    setup(builder) {
        builder.onLoad({ filter: /\.vue$/ }, async ({ path }) => {
            const filename = basename(path);
            const id = "data-v-" + basename(filename, ".vue").toLowerCase();
            // ルートのコメントを残すと、親のclassが子の単一要素に届かない。
            const { descriptor, errors } = parse(await readFile(path, "utf8"), {
                filename, templateParseOptions: { comments: false },
            });
            if (errors.length) throw errors[0];
            const script = compileScript(descriptor, { id, inlineTemplate: true, isProd: true, genDefaultAs: "component" });
            // 描画差分の部品は markdown/ に置くので、CSSの振り分けのためにフォルダごと記録する。
            const parts = [];
            for (const style of descriptor.styles) {
                // <style src> は描画差分の本文のCSS(markdown/markdown.css)を読む形にだけ使う。
                const source = style.src ? await readFile(join(dirname(path), style.src), "utf8") : style.content;
                const result = compileStyle({ source, filename, scoped: style.scoped, id, isProd: true });
                if (result.errors.length) throw result.errors[0];
                parts.push(result.code);
            }
            styles.set(relative(process.cwd(), path), parts.join("\n"));
            return {
                contents: script.content + '\ncomponent.__scopeId="' + id + '"; export default component;',
                loader: "ts", resolveDir: dirname(path),
            };
        });
    },
};

const icons = {};
for (const file of (await readdir("file-icons")).sort()) {
    if (file.endsWith(".svg")) icons[basename(file, ".svg")] = await readFile("file-icons/" + file, "utf8");
}
const bundle = await build({
    // Markdownプレビューのmermaidの図も、描画差分と同じ部品(markdown/mermaid.ts)で描く。
    entryPoints: {
        "git-graph.min": "graph.js", "git-diff.min": "diff.js", "markdown-mermaid.min": "markdown/preview-mermaid.ts",
    },
    outdir: resources, plugins: [vue],
    format: "iife", platform: "browser", target: "safari26",
    bundle: true, minify: true, metafile: true, legalComments: "inline",
    define: {
        FILE_ICONS: JSON.stringify(icons),
        "process.env.NODE_ENV": '"production"', __VUE_OPTIONS_API__: "true",
        __VUE_PROD_DEVTOOLS__: "false", __VUE_PROD_HYDRATION_MISMATCH_DETAILS__: "false",
    },
});
for (const name of ["graph", "diff"]) {
    const css = [];
    if (name === "diff") css.push(await readFile("node_modules/@git-diff-view/vue/dist/css/diff-view.css", "utf8"));
    // ソース差分の部品は Diff で始まる名前、描画差分の部品は markdown/ の中にある。
    for (const [key, style] of [...styles].sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0)) {
        const isDiff = basename(key).startsWith("Diff") || key.startsWith("markdown/");
        if (isDiff === (name === "diff") && style.trim()) css.push(style.trim());
    }
    css.push(await readFile("tsuzura.css", "utf8"));
    if (name === "diff") {
        // 描画差分はMarkdownプレビューと同じ見た目の値で描く。値はプレビューのCSSの区画だけに置き、ここで写す。
        const preview = await readFile(resources + "/markdown-preview.css", "utf8");
        const tokens = /\/\* markdown-tokens:start[\s\S]*?\/\* markdown-tokens:end \*\//.exec(preview)?.[0];
        if (!tokens) throw new Error("Missing markdown-tokens in markdown-preview.css");
        css.push(tokens);
        css.push(await readFile("diff.css", "utf8"));
    }
    await writeFile(resources + "/git-" + name + ".css", css.join("\n\n").replace(/[ \t]+$/gm, ""));
}

const packages = new Set();
for (const output of Object.values(bundle.metafile.outputs)) {
    for (const [path, input] of Object.entries(output.inputs)) {
        const name = /^node_modules\/((?:.*\/node_modules\/)?(?:@[^/]+\/)?[^/]+)\//.exec(path)?.[1];
        if (name && input.bytesInOutput) packages.add(name);
    }
}
// 描画差分(markdown/)は parliament から写した。parliament にはライセンス文が無く、作者はTSUZURAと同じなので、
// TSUZURAのMITライセンスで配布する旨と写した版を書く。
const notices = [
    "parliament — https://github.com/tadashi-aikawa/parliament\n\n"
    + "Gitビューの描画差分(scripts/git-view/markdown/)は、parliament の "
    + "23bdd6d93e6134d804b59e83720d1c36f6947d08 の packages/web/src と packages/shared/src から写して手を加えたものです。"
    + "parliament の作者は TSUZURA と同じで、写した部分は TSUZURA の次のライセンスで配布します。\n\n"
    + await readFile("../../LICENSE", "utf8"),
    "Octicons — https://github.com/primer/octicons\n\n" + await readFile("octicons-LICENSE.txt", "utf8"),
];
notices.push("Material Icon Theme — file-icons/LICENSE\n\n" + await readFile("file-icons/LICENSE", "utf8"));
for (const name of [...packages].sort()) {
    const dir = "node_modules/" + name;
    const files = (await readdir(dir)).filter(file => /^(?:licen[cs]e|notice)(?:[.-]|$)/i.test(file)).sort();
    if (!files.length) throw new Error("Missing license: " + name);
    for (const file of files) notices.push(name + " — " + file + "\n\n" + await readFile(dir + "/" + file, "utf8"));
}
await writeFile(resources + "/git-view-NOTICE.txt", notices.join("\n\n"));
