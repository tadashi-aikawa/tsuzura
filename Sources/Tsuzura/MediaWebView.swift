import AppKit
import TsuzuraCore
import WebKit

/// Quick Lookのビューが描けないWebM・GLB・SVGを描く。
/// WebMはWebKitの動画の表示、SVGは `<img>`、GLBは `Resources/model-view.min.js` のthree.jsで描く。
@MainActor
final class MediaWebView: WKWebView, WKNavigationDelegate, WKScriptMessageHandler {
    enum Content { case video, image, model }

    private let file: URL
    private let content: Content
    /// WebMを読み込んだら再生を始めるか。3Dモデルの動きは音が無いので、いつも始める。
    private var autoplay: Bool
    var failed: (() -> Void)?

    /// WebMはファイルをそのまま開き、ほかはファイルを読み込むページを開く。
    private var page: URL { content == .video ? file : MediaFileHandler.page }

    init(url: URL, content: Content, autoplay: Bool, fileSystem: any FileSystem) {
        file = url
        self.autoplay = autoplay
        self.content = content
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        // 動画と画像のページにスクリプトは要らない。
        config.defaultWebpagePreferences.allowsContentJavaScript = content == .model
        if content != .video {
            let handler = MediaFileHandler(file: url, showsModel: content == .model, fileSystem: fileSystem)
            config.setURLSchemeHandler(handler, forURLScheme: MediaFileHandler.scheme)
        }
        super.init(frame: .zero, configuration: config)
        navigationDelegate = self
        allowsLinkPreview = false
        underPageBackgroundColor = PaneStyle.list
        // ドロップされたファイルのページへ移らないようにする。
        unregisterDraggedTypes()
        if content != .image {
            config.userContentController.add(WeakMessageHandler(self), contentWorld: world, name: "failed")
        }
    }

    /// three.jsのページは、自分のスクリプトから失敗を知らせる。WebMではアプリのスクリプトだけが動く。
    private var world: WKContentWorld { content == .model ? .page : .defaultClient }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) { menu.removeAllItems() }

    func start() {
        if content == .video { loadFileURL(file, allowingReadAccessTo: file) } else { load(URLRequest(url: page)) }
    }

    func togglePlayback() {
        switch content {
        case .video: run("const v = document.querySelector('video'); if (v) v.paused ? v.play() : v.pause()")
        case .model: run("modelView.toggle()")
        case .image: break
        }
    }

    func pause() {
        // 読み込みの途中なら動画はまだ無い。読み込んだあとに裏で鳴り始めないようにする。
        autoplay = false
        if content == .video { run("document.querySelector('video')?.pause()") }
    }

    func stop() {
        failed = nil
        stopLoading()
        navigationDelegate = nil
        configuration.userContentController.removeAllScriptMessageHandlers()
        // 閉じたあとに音が残らないよう、ページごと捨てる。
        loadHTMLString("", baseURL: nil)
    }

    private func run(_ script: String) {
        // 再生のPromiseを返すと、結果を値へ変換できずに失敗と扱われる。
        callAsyncJavaScript(script + "; return null", in: nil, in: world)
    }

    /// 読み込めない動画と画像でも、ページの読み込みは成功する。
    private func checkContent() {
        let script: String
        switch content {
        case .model: return
        case .image: script = "await document.querySelector('img').decode(); return true"
        case .video: script = """
            const video = document.querySelector("video");
            if (!video) return false;
            // WebKitはこのクラスに最小の幅700 pxを `!important` で付ける。残すと、狭いペインで右端がはみ出す。
            video.classList.remove("media-document");
            video.style.cssText = "position: fixed; inset: 0; margin: 0; width: 100%; height: 100%; object-fit: contain";
            // 読み込みのあと、再生の途中で壊れたデータに当たることもある。
            video.addEventListener("error", () => webkit.messageHandlers.failed.postMessage(null));
            // 動画のページは、再生を制限する設定でも自分で再生を始める。
            if (!\(autoplay)) video.pause();
            return !video.error;
            """
        }
        callAsyncJavaScript(script, in: nil, in: world) { [weak self] result in
            if (try? result.get()) as? Bool != true { self?.failed?() }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.navigationType == .other && action.request.url == page ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { checkContent() }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        // 動画の表示へ引き継ぐと、WebKitはページの読み込みを中断したと知らせる。
        let error = error as NSError
        if content == .video, error.domain == "WebKitErrorDomain", error.code == 204 { checkContent() } else { failed?() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed?() }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed?() }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { failed?() }

    /// `WKUserContentController` はハンドラーを強く持つので、ビューが残り続けないようにする。
    private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
        weak var target: MediaWebView?
        init(_ target: MediaWebView) { self.target = target }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(controller, didReceive: message)
        }
    }
}

/// ページと、表示するファイルだけを渡す。3Dモデルではスクリプトも渡す。
/// ファイルが指すほかのファイルと通信先は、CSPと合わせて読ませない。
@MainActor
private final class MediaFileHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "tsuzura-media"
    static let page = URL(string: scheme + "://view/")!
    private let file: URL
    private let showsModel: Bool
    private let fileSystem: any FileSystem
    private var reads: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(file: URL, showsModel: Bool, fileSystem: any FileSystem) {
        self.file = file
        self.showsModel = showsModel
        self.fileSystem = fileSystem
    }

    private nonisolated static func html(policy: String, style: String, body: String) -> Data {
        Data("""
            <!doctype html><html><head><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; \(policy); style-src 'unsafe-inline'; \
            base-uri 'none'; form-action 'none'">
            <style>html, body { margin: 0; height: 100%; overflow: hidden } \(style)</style></head><body>\(body)</body></html>
            """.utf8)
    }

    private nonisolated static let modelPage = html(
        policy: "script-src tsuzura-media:; connect-src tsuzura-media: blob:; img-src blob: data:",
        style: ":root { color-scheme: light dark } body { background: light-dark(#ffffff, #1e1e1e) } canvas { display: block }",
        body: "<script src=\"model-view.min.js\"></script>")

    /// 背景の無い図は黒い線と文字が多いので、ダークモードでも白い背景に描く。
    private nonisolated static let imagePage = html(
        policy: "img-src tsuzura-media:",
        style: "body { background: #ffffff } img { display: block; width: 100%; height: 100%; object-fit: contain }",
        body: "<img src=\"file\">")

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { task.didFailWithError(URLError(.badURL)); return }
        let id = ObjectIdentifier(task)
        reads[id] = Task { [file, showsModel, fileSystem] in
            defer { reads[id] = nil }
            let content: (Data, String)? = await FileIO.run {
                switch url.path {
                case "/": (showsModel ? Self.modelPage : Self.imagePage, "text/html")
                case "/model-view.min.js" where showsModel:
                    (try? WebPreview.resource("model-view.min.js")).map { (Data($0.utf8), "text/javascript") }
                case "/file":
                    (try? fileSystem.readRegularFile(file)).map { ($0, showsModel ? "model/gltf-binary" : "image/svg+xml") }
                default: nil
                }
            }
            guard !Task.isCancelled else { return }
            guard let (data, mime) = content else { task.didFailWithError(URLError(.fileDoesNotExist)); return }
            let headers = ["Content-Type": mime, "Content-Length": String(data.count)]
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)
                ?? URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: "utf-8")
            task.didReceive(response)
            task.didReceive(data)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        reads.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }
}
