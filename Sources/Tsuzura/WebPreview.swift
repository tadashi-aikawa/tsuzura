import AppKit
import TsuzuraCore
import UniformTypeIdentifiers
import WebKit

@MainActor
final class WebPreview: WKWebView, WKNavigationDelegate {
    private static var networkRules: WKContentRuleList?
    private static let rulesJSON = """
            [
              {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
              {"trigger":{"url-filter":"^about:blank$"},"action":{"type":"ignore-previous-rules"}},
              {"trigger":{"url-filter":"^tsuzura-image://local/","resource-type":["image"]},"action":{"type":"ignore-previous-rules"}},
              {"trigger":{"url-filter":"^tsuzura-git-image://d[0-9]+-[0-9]+-[a-z]+/","resource-type":["image"]},"action":{"type":"ignore-previous-rules"}},
              {"trigger":{"url-filter":"^tsuzura-avatar://f/[0-9]+-[0-9]+$","resource-type":["image"]},"action":{"type":"ignore-previous-rules"}},
              {"trigger":{"url-filter":"^tsuzura-avatar://loading/[0-2]$","resource-type":["image"]},"action":{"type":"ignore-previous-rules"}}
            ]
            """
    private var pageLoad: ((Result<Void, Error>) -> Void)?
    private var pageNavigation: WKNavigation?
    private var ready = false
    private var preparation: Task<Void, Error>?
    private let images = PreviewImageHandler()
    private let gitImages = GitImageHandler()
    private let authorImages = AuthorImageHandler()
    /// コミットグラフの作者の画像を、`tsuzura-avatar:` のURLから引く。今の世代でなければ `nil` を返す。
    var loadAuthorImage: ((URL) -> Data?)? {
        get { authorImages.load }
        set { authorImages.load = newValue }
    }
    /// 描画差分の画像を読む。Gitビューが今の文書と画像の世代から読み、文書か世代が古ければ `nil` を返す。
    var loadGitImage: ((GitImageRequest) async -> Data?)? {
        get { gitImages.load }
        set { gitImages.load = newValue }
    }
    var processTerminated: (() -> Void)?
    var responseTimeout: Duration = .seconds(5)

    enum Content: Sendable {
        case preview, gitGraph, gitDiff

        var gitResource: String? {
            switch self {
            case .preview: nil
            case .gitGraph: "git-graph"
            case .gitDiff: "git-diff"
            }
        }
    }
    private let content: Content

