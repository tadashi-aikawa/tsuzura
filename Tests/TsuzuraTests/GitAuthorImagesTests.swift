import AppKit
import Testing
import WebKit
@testable import Tsuzura
@testable import TsuzuraCore

/// 作者の画像の読み込みを、テストが1件ずつ返す。
private final class HeldFetch: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [(source: GitAuthorFaces.Source, reply: CheckedContinuation<Data?, Never>)] = []
    private var requested: [GitAuthorFaces.Source] = []

    var waiting: [GitAuthorFaces.Source] { lock.withLock { pending.map(\.source) } }
    var calls: [GitAuthorFaces.Source] { lock.withLock { requested } }

    func fetch(_ source: GitAuthorFaces.Source) async -> Data? {
        await withCheckedContinuation { reply in
            lock.withLock {
                requested.append(source)
                pending.append((source, reply))
            }
        }
    }

    func answer(_ source: GitAuthorFaces.Source, _ data: Data?) {
        let reply = lock.withLock { () -> CheckedContinuation<Data?, Never>? in
            guard let i = pending.firstIndex(where: { $0.source == source }) else { return nil }
            return pending.remove(at: i).reply
        }
        reply?.resume(returning: data)
    }

    func answerAll(_ data: Data?) {
        for source in waiting { answer(source, data) }
    }
}

private func png(width: Int, height: Int, red: CGFloat = 0.8) throws -> Data {
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                               bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSColor(red: red, green: 0.3, blue: 0.2, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    NSGraphicsContext.restoreGraphicsState()
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

/// URLの取得の応答をパスで決める。通信はしない。
private final class StubImageServer: URLProtocol {
    static let image = Data([0x89, 0x50, 0x4e, 0x47, 1, 2, 3])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let client else { return }
        func respond(_ status: Int, _ headers: [String: String] = [:], _ body: Data = Data()) {
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: body)
            client.urlProtocolDidFinishLoading(self)
        }
        func redirect(_ target: String) {
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target])!
            client.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
        }
        switch url.path {
        case "/ok": respond(200, [:], Self.image)
        case "/missing": respond(404, [:], Self.image)
        // 宣言した大きさだけで断る。本文は読まない
        case "/declared": respond(200, ["Content-Length": String(GitAuthorImageLoader.byteLimit + 1)], Self.image)
        // 大きさを宣言せずに上限を超える
        case "/large": respond(200, [:], Data(count: GitAuthorImageLoader.byteLimit + 1))
        case "/to-https": redirect("https://example.com/ok")
        case "/to-http": redirect("http://example.com/ok")
        case "/hang": break
        default: respond(500)
        }
    }
}

private func pixelSize(_ data: Data) throws -> (Int, Int) {
    let image = try #require(NSBitmapImageRep(data: data))
    return (image.pixelsWide, image.pixelsHigh)
}

@MainActor struct GitAuthorImagesTests {
    private static let sources = (0..<6).map { GitAuthorFaces.Source.file("/faces/\($0).png") }
    private static func faces(_ sources: [GitAuthorFaces.Source] = sources) -> GitAuthorFaces {
        GitAuthorFaces(sources.enumerated().map { .init(key: .name("作者\($0.offset)"), image: $0.element) })
    }

