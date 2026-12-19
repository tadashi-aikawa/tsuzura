import AppKit
import Testing
import TsuzuraCore
import WebKit
@testable import Tsuzura

@Test(arguments: [":::note\n<div>\nx\n:::\n", ":::note\n<img src=\"a.png\">\n:::\ntext\n"])
@MainActor func markdownRendersAdjacentHTMLCalloutsAtTheSizeLimit(_ block: String) async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, _ in
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        let root = URL(filePath: browser.activePane.directoryPath)
        let file = root.appending(component: "callouts.md")
        let count = FileTextPreview.markdownByteLimit / block.utf8.count
        try String(repeating: block, count: count).write(to: file, atomically: true, encoding: .utf8)
        let pixel = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg=="))
        try pixel.write(to: root.appending(component: "a.png"))
        let preview = try browser.activePane.previewFolderSource.fileSystem.readTextPreview(file)
        // CIの負荷には余裕を持たせ、境界ごとに残りの全文を読む退行を検出する。
        web.responseTimeout = .seconds(15)
        try await web.render(preview, at: file, markdown: true, language: nil, keepsScroll: false)
        let rendered = try await web.evaluateJavaScript("document.querySelectorAll('body > aside.note').length")
        #expect(rendered as? Int == count)
    }
}

@Test @MainActor func markdownMkDocsCalloutsFollowBodyIndentation() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane
        let file = URL(filePath: pane.directoryPath).appending(component: "mkdocs.md")
        let source = """
        前
        !!! note
            本文 **強調**

            !!! caution "内側"
                - 項目
            続き
        後

        !!! tip 'ヒント'
        \tタブ

        !!! note 題

        ```
        !!! warning
            コード
        ```
        """
        try source.write(to: file, atomically: true, encoding: .utf8)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        let result = try await web.evaluateJavaScript("""
            [...document.body.children].map(block => block.tagName)
            """)
        let content = try await web.evaluateJavaScript("""
            ["aside.note > p:first-child", "aside.note > p > strong", "aside.danger > p:first-child",
             "aside.danger li", "aside.note > p:last-child", "aside.note + p",
             "aside.tip > p:first-child", "aside.tip > p:last-child", "aside.tip + p", "pre code"]
                .map(selector => document.querySelector(selector)?.textContent.trim() ?? "")
            """)
        #expect(result as? [String] == ["P", "ASIDE", "P", "ASIDE", "P", "PRE"])
        #expect(content as? [String] == ["Note", "強調", "内側", "項目", "続き", "後",
                                        "ヒント", "タブ", "!!! note 題", "!!! warning\n    コード"])
    }
}

@Test @MainActor func unmatchedCalloutMarkersPreserveMarkdownBlocks() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane
        let file = URL(filePath: pane.directoryPath).appending(component: "ordinary.md")
        let source = """
        foo
        :::
        bar

        > :::note
        > 引用内
        :::

        - :::note
          項目内
        :::

        >
        > [!note] t
        > body

        - item
        :::note
        - b

        > 引用
        :::tip
        続き
        """
        try source.write(to: file, atomically: true, encoding: .utf8)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        let structure = try await web.evaluateJavaScript("""
            [...document.body.children].map(block => [block.tagName,
                ...[...(block.tagName === "P" ? [block] : block.children)].map(child => child.textContent)])
            """)
        #expect(structure as? [[String]] == [
            ["P", "foo\n:::\nbar"],
            ["BLOCKQUOTE", ":::note\n引用内\n:::"],
            ["UL", ":::note\n項目内\n:::"],
            ["BLOCKQUOTE", "[!note] t\nbody"],
            ["UL", "item\n:::note", "b"],
            ["BLOCKQUOTE", "引用\n:::tip\n続き"],
        ])
    }
}

@Test @MainActor func directiveNestingLimitPreservesExcessMarkersAndFollowingText() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane
        let file = URL(filePath: pane.directoryPath).appending(component: "deep.md")
        let source = String(repeating: ":::note\n", count: 102) + "本文\n"
            + String(repeating: ":::\n", count: 102) + "\n## 次の節"
        try source.write(to: file, atomically: true, encoding: .utf8)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        let result = try await web.evaluateJavaScript("""
            (() => {
                const boxes = document.querySelectorAll("aside.callout");
                return boxes.length === 100 && boxes[99].querySelector("p:last-child").textContent
                    === ":::note\\n:::note\\n本文\\n:::\\n:::" && document.querySelector("body > h2")?.textContent === "次の節";
            })()
            """)
        #expect(result as? Bool == true)
    }
}

