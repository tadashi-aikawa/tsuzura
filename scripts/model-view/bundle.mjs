import { readFile, writeFile } from "node:fs/promises";
import { build } from "esbuild";

process.chdir(import.meta.dirname);
const resources = "../../Resources";
const bundle = await build({
    entryPoints: ["model-view.js"], outfile: resources + "/model-view.min.js",
    format: "iife", globalName: "modelView", platform: "browser", target: "safari26",
    bundle: true, minify: true, metafile: true, legalComments: "inline",
});

// 最終バンドルへコードが入った依存が、ライセンス文を書いたthreeだけであることを確かめる。
for (const output of Object.values(bundle.metafile.outputs)) {
    for (const [path, input] of Object.entries(output.inputs)) {
        const name = /^node_modules\/((?:@[^/]+\/)?[^/]+)\//.exec(path)?.[1];
        if (name && name !== "three" && input.bytesInOutput) throw new Error("Missing license: " + name);
    }
}
const license = await readFile("node_modules/three/LICENSE", "utf8");
await writeFile(resources + "/model-view-NOTICE.txt", "three — LICENSE\n\n" + license.trimEnd().replace(/[ \t\r]+$/gm, "") + "\n");
