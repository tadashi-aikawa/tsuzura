// 移植元は parliament の 23bdd6d93e6134d804b59e83720d1c36f6947d08。
// scripts/git-view で npm ci --ignore-scripts と npm run bundle を実行する。
import { readFile, readdir, writeFile } from "node:fs/promises";
import { basename, dirname } from "node:path";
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
            styles.set(filename, descriptor.styles.map(style => {
                const result = compileStyle({ source: style.content, filename, scoped: style.scoped, id, isProd: true });
                if (result.errors.length) throw result.errors[0];
                return result.code;
            }).join("\n"));
            return {
                contents: script.content + '\ncomponent.__scopeId="' + id + '"; export default component;',
                loader: "ts", resolveDir: dirname(path),
            };
        });
    },
};

const bundle = await build({
    entryPoints: ["graph.js"], outfile: resources + "/git-graph.min.js", plugins: [vue],
    format: "iife", platform: "browser", target: "safari26",
    bundle: true, minify: true, metafile: true, legalComments: "inline",
    define: {
        "process.env.NODE_ENV": '"production"', __VUE_OPTIONS_API__: "true",
        __VUE_PROD_DEVTOOLS__: "false", __VUE_PROD_HYDRATION_MISMATCH_DETAILS__: "false",
    },
});
const css = [...styles.keys()].sort().map(key => styles.get(key).trim());
css.push(await readFile("tsuzura.css", "utf8"));
await writeFile(resources + "/git-graph.css", css.join("\n\n"));

const packages = new Set();
for (const output of Object.values(bundle.metafile.outputs)) {
    for (const [path, input] of Object.entries(output.inputs)) {
        const name = /^node_modules\/((?:@[^/]+\/)?[^/]+)\//.exec(path)?.[1];
        if (name && input.bytesInOutput) packages.add(name);
    }
}
const notices = ["Octicons — https://github.com/primer/octicons\n\n" + await readFile("octicons-LICENSE.txt", "utf8")];
for (const name of [...packages].sort()) {
    const dir = "node_modules/" + name;
    const files = (await readdir(dir)).filter(file => /^(?:licen[cs]e|notice)(?:[.-]|$)/i.test(file)).sort();
    if (!files.length) throw new Error("Missing license: " + name);
    for (const file of files) notices.push(name + " — " + file + "\n\n" + await readFile(dir + "/" + file, "utf8"));
}
await writeFile(resources + "/git-view-NOTICE.txt", notices.join("\n\n"));