@Test @MainActor func markdownCalloutsKeepNestedBlocksAndUseNativeDisclosure() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane, root = URL(filePath: pane.directoryPath)
        let file = root.appending(component: "callouts.md")
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="4" height="2"/>"#
        try svg.write(to: root.appending(component: "figure.svg"), atomically: true, encoding: .utf8)
        let source = """
        > [!NOTE]
        > - ![図](figure.svg)
        > - [[ノート|別名]]
        >
        > > [!right-bubble]- **補足**
        > > 閉じた本文

        > [!tip]+
        > 開いた本文

        :::tip[<kbd onclick="void 0">K</kbd> の操作]
        :::{note}
        ~~~
        :::
        > [!note]
        :::note
        ~~~
        :::
        本文の続き
        :::

        :::caution
        注意
        :::

        :::danger
        <img src="figure.svg" alt="危険" onclick="void 0">
        :::

        :::note[未完]
        ## 次の節
        """
        try source.write(to: file, atomically: true, encoding: .utf8)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        let result = try await web.callAsyncJavaScript("""
            const body = document.body, note = body.querySelector("aside.note");
            const img = note.querySelector("li img");
            await img.decode();
            const folded = note.querySelector("details.note"), expanded = body.querySelector("details.tip");
            const initiallyClosed = !folded.open;
            const icon = heading => heading.firstElementChild;
            const noteDrawing = icon(note.firstElementChild).querySelector("path").getAttribute("d");
            folded.querySelector("summary").click();
            const tip = body.querySelector("aside.tip");
            return [img.naturalWidth === 4 && note.querySelector("li a").textContent === "別名",
                note.firstElementChild.textContent === "Note",
                initiallyClosed && folded.open && folded.querySelector("summary strong").textContent === "補足",
                expanded.open && expanded.querySelector("summary").textContent === "Tip",
                tip.firstElementChild.textContent === "K の操作" && !tip.querySelector("kbd").attributes.length,
                tip.querySelector("aside.note pre code").textContent.trim() === ":::\\n> [!note]\\n:::note",
                tip.lastElementChild.textContent === "本文の続き",
                !!body.querySelector("aside.warning") &&
                    !!body.querySelector("aside.danger > img[alt='危険']:not([onclick])"),
                body.querySelector("body > h2").previousElementSibling.textContent === ":::note[未完]",
                icon(folded.querySelector("summary")).querySelector("path").getAttribute("d") === noteDrawing,
                icon(tip.querySelector("aside.note > p")).querySelector("path").getAttribute("d") === noteDrawing,
                icon(expanded.querySelector("summary")).querySelector("path").getAttribute("d")
                    === icon(tip.firstElementChild).querySelector("path").getAttribute("d")];
            """, in: nil, contentWorld: .defaultClient)
        #expect(result as? [Bool] == Array(repeating: true, count: 12))
    }
}

@Test @MainActor func markdownCalloutIconsUseOnlyFixedDrawings() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane
        let file = URL(filePath: pane.directoryPath).appending(component: "icons.md")
        let source = """
        > [!note]

        > [!tip]

        > [!important]

        > [!warning]

        > [!danger]

        > [!hint] ヒント

        > [!example] 例

        > [!faq] 質問

        > [!caution] 注意

        > [!constructor] <svg class="callout-icon" aria-hidden="false" onclick="void 0" viewBox="0 0 42 42"><path d="M0 0h42"/></svg>独自の見出し

        :::caution
        本文
        :::

        :::danger
        本文
        :::
        """
        try source.write(to: file, atomically: true, encoding: .utf8)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        let result = try await web.evaluateJavaScript("""
            (() => {
                const headings = [...document.querySelectorAll("aside.callout > p:first-child")];
                const icons = headings.map(heading => heading.firstElementChild);
                const drawings = icons.map(icon => icon.querySelector("path").getAttribute("d"));
                const accentMatches = icons.every((icon, index) =>
                    getComputedStyle(icon).stroke === getComputedStyle(headings[index]).color);
                const fixedMarkup = icons.every((icon, index) =>
                    headings[index].querySelectorAll(".callout-icon").length === 1 &&
                    icon.namespaceURI === "http://www.w3.org/2000/svg" &&
                    icon.getAttributeNames().sort().join(" ") === "aria-hidden class viewBox" &&
                    icon.getAttribute("aria-hidden") === "true" && icon.getAttribute("viewBox") === "0 0 16 16" &&
                    icon.childNodes.length === 1 && icon.firstChild.getAttributeNames().join(" ") === "d" &&
                    icon.textContent === "" && getComputedStyle(icon).webkitUserSelect === "none");
                return [headings.length === 12, new Set(drawings.slice(0, 5)).size === 5 && drawings.every(Boolean),
                    drawings.slice(5).every((d, i) => d === drawings[[1, 2, 3, 4, 0, 3, 4][i]]),
                    accentMatches, fixedMarkup,
                    headings[9].textContent === "独自の見出し" &&
                        headings[9].querySelector("svg:not(.callout-icon)").getAttribute("viewBox") === "0 0 42 42"];
            })()
            """)
        #expect(result as? [Bool] == Array(repeating: true, count: 6))
    }
}

