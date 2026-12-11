import AppKit
import Testing
import WebKit
@testable import Tsuzura

@Test @MainActor func wikiLinksAndImageEmbedsRenderInMarkdown() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let media = root.appending(component: "images")
        for folder in [media, root.appending(component: ".obsidian")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="8" height="6"><rect width="8" height="6"/></svg>"#
        for file in [root.appending(component: "横.svg"), media.appending(component: "図 1.svg")] {
            try svg.write(to: file, atomically: true, encoding: .utf8)
        }
        let file = root.appending(component: "note.md")
        let source = #"""
        [[ノート|別名]] [[ノート]] [[フォルダ/ノート]] [[ノート#見出し]] [[#見出し]] [[ノート#^block]] ![[別ノート]]

        | リンク |
        | --- |
        | [[A\|B]] |

        `[[inline]]`

        ~~~
        [[コード]]
        ~~~

        ![[横.svg]] ![[横.svg|30]] ![[図 1.svg|30x20]] ![[missing.png]]

        [説明 [[note]]](https://example.invalid) [[ ]] [[#^b]] ![[横.svg|代替名]]

        ![[横.svg|3000x1000]]

        [説明 ![[missing.png]]](https://example.invalid)
        """#
        try source.write(to: file, atomically: true, encoding: .utf8)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        let result = try await web.callAsyncJavaScript("""
            const links = [...document.querySelectorAll("a")];
            const images = [...document.images].filter(img => img.alt !== "missing.png");
            await Promise.all(images.map(img => img.decode()));
            const missing = links[11];
            const nested = links.at(-1);
            const pending = () => missing.querySelector("img") || nested.querySelector("img");
            if (pending()) await new Promise((resolve, reject) => {
                const observer = new MutationObserver(() => {
                    if (!pending()) { clearTimeout(timeout); observer.disconnect(); resolve(); }
                });
                const timeout = setTimeout(() => { observer.disconnect(); reject(Error("missing image fallback")); }, 5000);
                observer.observe(document.body, { childList: true, subtree: true });
            });
            return [links.slice(0, 8).map(a => a.textContent).join("|"),
                    [...document.querySelectorAll("code")].map(c => c.textContent.trim()).join("|"),
                    images.slice(0, 3).map(i => i.width + "x" + i.height).join("|"), missing.textContent,
                    String(links.every(a => !a.hasAttribute("href"))),
                    links[12].outerHTML.includes("<span>note</span>") && links[12].textContent === "説明 note" ? "nested" : "",
                    links[13].textContent, String(document.body.textContent.includes("[[ ]]")), images[3].alt,
                    String(images[4].width < 3000 && Math.abs(images[4].height * 3 - images[4].width) < 2),
                    nested.textContent];
            """, in: nil, contentWorld: .defaultClient)
        #expect(result as? [String] == ["別名|ノート|ノート|ノート > 見出し|見出し|ノート|別ノート|B",
                                        "[[inline]]|[[コード]]", "8x6|30x23|30x20", "missing.png", "true",
                                        "nested", "b", "true", "代替名", "true", "説明 missing.png"])
    }
}