    @Test func imagesLoadAfterTheFirstGitViewFourAtATime() async throws {
        let held = HeldFetch()
        let images = GitAuthorImages(fetch: held.fetch)
        images.configure(Self.faces())
        // Gitビューが読み込むまで読まない
        try await Task.sleep(for: .milliseconds(50))
        #expect(held.calls.isEmpty)
        images.start()
        try await waitFor { held.waiting.count == 4 }
        try await Task.sleep(for: .milliseconds(50))
        // 4件は同時に読み始めるので、届く順は決まらない
        #expect(Set(held.calls) == Set(Self.sources.prefix(4)) && held.calls.count == 4)
        held.answer(Self.sources[1], try png(width: 8, height: 8))
        try await waitFor { held.calls.count == 5 && held.waiting.count == 4 }
        try await waitFor { images.urls == ["1": "tsuzura-avatar://f/1-1"] }
        #expect(images.data(for: URL(string: "tsuzura-avatar://f/1-1")!) != nil)
        // 世代の違うURL、ほかのホスト、読めていない画像には返さない
        #expect(images.data(for: URL(string: "tsuzura-avatar://f/1-2")!) == nil)
        #expect(images.data(for: URL(string: "tsuzura-avatar://x/1-1")!) == nil)
        #expect(images.data(for: URL(string: "tsuzura-avatar://f/0-1")!) == nil)
        #expect(images.data(for: URL(string: "tsuzura-avatar://f/1-1/x")!) == nil)
        held.answerAll(nil)
        try await waitFor { held.calls.count == 6 }
        held.answerAll(nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(images.urls.keys.sorted() == ["1"])
        #expect(held.waiting.isEmpty)
    }

    @Test func refreshRereadsFailuresAndFilesButKeepsWebImages() async throws {
        let held = HeldFetch()
        let images = GitAuthorImages(fetch: held.fetch)
        let file = GitAuthorFaces.Source.file("/faces/jinrai.png")
        let web = GitAuthorFaces.Source.url(URL(string: "https://example.com/neo.png")!)
        let broken = GitAuthorFaces.Source.url(URL(string: "https://example.com/broken.png")!)
        images.launch(with: Self.faces([file, web, broken]))
        // 始める前のアクティブ化では読まない
        images.refresh()
        try await Task.sleep(for: .milliseconds(30))
        #expect(held.calls.isEmpty)
        images.start()
        try await waitFor { held.waiting.count == 3 }
        let red = try png(width: 8, height: 8)
        held.answer(file, red)
        held.answer(web, red)
        held.answer(broken, nil)
        try await waitFor { images.urls.count == 2 && held.waiting.isEmpty }
        let before = images.urls

        images.refresh()
        try await waitFor { held.waiting.count == 2 }
        #expect(Set(held.waiting) == [file, broken])
        // ファイルの読み直しの間も、読めている画像は出したまま
        #expect(images.urls == before)
        // 同じ画像なら世代を進めない
        held.answer(file, red)
        held.answer(broken, nil)
        try await waitFor { held.waiting.isEmpty }
        try await Task.sleep(for: .milliseconds(30))
        #expect(images.urls == before)

        images.refresh()
        try await waitFor { held.waiting.count == 2 }
        held.answer(file, try png(width: 8, height: 8, red: 0.1))
        held.answer(broken, red)
        try await waitFor { images.urls.count == 3 }
        #expect(images.urls["0"] != before["0"] && images.urls["1"] == before["1"])
        #expect(held.calls.filter { $0 == web }.count == 1)

        // ファイルが消えたら頭文字に戻す
        images.refresh()
        try await waitFor { held.waiting == [file] }
        held.answer(file, nil)
        try await waitFor { images.urls["0"] == nil }
    }

    @Test func reconfiguringDropsResultsOfTheOldSettings() async throws {
        let held = HeldFetch()
        let images = GitAuthorImages(fetch: held.fetch)
        let old = GitAuthorFaces.Source.file("/faces/old.png")
        let new = GitAuthorFaces.Source.file("/faces/new.png")
        images.configure(Self.faces([old]))
        images.start()
        try await waitFor { held.waiting == [old] }
        images.configure(Self.faces([new]))
        try await waitFor { held.waiting.contains(new) }
        held.answer(old, try png(width: 8, height: 8))
        try await Task.sleep(for: .milliseconds(50))
        #expect(images.urls.isEmpty)
        held.answer(new, try png(width: 8, height: 8))
        try await waitFor { images.urls == ["0": "tsuzura-avatar://f/0-1"] }
        // 同じ設定を渡し直しても読み直さない
        images.configure(Self.faces([new]))
        try await Task.sleep(for: .milliseconds(30))
        #expect(held.calls.count == 2 && !images.urls.isEmpty)
    }

    @Test func thumbnailsKeepTheShortSideAtSixtyFourPixels() throws {
        let wide = try #require(GitAuthorImageLoader.thumbnail(try png(width: 300, height: 120)))
        #expect(try pixelSize(wide) == (160, 64))
        let tall = try #require(GitAuthorImageLoader.thumbnail(try png(width: 100, height: 400)))
        #expect(try pixelSize(tall) == (64, 256))
        // 小さい画像は拡大しない
        let small = try #require(GitAuthorImageLoader.thumbnail(try png(width: 20, height: 20)))
        #expect(try pixelSize(small) == (20, 20))
        #expect(GitAuthorImageLoader.thumbnail(Data("not an image".utf8)) == nil)
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10"/></svg>"#
        #expect(GitAuthorImageLoader.thumbnail(Data(svg.utf8)) == nil)
        // 画素の多すぎる画像は縮めない
        #expect(GitAuthorImageLoader.thumbnail(try png(width: 300, height: 120), pixelLimit: 300 * 120 - 1) == nil)
        #expect(GitAuthorImageLoader.thumbnail(try png(width: 300, height: 120), pixelLimit: 300 * 120) != nil)
    }

    @Test func downloadsAcceptOnlySmallSuccessfulHTTPSResponses() async throws {
        // 上限は描画差分の画像とそろえた値。試験は値を差し替えて測るので、値そのものもここで固定する
        #expect(GitAuthorImageLoader.byteLimit == 4 << 20 && GitAuthorImageLoader.timeout == 10)
        let session = GitAuthorImageLoader.makeSession(timeout: 0.5, protocols: [StubImageServer.self])
        func get(_ path: String) async -> Data? {
            await GitAuthorImageLoader.download(URL(string: "https://example.com\(path)")!, session: session)
        }
        #expect(await get("/ok") == StubImageServer.image)
        #expect(await get("/missing") == nil)
        #expect(await get("/declared") == nil)
        #expect(await get("/large") == nil)
        // 転送先も https に限る
        #expect(await get("/to-https") == StubImageServer.image)
        #expect(await get("/to-http") == nil)
        // 応答が無ければ打ち切る
        let clock = ContinuousClock()
        let start = clock.now
        #expect(await get("/hang") == nil)
        #expect(start.duration(to: clock.now) < .seconds(5))
    }

    @Test func filesAreReadOnlyWhenTheyAreSmallRegularFiles() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let face = root.appending(component: "face.png")
        try png(width: 120, height: 120).write(to: face)
        let link = root.appending(component: "link.png")
        try manager.createSymbolicLink(at: link, withDestinationURL: face)
        let large = root.appending(component: "large.png")
        try Data(count: GitAuthorImageLoader.byteLimit + 1).write(to: large)
        let fifo = root.appending(component: "fifo")
        #expect(mkfifo(fifo.path, 0o600) == 0)

        let bytes = try Data(contentsOf: face)
        #expect(GitAuthorImageLoader.readFile(face.path) == bytes)
        #expect(GitAuthorImageLoader.readFile(link.path) != nil)
        #expect(GitAuthorImageLoader.readFile(large.path) == nil)
        #expect(GitAuthorImageLoader.readFile(root.path) == nil)
        #expect(GitAuthorImageLoader.readFile(root.appending(component: "missing.png").path) == nil)
        // 名前付きパイプでは待たない
        #expect(GitAuthorImageLoader.readFile(fifo.path) == nil)
        let loaded = try #require(await GitAuthorImageLoader.load(.file(face.path)))
        #expect(try pixelSize(loaded) == (64, 64))
        #expect(await GitAuthorImageLoader.load(.file(large.path)) == nil)
    }
}

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor struct GitAuthorFacesViewTests {
    private struct Row: Equatable {
        let author: String
        let face: String
        let source: String
        let loaded: Bool
    }

    private func rows(_ view: GitView) async throws -> [Row] {
        let script = """
        JSON.stringify([...document.querySelectorAll('.history-row[data-hash]')].map(row => {
          const face = row.querySelector('.face');
          return { author: row.querySelector('.author-name').textContent,
                   face: face ? (face.tagName === 'IMG' ? 'img' : face.textContent) : '',
                   source: face?.getAttribute('src') ?? '',
                   loaded: face?.tagName === 'IMG' ? face.complete && face.naturalWidth > 0 : false };
        }))
        """
        let json = try #require(try await view.web.evaluateJavaScript(script) as? String)
        let values = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        return values.map { Row(author: $0["author"] as? String ?? "", face: $0["face"] as? String ?? "",
                                source: $0["source"] as? String ?? "", loaded: $0["loaded"] as? Bool ?? false) }
    }

    /// 名前の左端。画像の有無にかかわらず、どの行でもそろう。
    private func nameColumns(_ view: GitView) async throws -> Set<Int> {
        let script = "[...document.querySelectorAll('.history-row[data-hash] .author-name')].map(e => Math.round(e.getBoundingClientRect().left)).join(',')"
        let value = try #require(try await view.web.evaluateJavaScript(script) as? String)
        return Set(value.split(separator: ",").compactMap { Int($0) })
    }

    @Test func facesShowImagesForConfiguredAuthorsAndInitialsForOthers() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try git(root, "commit", "--allow-empty", "-qm", "迅雷の", "--author=迅雷 <Jinrai@owlery.local>")
            try git(root, "commit", "--allow-empty", "-qm", "ネオの", "--author=ネオ <neo@owlery.local>")
            let view = try await openGraph(browser, window)
            // 設定が無ければ列を出さず、今の並びのまま
            #expect(try await rows(view).allSatisfy { $0.face.isEmpty })
            let plainColumns = try await nameColumns(view)

            let face = root.appending(component: "face.png")
            try png(width: 90, height: 60).write(to: face)
            let held = HeldFetch()
            let images = GitAuthorImages(fetch: held.fetch)
            images.configure(GitAuthorFaces([
                .init(key: .email("jinrai@owlery.local"), image: .file(face.path)),
                .init(key: .name("ネオ"), image: .file(root.appending(component: "missing.png").path)),
            ]))
            let faced = GitView(reader: view.reader, authors: images)
            faced.frame = view.bounds
            view.addSubview(faced)
            defer { faced.stop(); faced.removeFromSuperview() }
            faced.reload()
            await faced.loading?.value
            try #require(!faced.web.isHidden, "\(faced.statusMessage)")
            // 画像を待たずにグラフを描き、読めるまでは頭文字を出す
            #expect(held.waiting.count == 2)
            #expect(try await rows(faced).map(\.face) == ["ネ", "迅", "テ", "テ"])
            let columns = try await nameColumns(faced)
            #expect(columns.count == 1 && columns != plainColumns)

            // 読めた画像だけを差し替える。ページは通信を遮断したまま、スキームから読む
            held.answer(.file(face.path), await GitAuthorImageLoader.load(.file(face.path)))
            held.answer(.file(root.appending(component: "missing.png").path), nil)
            try await waitFor { try await rows(faced).contains { $0.loaded } }
            let shown = try await rows(faced)
            #expect(shown.map(\.face) == ["ネ", "img", "テ", "テ"])
            #expect(shown[1].source == "tsuzura-avatar://f/0-1" && shown[1].loaded)
            #expect(try await nameColumns(faced) == columns)
            // 選んだ行や自動更新でも残る
            faced.move(by: 1)
            await faced.drawing?.value
            faced.reload(automatically: true)
            await faced.loading?.value
            #expect(try await rows(faced)[1].loaded)
        }
    }

    @Test func settingsArrivingAfterTheGraphAddTheColumn() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let view = try await openGraph(browser, window)
            let held = HeldFetch()
            let images = GitAuthorImages(fetch: held.fetch)
            let faced = GitView(reader: view.reader, authors: images)
            faced.frame = view.bounds
            view.addSubview(faced)
            defer { faced.stop(); faced.removeFromSuperview() }
            faced.reload()
            await faced.loading?.value
            #expect(try await rows(faced).allSatisfy { $0.face.isEmpty })
            // 起動時に設定が届くより先にGitビューを描いた。届いたら読み直して列を出す
            let face = root.appending(component: "face.png")
            try png(width: 40, height: 40).write(to: face)
            images.configure(GitAuthorFaces([.init(key: .name("テスト"), image: .file(face.path))]))
            try await waitFor { try await rows(faced).allSatisfy { $0.face == "テ" } }
            held.answer(.file(face.path), await GitAuthorImageLoader.load(.file(face.path)))
            try await waitFor { try await rows(faced).allSatisfy { $0.loaded } }
            // 設定を空にしたら列を外す
            images.configure(GitAuthorFaces())
            try await waitFor { try await rows(faced).allSatisfy { $0.face.isEmpty } }
            // 当たる作者がいない設定でも、画像を読み終えるのを待たずに頭文字の列を出す
            images.configure(GitAuthorFaces([.init(key: .name("ほかの人"), image: .file(face.path + ".other"))]))
            try await waitFor { try await rows(faced).allSatisfy { $0.face == "テ" } }
            #expect(held.waiting == [.file(face.path + ".other")])
            held.answerAll(nil)
        }
    }
}