@Test @MainActor func siteImagesRenderInMarkdownAndHTML() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane, root = URL(filePath: pane.directoryPath)
        let media = root.appending(path: "site/public/diagrams")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data().write(to: root.appending(component: ".git"))
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="8" height="6"/>"#
        try svg.write(to: media.appending(component: "図.svg"), atomically: true, encoding: .utf8)
        try svg.replacingOccurrences(of: "width=\"8\"", with: "width=\"3\"")
            .write(to: root.appending(component: "図.svg"), atomically: true, encoding: .utf8)
        let file = root.appending(component: "site.md")
        let source = """
        ![図1](/base/diagrams/図.svg)

        <img src="/base/diagrams/図.svg?version=1" alt="図2">

        ![[/base/diagrams/図.svg]]

        ![相対](diagrams/図.svg) ![不明](/base/missing.svg) ![外部](//example.invalid/図.svg)
        """
        try source.write(to: file, atomically: true, encoding: .utf8)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        let result = try await web.callAsyncJavaScript("""
            const [first, second, wiki] = document.images;
            await Promise.all([first.decode(), second.decode(), wiki.decode()]);
            if (document.images.length > 3) await new Promise((resolve, reject) => {
                const observer = new MutationObserver(() => {
                    if (document.images.length === 3) { clearTimeout(timeout); observer.disconnect(); resolve(); }
                });
                const timeout = setTimeout(() => { observer.disconnect(); reject(Error("image fallback")); }, 5000);
                observer.observe(document.body, { childList: true, subtree: true });
            });
            return [first.naturalWidth, second.naturalWidth, wiki.naturalWidth, new URL(wiki.src).search === "?wiki",
                    document.body.innerText.includes("相対 不明 外部")];
            """, in: nil, contentWorld: .defaultClient)
        #expect(result as? [NSNumber] == [8, 8, 3, true, true])
    }
}