    init(content: Content = .preview) {
        self.content = content
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        if content == .preview { config.setURLSchemeHandler(images, forURLScheme: "tsuzura-image") }
        if content == .gitDiff { config.setURLSchemeHandler(gitImages, forURLScheme: GitImageRequest.scheme) }
        if content == .gitGraph { config.setURLSchemeHandler(authorImages, forURLScheme: GitAuthorImages.scheme) }
        super.init(frame: .zero, configuration: config)
        for target in fontTargets {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshFonts),
                                                   name: PaneFont.didChange(target), object: nil)
        }
        navigationDelegate = self
        allowsLinkPreview = false
        underPageBackgroundColor = content.gitResource == nil ? PaneStyle.preview : PaneStyle.list
        unregisterDraggedTypes()
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var acceptsFirstResponder: Bool { false }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
    override func menu(for event: NSEvent) -> NSMenu? { nil }

    private(set) var mayHaveSelection = false

    override func mouseDown(with event: NSEvent) {
        mayHaveSelection = true
        super.mouseDown(with: event)
    }

    // 読み込みと描画はPreviewControllerで直列化し、最新の要求だけがビューを表示する。
    // patches は、表示中のMarkdownと比べて変わったところだけを差し替える。
    // retriesImages は、patches でも読めなかった画像だけはもう一度読む。
    func render(_ preview: FileTextPreview, at url: URL, markdown: Bool, language: String?, keepsScroll: Bool,
                patches: Bool = false, retriesImages: Bool = false, revision: Int = 0) async throws {
        try await prepareIfNeeded()
        try Task.checkCancellation()
        // 一部だけの差し替えでは選択範囲が残ることがある。消えていれば、⌘Cの問い合わせが空を返す。
        if !patches { mayHaveSelection = false }
        if markdown {
            var base = URLComponents()
            base.scheme = "tsuzura-image"
            base.host = "local"
            base.path = url.path
            guard let imageBase = base.string else { throw URLError(.badURL) }
            images.lookup = MarkdownImageLookup(directory: url.deletingLastPathComponent())
            try await runScript("return renderMarkdown(source, keepsScroll, imageBase, patches, retriesImages, revision)",
                                arguments: ["source": preview.text, "keepsScroll": keepsScroll, "imageBase": imageBase,
                                            "patches": patches, "retriesImages": retriesImages, "revision": revision])
        } else {
            try await runScript("return renderSource(source, language, position)",
                                arguments: ["source": preview.text, "language": language ?? "",
                                            "position": preview.matchPosition as Any? ?? NSNull()])
        }
    }

    // WebKitが完了通知を返さなくても、次の選択の読み込みを解放する。遅れて届いた通知は破棄する。
    private func waitForWebKit<T: Sendable>(timeout limit: Duration? = nil,
        _ start: (@escaping @MainActor (Result<T, Error>) -> Void) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            var waiting = true
            let timeout = Task {
                try await Task.sleep(for: limit ?? responseTimeout)
                guard waiting else { return }
                waiting = false
                continuation.resume(throwing: URLError(.timedOut))
            }
            start { result in
                guard waiting else { return }
                waiting = false
                timeout.cancel()
                continuation.resume(with: result)
            }
        }
    }

    func runScript(_ script: String, arguments: [String: Any]) async throws {
        try await waitForWebKit { (finish: @escaping @MainActor (Result<Void, Error>) -> Void) in
            callAsyncJavaScript(script, arguments: arguments, in: nil, in: .defaultClient) { result in
                finish(result.map { _ in () })
            }
        }
    }

    /// ページの関数が返した文字列。文字列でなければ nil。
    func runScriptString(_ script: String, arguments: [String: Any], timeout: Duration? = nil) async throws -> String? {
        try await waitForWebKit(timeout: timeout) { (finish: @escaping @MainActor (Result<String?, Error>) -> Void) in
            callAsyncJavaScript(script, arguments: arguments, in: nil, in: .defaultClient) { result in
                finish(result.map { $0 as? String })
            }
        }
    }

    /// ページの関数が受け取って反映したら true を返す呼び出し。古い要求として断られたら false。
    func runScriptApplied(_ script: String, arguments: [String: Any]) async throws -> Bool {
        try await waitForWebKit { (finish: @escaping @MainActor (Result<Bool, Error>) -> Void) in
            callAsyncJavaScript(script, arguments: arguments, in: nil, in: .defaultClient) { result in
                finish(result.map { $0 as? Bool == true })
            }
        }
    }

    // Shikiは文法を登録した後、構文に初めて当たったときに正規表現をコンパイルする。
    nonisolated static let frequentSources = [
        ("tsx", #"import type { ReactNode } from "react";"#),
        ("tsx", "type CardProps = { children: ReactNode; active?: boolean };"),
        ("tsx", #"const Card = ({ children }: CardProps) => <section className="card">{children}</section>;"#),
        ("swift", """
            @MainActor struct Page {
                let title: String
                func label(_ index: Int) -> String { return title + String(index) }
            }
            """),
        ("typescript", "export interface Page { title: string; id: number }"),
        ("javascript", "export const title = (page) => page.title;"),
        ("json", #"{"pages": [1, true, null]}"#),
        ("yaml", "pages:\n  - title: Preview"),
        ("toml", "[page]\ntitle = \"Preview\""),
        ("markdown", "# **Preview**\n- [link](file)"),
        ("shellscript", #"if test -n "$title"; then echo "$title"; fi"#),
    ]

    func warmUp(language: String, sample: String) async throws {
        // 固定の短いサンプルだけは、初回の正規表現コンパイルで行の解析を打ち切らない。
        try await runScript("await previewSyntax.tokens(source, language, 0)", arguments: ["language": language, "source": sample])
    }

    func prepareIfNeeded() async throws {
        if ready { return }
        if let preparation { return try await preparation.value }
        let task = Task { try await prepare() }
        preparation = task
        defer { preparation = nil }
        try await task.value
    }

    nonisolated static func resource(_ name: String) throws -> String {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Resources").appending(component: name)
        return try String(contentsOf: Bundle.main.url(forResource: name, withExtension: nil) ?? source, encoding: .utf8)
    }

    private func prepare() async throws {
        if Self.networkRules == nil {
            try await waitForWebKit { finish in
                WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "TsuzuraLocalPreview",
                                                                        encodedContentRuleList: Self.rulesJSON) { rules, error in
                    if let rules {
                        Self.networkRules = rules
                        finish(.success(()))
                    } else { finish(.failure(error ?? URLError(.cannotDecodeContentData))) }
                }
            }
        }
        try Task.checkCancellation()
        let (sources, stylesheet) = try await FileIO.run { [content] in
            Result {
                if let base = content.gitResource {
                    return ([try Self.resource(base + ".min.js")], try Self.resource(base + ".css"))
                }
                let names = ["markdown-it.min.js", "shiki.min.js", "markdown-mermaid.min.js", "markdown-preview.js"]
                return (try names.map(Self.resource), try Self.resource("markdown-preview.css"))
            }
        }.get()
        let scripts = configuration.userContentController
        scripts.removeAllUserScripts()
        scripts.removeAllContentRuleLists()
        guard let rules = Self.networkRules else { throw URLError(.cannotDecodeContentData) }
        scripts.add(rules)
        for source in sources {
            scripts.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd,
                                               forMainFrameOnly: true, in: .defaultClient))
        }
        // mermaidの図は、PeleのSVGをデータURLの `<img>` で出す。文書の画像はスキームのURLだけを使う。
        let imageSource = switch content {
        case .preview: "tsuzura-image: data:"
        case .gitDiff: "\(GitImageRequest.scheme): data:"
        // 作者の画像はSwiftが読んで縮めたものだけを渡す。ページから外へは読みに行かない。
        case .gitGraph: "\(GitAuthorImages.scheme):"
        }
        let html = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src \(imageSource); style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <style>\(palette(.aqua))
        @media (prefers-color-scheme: dark) { \(palette(.darkAqua)) }
        \(stylesheet)</style></head><body></body></html>
        """
        defer { pageLoad = nil; pageNavigation = nil }
        try await waitForWebKit { finish in
            pageLoad = finish
            pageNavigation = loadHTMLString(html, baseURL: nil)
        }
        let fonts = PaneFont.settings
        if fontTargets.contains(where: { fonts[$0] != nil }) { try await applyFonts() }
        ready = true
        // ページへ渡している間に設定が替わっていたら、替わったあとの値を渡し直す。
        if fonts != PaneFont.settings { refreshFonts() }
    }

    // 1回の設定の変更で、箇所ごとに通知が届く。まとめて1回だけページへ渡す。
    private var fontsPending = false
    @objc private func refreshFonts() {
        guard ready, !fontsPending else { return }
        fontsPending = true
        Task {
            fontsPending = false
            try? await applyFonts()
        }
    }

    private var fontTargets: [TsuzuraConfig.FontTarget] {
        switch content {
        case .preview: [.preview, .markdown]
        case .gitDiff: [.gitDiff, .gitSidebar, .markdown]
        case .gitGraph: [.gitGraph]
        }
    }

    /// フォントを変えたときに位置を保つ、縦にスクロールする要素。
    private var scrollPanels: String {
        switch content {
        case .preview: "html"
        case .gitDiff: ".body, .side-scroll"
        case .gitGraph: ".history-list"
        }
    }

    // 設定値をHTMLやスクリプトに埋め込まず、ページが使う分だけを引数で渡す。
    private func applyFonts() async throws {
        var fonts: [String: [String: Any]] = [:]
        for target in fontTargets {
            let setting = PaneFont.settings[target]
            var values: [String: Any] = [:]
            values["families"] = setting?.families ?? []
            values["size"] = setting?.size
            fonts[target.rawValue] = values
        }
        try await runScript("""
            // 文字の大きさが変わると、同じスクロール量でも見えている行がずれる。
            // 選んだ行が見えていればその行を、見えていなければ表示範囲の先頭の要素を、同じ高さに残す。
            const kept = Array.from(document.querySelectorAll(panels)).map(panel => {
                const bounds = () => {
                    if (panel === document.scrollingElement) return { top: 0, bottom: innerHeight, scale: 1 };
                    const { top, bottom, height } = panel.getBoundingClientRect();
                    return { top, bottom, scale: height / panel.offsetHeight || 1 };
                };
                const { top, bottom } = bounds();
                const visible = rect => rect.height > 0 && rect.bottom > top && rect.top < bottom;
                const chosen = panel.querySelector(".history-row[aria-current=true], .file.on, .dir.on");
                const selected = chosen && visible(chosen.getBoundingClientRect()) ? chosen : null;
                const scrolled = panel.scrollTop > 0;
                let row = selected;
                if (!row && scrolled) {
                    for (let next = panel; next;) {
                        row = next;
                        next = Array.from(row.children).find(child => visible(child.getBoundingClientRect()));
                    }
                }
                if (!row || row === panel) return () => {};
                const before = row.getBoundingClientRect();
                const above = Math.max(0, top - before.top) / before.height;
                const offset = Math.max(0, before.top - top);
                return () => {
                    if (!row.isConnected) return;
                    const now = bounds();
                    const after = row.getBoundingClientRect();
                    let move = scrolled ? after.top + after.height * above - offset - now.top : 0;
                    if (selected) move = Math.max(move, after.bottom - now.bottom);
                    panel.scrollTop += move / now.scale;
                };
            });
            const style = document.documentElement.style;
            for (const [name, {families, size}] of Object.entries(fonts)) {
                style.setProperty("--" + name + "-family", families.map(f => JSON.stringify(f)).join(", "));
                style.setProperty("--" + name + "-size", size ? size + "px" : "");
            }
            if (fonts.git_diff) gitDiff.fontSize(fonts.git_diff.size);
            await null; // ソース差分のVueの描き直しを待つ。
            for (const restore of kept) restore();
            """, arguments: ["fonts": fonts, "panels": scrollPanels])
    }

    private func palette(_ name: NSAppearance.Name) -> String {
        let git = content.gitResource != nil
        let colors: [(String, NSColor)] = git ? [
            ("tsz-list", PaneStyle.list), ("tsz-preview", PaneStyle.preview),
            ("tsz-divider", PaneStyle.tabDivider), ("tsz-inactive", PaneStyle.inactiveCursor),
            ("tsz-cursor", PaneStyle.cursor), ("tsz-on-cursor", .white),
            ("tsz-yank", PaneStyle.yank),
            ("tsz-text", .labelColor), ("tsz-secondary", .secondaryLabelColor),
            ("tsz-dim", PaneStyle.gitDim), ("tsz-blank", PaneStyle.gitBlank),
            // 描画差分はMarkdownプレビューと同じ名前の色で描く(markdown-preview.css の markdown-tokens)。
            ("secondary", .secondaryLabelColor), ("inset", PaneStyle.inactiveCursor),
            ("border", PaneStyle.divider), ("link", .linkColor), ("background", PaneStyle.list),
        ] : [
            ("background", PaneStyle.preview), ("text", .labelColor), ("secondary", .secondaryLabelColor),
            ("inset", PaneStyle.inactiveCursor), ("border", PaneStyle.divider), ("link", .linkColor),
            ("match", PaneStyle.selection),
            // mermaidの図は描画差分と同じ色で描く(markdown/mermaid.ts の PREVIEW_PELE_TOKENS)。
            ("mermaid-line", PaneStyle.tabDivider), ("mermaid-dim", PaneStyle.gitDim),
        ]
        var properties = git ? "color-scheme:\(name == .darkAqua ? "dark" : "light");" : ""
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
            for (key, color) in colors {
                guard var rgb = color.usingColorSpace(.sRGB) else { continue }
                // レーンの線と丸が重なる箇所でも同じ濃さにするため、ラベル色は一覧の背景に合成する。
                if git, rgb.alphaComponent < 1, let bg = PaneStyle.list.usingColorSpace(.sRGB) {
                    let a = rgb.alphaComponent
                    rgb = NSColor(srgbRed: rgb.redComponent * a + bg.redComponent * (1 - a),
                                  green: rgb.greenComponent * a + bg.greenComponent * (1 - a),
                                  blue: rgb.blueComponent * a + bg.blueComponent * (1 - a), alpha: 1)
                }
                properties += "--\(key):rgba(\(Int((rgb.redComponent * 255).rounded())),"
                    + "\(Int((rgb.greenComponent * 255).rounded())),\(Int((rgb.blueComponent * 255).rounded())),"
                    + "\(rgb.alphaComponent));"
            }
        }
        return ":root{\(properties)}"
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        pageLoad != nil && action.targetFrame?.isMainFrame == true && action.navigationType == .other
            && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === pageNavigation else { return }
        pageLoad?(.success(()))
        pageLoad = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard navigation === pageNavigation else { return }
        finishLoading(with: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard navigation === pageNavigation else { return }
        finishLoading(with: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishLoading(with: URLError(.cannotLoadFromNetwork))
        processTerminated?()
    }

    private func finishLoading(with error: Error) {
        ready = false
        pageLoad?(.failure(error))
        pageLoad = nil
    }
}

// 描画差分の画像。Markdownプレビューと同じくスキームのハンドラーで渡し、通信の遮断は外さない。
@MainActor
private final class GitImageHandler: NSObject, WKURLSchemeHandler {
    private var reads: [ObjectIdentifier: Task<Void, Never>] = [:]
    var load: ((GitImageRequest) async -> Data?)?

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let request = GitImageRequest(url),
              let type = request.candidates.first.flatMap({ UTType(filenameExtension: ($0 as NSString).pathExtension) }),
              type.conforms(to: .image), let mime = type.preferredMIMEType, let load else {
            task.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let id = ObjectIdentifier(task)
        reads[id] = Task {
            defer { reads[id] = nil }
            let data = await load(request)
            guard !Task.isCancelled else { return }
            guard let data else {
                task.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            // 画像の差分の強調はキャンバスで画素を読む。ページの外のスキームなので、CORSを許して汚さない。
            // 許すのは画像の中身だけで、通信の遮断はそのまま。
            let headers = ["Content-Type": mime, "Content-Length": String(data.count), "Access-Control-Allow-Origin": "*"]
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)
                ?? URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil)
            task.didReceive(response)
            task.didReceive(data)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        reads.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }
}

// コミットグラフの作者の画像。読み込みと縮める処理は `GitAuthorImages` が済ませているので、ここは引くだけ。
@MainActor
private final class AuthorImageHandler: NSObject, WKURLSchemeHandler {
    var load: ((URL) -> Data?)?
    private static let layers = ["git-loading-back", "git-loading-sparrow", "git-loading-front"].map {
        try? Data(contentsOf: GitLoadingView.artworkURL($0))
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { task.didFailWithError(URLError(.badURL)); return }
        let layer = Self.layers.indices.first { url.absoluteString == "tsuzura-avatar://loading/\($0)" }
        let mime = layer == nil ? "image/png" : "image/webp"
        guard let data = layer.map({ Self.layers[$0] }) ?? load?(url) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let headers = ["Content-Type": mime, "Content-Length": String(data.count)]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)
            ?? URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil)
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

@MainActor
private final class PreviewImageHandler: NSObject, WKURLSchemeHandler {
    private var reads: [ObjectIdentifier: Task<Void, Never>] = [:]
    var lookup: MarkdownImageLookup?

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, url.host == "local",
              let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
              let mime = type.preferredMIMEType else {
            task.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let id = ObjectIdentifier(task)
        reads[id] = Task { [lookup] in
            defer { reads[id] = nil }
            let file = URL(filePath: url.path, directoryHint: .notDirectory)
            let resolved: URL
            if let lookup, url.query == "wiki" {
                resolved = await lookup.resolve(file, as: .wiki)
            } else if let lookup, url.query?.hasPrefix("site=") == true {
                resolved = await lookup.resolve(file, as: .site)
            } else {
                resolved = file
            }
            guard !Task.isCancelled else { return }
            let image = await FileIO.run { () -> (FileHandle, Int)? in
                let fd = open(resolved.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
                guard fd >= 0 else { return nil }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                var info = stat(), volume = statfs()
                guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                      fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else { return nil }
                return (handle, Int(info.st_size))
            }
            guard !Task.isCancelled else { return }
            guard let (handle, size) = image else {
                task.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: size, textEncodingName: nil))
            var remaining = size
            while remaining > 0 {
                let count = min(256 * 1024, remaining)
                let data = await FileIO.run { try? handle.read(upToCount: count) }
                guard !Task.isCancelled else { return }
                guard let data, !data.isEmpty else {
                    task.didFailWithError(URLError(.cannotDecodeContentData))
                    return
                }
                task.didReceive(data)
                remaining -= data.count
            }
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        reads.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }
}