@Test @MainActor func markdownRendersOnlyAllowedHTMLAndSVG() async throws {
    let server = try PreviewHTTPProbe()
    defer { server.stop() }
    let probe = try await server.url()
    let (_, response) = try await URLSession.shared.data(from: probe)
    try #require((response as? HTTPURLResponse)?.statusCode == 204 && server.requests == 1)
    try await withBrowser { browser, _ in
        let pane = browser.activePane
        let root = URL(filePath: pane.directoryPath)
        let icon = root.appending(component: "図.svg")
        try #"<svg xmlns="http://www.w3.org/2000/svg" width="4" height="3"/>"#.write(to: icon, atomically: true, encoding: .utf8)
        let file = root.appending(component: "raw.md")
        let source = """
        <details open><summary>補足</summary><div align="center"><kbd>K</kbd><br>H<sub>2</sub>O<sup>+</sup></div>
        <table><tr><td colspan="2">表</td></tr></table>
        <svg width="24" height="12" viewBox="0 0 24 12"><rect width="24" height="12" fill="red"/></svg>
        <img src="図.svg" width="40" onerror="" srcset="\(probe) 2x">
        <img src="\(probe)" alt="外部画像"><img src="data:image/png;base64,AA==" alt="data画像">
        <a href="javascript:void(0)" id="page" name="renderMarkdown" ping="\(probe)" style="color:red">リンク</a>
        <svg onload="" style="color:red"><script>discard</script><foreignObject>補足</foreignObject>
        <use href="#local"/><animate/><set/><image href="\(probe)"/><a href="\(probe)"><text>svg-only</text></a>
        <circle r="1" fill="url(\(probe))"/></svg>
        <math><mtext>discard</mtext></math><noscript><style>/* <b>discard</b> */</style></noscript>
        <template><style>/* discard */</style></template>
        <div>&lt;b&gt;文字として残す&lt;/b&gt;</div>
        <script>void 0</script><iframe></iframe><object></object><embed><form></form>
        <meta name="example"><link rel="stylesheet" href="\(probe)">
        <base href="\(probe)"><style>body { display:none }</style>
        </details>
        """
        try source.write(to: file, atomically: true, encoding: .utf8)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        let result = try await web.callAsyncJavaScript("""
            const body = document.body;
            const img = body.querySelector("img");
            await img.decode();
            const rect = body.querySelector("svg rect");
            return [body.querySelector("details").open && body.querySelector("summary").textContent === "補足",
                    ["div[align=center] kbd", "br", "sub", "sup", "td[colspan='2']"].every(s => body.querySelector(s)),
                    rect.getBBox().width === 24 && getComputedStyle(rect).fill === "rgb(255, 0, 0)",
                    body.textContent.includes("外部画像") && body.querySelector("a").textContent === "リンク",
                    !body.querySelector("script,iframe,object,embed,form,meta,link,base,style,[onerror],[srcset],[href],[style],[id]"),
                    !body.textContent.includes("svg-only") && body.textContent.includes("<script>void 0</script>")
                        && body.textContent.includes("<foreignObject>補足</foreignObject>")
                        && body.textContent.includes("data画像")
                        && body.textContent.includes("<b>文字として残す</b>"),
                    document.head.querySelectorAll("style").length === 1 && body.getBoundingClientRect().height > 0];
            """, in: nil, contentWorld: .defaultClient)
        #expect(result as? [Bool] == Array(repeating: true, count: 7))
        let imageSize = try await web.evaluateJavaScript("[document.images[0].width, document.images[0].height, document.images.length]")
        #expect(imageSize as? [Int] == [40, 30, 1])
        // 入力した要素ごとに期待する最小の許可リスト。実装のリストをテストの正解に流用しない。
        let unexpected = try await web.callAsyncJavaScript("""
            const html = { details:["open"], summary:[], div:["align"], b:[], kbd:[], br:[], sub:[], sup:[],
                table:[], tbody:[], tr:[], td:["colspan"], img:["src","width","alt"], a:["role","aria-disabled"] };
            const svg = { svg:["width","height","viewBox"], rect:["width","height","fill"], circle:["r"] };
            return [...document.body.querySelectorAll("*")].filter(node => {
                const tags = node.namespaceURI === "http://www.w3.org/2000/svg" ? svg :
                    node.namespaceURI === "http://www.w3.org/1999/xhtml" ? html : {};
                return !Object.hasOwn(tags, node.localName) ||
                    node.getAttributeNames().some(name => !tags[node.localName].includes(name));
            }).map(node => node.outerHTML);
            """, in: nil, contentWorld: .defaultClient)
        #expect(unexpected as? [String] == [])
        // DOMの絞り込みとは独立に、WebView自身が画像要求を完了させたあとで受信件数を読む。
        _ = try await web.callAsyncJavaScript("""
            const image = new Image();
            image.src = url;
            await image.decode().catch(() => {});
            """, arguments: ["url": probe.absoluteString], in: nil, contentWorld: .defaultClient)
        #expect(server.requests == 1)
    }
}

@Test @MainActor func markdownKeepsTextAndChildrenOfUnsupportedMarkup() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane, root = URL(filePath: pane.directoryPath)
        let file = root.appending(component: "labels.md")
        let source = """
        使い方:

        <command>

        CSSは<style>要素に書く。入力は<textarea>要素。タイトルは<title>要素。

        <div><STYLE media="all">CSS</STYLE>と<plaintext>の例。</div>

        埋め込みは<svg>の<foreignObject>で行う。

        <svg><desc>説明

        SVGは<svg>要素で書く。同じ段落。

        文中の<svg><![CDATA[終わらない例。

        <div>ブロックの<svg><![CDATA[終わらない例。</div>

        図<svg><text><DESC>図名</DESC></text></svg>と<svg>の例。コードは `</svg>`。

        <div>図<svg><rect/></svg>と<svg>の例。<!-- </svg> --><span title="</svg>">続き。</span></div>

        ## 後の節
        Array<string> の値を返す。

        <center><font>旧形式</font></center>

        <ruby>漢字<rp>（</rp><rt>かんじ</rt><rp>）</rp></ruby>

        <picture><source srcset="other.svg"><img src="logo.svg" alt="ロゴ"></picture>
        """
        try #"<svg xmlns="http://www.w3.org/2000/svg" width="3" height="2"/>"#.write(
            to: root.appending(component: "logo.svg"), atomically: true, encoding: .utf8)
        try source.write(to: file, atomically: true, encoding: .utf8)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        let result = try await web.callAsyncJavaScript("""
            const body = document.body;
            const img = document.images[0];
            await img.decode();
            return [body.textContent.includes("<command>"), body.querySelector("h2").textContent === "後の節",
                body.textContent.includes("Array<string> の値を返す。"), body.textContent.includes("旧形式"),
                body.querySelector("ruby rt").textContent === "かんじ" && body.querySelectorAll("ruby rp").length === 2,
                img.naturalWidth === 3 && img.alt === "ロゴ", !body.querySelector("command,string,picture,source,center,font"),
                body.textContent.includes("CSSは<style>要素に書く。入力は<textarea>要素。タイトルは<title>要素。"),
                body.querySelector("div").textContent === '<STYLE media="all">CSS</STYLE>と<plaintext>の例。'];
            """, in: nil, contentWorld: .defaultClient)
        #expect(result as? [Bool] == Array(repeating: true, count: 9))
        let svgExamples = try await web.evaluateJavaScript("""
            Array.from(document.querySelectorAll("p, div"), node => node.innerText)
            """) as? [String] ?? []
        for example in ["埋め込みは<svg>の<foreignObject>で行う。", "<svg><desc>説明",
                        "SVGは<svg>要素で書く。同じ段落。", "文中の<svg><![CDATA[終わらない例。",
                        "ブロックの<svg><![CDATA[終わらない例。"] {
            #expect(svgExamples.contains(example))
        }
        let paired = try await web.evaluateJavaScript("""
            document.querySelectorAll("svg").length === 2 &&
            document.querySelector("p svg text").textContent === "<DESC>図名</DESC>" &&
            document.querySelector("p svg").parentNode.textContent.endsWith("と<svg>の例。コードは </svg>。") &&
            document.querySelector("div svg rect").parentNode.parentNode.textContent === "図と<svg>の例。続き。"
            """)
        #expect(paired as? Bool == true)
    }
}

@Test @MainActor func markdownRendersSVGAcrossConsecutiveHTMLBlocks() async throws {
    try await withBrowser { browser, _ in
        let pane = browser.activePane
        let file = URL(filePath: pane.directoryPath).appending(component: "drawing.md")
        let source = """
        <svg width="30">

        この段落でHTMLブロックが途切れる。

        </svg>

        <svg width="20" height="10">
          <rect width="10" height="10"/>

          <circle r="3"/>
        </svg>
        """
        try source.write(to: file, atomically: true, encoding: .utf8)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        let rendered = try await web.evaluateJavaScript("""
            document.querySelectorAll("svg").length === 1 &&
            document.querySelector("svg > rect").getBBox().width === 10 &&
            document.querySelector("svg > circle").getBBox().width === 6 &&
            document.body.innerText.includes('<svg width="30">') &&
            document.querySelector("body > p").innerText === "この段落でHTMLブロックが途切れる。"
            """)
        #expect(rendered as? Bool == true)
    }
}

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

// 閉じたmermaidのフェンスはPeleの図をデータURLの `<img>` で描く。描けない図、閉じていないフェンス、
// 生のHTMLで書いたコードブロックはコードブロックのまま。図は拡大せず、外観を変えると描き直す。
@Test @MainActor func markdownDrawsClosedMermaidFencesAsFigures() async throws {
    try await withBrowser { browser, window in
        window.appearance = NSAppearance(named: .aqua)
        let pane = browser.activePane
        let file = URL(filePath: pane.directoryPath).appending(component: "diagram.md")
        let source = """
        ```mermaid
        flowchart LR
          始まり --> 終わり
        ```

        > ~~~~ Mermaid 図
        > sequenceDiagram
        >   甲->>乙: 挨拶
        > ~~~~ \t

        ```mermaid
        flowchart TD
          壊れた -->
        ```

        <pre><code class="language-mermaid">flowchart TD
          生のHTML --> x</code></pre>

        ![データ](data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==)
        <img src="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==" alt="生の画像">

        ```mermaid
        flowchart TD
          閉じていない --> x
        """
        try source.write(to: file, atomically: true, encoding: .utf8)
        pane.open(path: file.path)
        try await waitFor { pane.previewEntry?.url == file }
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        @MainActor func blocks() async throws -> [String] {
            let result = try await web.callAsyncJavaScript("""
                const images = [...document.querySelectorAll("div.mermaid img")];
                await Promise.all(images.map(image => image.decode().catch(() => {})));
                return [...document.querySelectorAll("body > :not(blockquote), blockquote > *")].map(block => {
                    const image = block.querySelector(":scope.mermaid > img");
                    if (!image) return block.tagName + " " + block.textContent.split("\\n")[1]?.trim();
                    const rect = image.getBoundingClientRect();
                    const fits = Math.abs(rect.width - Math.min(Number(image.getAttribute("width")), block.clientWidth)) <= 1;
                    return [image.naturalWidth > 0 ? "drawn" : "blank", fits ? "fits" : "scaled",
                            decodeURIComponent(image.getAttribute("src"))].join(" ");
                });
                """, in: nil, contentWorld: .defaultClient)
            return try #require(result as? [String])
        }
        let light = try await blocks()
        #expect(light.count == 6, "\(light)")
        guard light.count == 6 else { return }
        #expect(light[0].hasPrefix("drawn fits data:image/svg+xml;charset=utf-8,<svg") && light[0].contains("終わり"))
        #expect(light[1].hasPrefix("drawn fits data:image/svg+xml;charset=utf-8,<svg") && light[1].contains("挨拶"))
        #expect(Array(light[2...]) == ["PRE 壊れた -->", "PRE 生のHTML --> x", "P 生の画像", "PRE 閉じていない --> x"])
        // CSPは図のために `data:` を許すが、文書に書いたデータURLの画像は読まずに代替テキストで表示する。
        let images = try await web.evaluateJavaScript("""
            [document.images.length, document.querySelectorAll("div.mermaid > img").length,
             document.body.textContent.includes("データ")].join(" ")
            """)
        #expect(images as? String == "2 2 true")
        #expect(light[0].contains("--pele-bg:rgb(") && light[0].contains("--pele-surface-alt:rgb(")
                && light[0].contains("--pele-critical:rgb("))

        // 外観を変えると、図を同じ原文から描き直す。
        window.appearance = NSAppearance(named: .darkAqua)
        try await waitFor { try await blocks().first != light[0] }
        let dark = try await blocks()
        #expect(dark[0].hasPrefix("drawn fits data:image/svg+xml;charset=utf-8,<svg") && dark[0].contains("終わり"))
        #expect(Array(dark[2...]) == Array(light[2...]))
    }
}

// 同じ文書を読み直すときは、図を描き終えてから本文を差し替え、スクロール位置を保つ。
// 図の前にコードブロックの丈で差し替えると、短くなった本文で位置が切り詰められる。
@Test @MainActor func markdownKeepsScrollBelowMermaidFigures() async throws {
    try await withBrowser(fixtureExtension: "txt") { browser, _ in
        _ = try await previewSource(browser.preview)
        let web = try #require(browser.preview.webPreview)
        let file = URL(filePath: browser.activePane.directoryPath).appending(component: "tall.md")
        let figure = "```mermaid\nflowchart TD\n" + (1...12).map { "  n\($0) --> n\($0 + 1)\n" }.joined() + "```\n\n"
        @MainActor func render(_ tail: String) async throws {
            try (String(repeating: figure, count: 6) + tail).write(to: file, atomically: true, encoding: .utf8)
            let preview = try browser.activePane.previewFolderSource.fileSystem.readTextPreview(file)
            try await web.render(preview, at: file, markdown: true, language: nil, keepsScroll: true)
        }
        try await render("末尾\n")
        let bottom = try await web.callAsyncJavaScript("""
            window.scrollTo(0, document.documentElement.scrollHeight);
            return window.scrollY;
            """, in: nil, contentWorld: .defaultClient) as? Double
        let scrolled = try #require(bottom)
        #expect(scrolled > 1000)
        try await render("末尾の続き\n")
        let kept = try await web.evaluateJavaScript("window.scrollY") as? Double
        #expect(kept == scrolled)
        let figures = try await web.evaluateJavaScript("document.querySelectorAll('div.mermaid').length") as? Int
        #expect(figures == 6)
    }
}
