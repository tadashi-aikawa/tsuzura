import AppKit
import ImageIO
import TsuzuraCore
import UniformTypeIdentifiers

/// Gitビューのコミットグラフの作者の画像。設定の `[[git.authors]]` の画像を読み、全タブのGitビューで共有する。
/// グラフのページは通信を遮断したまま、`tsuzura-avatar:` のスキームでここから読む。
@MainActor
final class GitAuthorImages {
    static let shared = GitAuthorImages()
    static let scheme = "tsuzura-avatar"
    static let concurrency = 4

    typealias Fetch = @Sendable (GitAuthorFaces.Source) async -> Data?

    private(set) var faces = GitAuthorFaces()
    private enum State: Equatable {
        case idle, loading, failed
        /// 縮めたPNGと、読めたときの世代。URLに世代を入れ、読み直して替わった画像をWebKitの覚えから引かせない。
        case ready(Data, Int)
    }
    private var states: [State] = []
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var queue: [Int] = []
    // 最初のGitビューが読み込むまで読まない。Gitビューを開かない人の起動で通信しない。
    private var started = false
    private var generation = 0
    // 設定を差し替えた回数。差し替える前に始めた読み込みの結果は捨てる。
    private var configuration = 0
    private let fetch: Fetch
    private let views = NSHashTable<GitView>.weakObjects()

    init(fetch: @escaping Fetch = GitAuthorImageLoader.load) {
        self.fetch = fetch
    }

    // 起動時の設定にあったURL。保存しただけで新しい通信を始めないよう、ほかのURLは次の起動まで読まない。
    private var allowed: Set<GitAuthorFaces.Source> = []

    /// 起動時の設定。ここにあるURLだけを、終了するまで読んでよい。
    func launch(with faces: GitAuthorFaces) {
        allowed = Set(faces.sources)
        configure(faces)
    }

    /// 設定が替わった。同じ設定なら何もしない。読めている画像は使い回し、グラフに作者の番号を付け直させる。
    func configure(_ faces: GitAuthorFaces) {
        guard faces != self.faces else { return }
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
        queue = []
        configuration += 1
        let known = Dictionary(uniqueKeysWithValues: zip(self.faces.sources, states))
        self.faces = faces
        // 読みかけは取り消したので、読む前へ戻す。
        states = faces.sources.map { known[$0].flatMap { $0 == .loading ? nil : $0 } ?? .idle }
        // 読めたURLと読めなかったURLは、保存しただけでは読み直さない。
        if started {
            for (i, source) in faces.sources.enumerated() {
                if case .file = source { enqueue(i) } else if states[i] == .idle { enqueue(i) }
            }
        }
        for view in views.allObjects { view.authorFacesConfigured() }
    }

    func register(_ view: GitView) { views.add(view) }

    /// Gitビューがグラフを読み込む。最初の1回だけ、すべての画像を読み始める。
    func start() {
        guard !started else { return }
        started = true
        states.indices.forEach(enqueue)
    }

    /// アプリがアクティブになった。読めなかった画像と、ファイルの画像を読み直す。
    /// 読めているURLの画像は、アプリを終了するまで使い回す。
    func refresh() {
        guard started else { return }
        for i in states.indices where tasks[i] == nil && !queue.contains(i) {
            switch (states[i], faces.sources[i]) {
            case (.failed, _), (.ready, .file): enqueue(i)
            default: break
            }
        }
    }

    /// 読めた画像のURL。キーは画像の番号。読めていない画像は載せず、ページは頭文字を出す。
    var urls: [String: String] {
        var urls: [String: String] = [:]
        for (i, state) in states.enumerated() {
            if case .ready(_, let generation) = state { urls[String(i)] = "\(Self.scheme)://f/\(i)-\(generation)" }
        }
        return urls
    }

    /// スキームのURLの画像。今の世代でなければ nil。
    func data(for url: URL) -> Data? {
        guard url.scheme == Self.scheme, url.host == "f" else { return nil }
        let parts = url.path.dropFirst().split(separator: "-", omittingEmptySubsequences: false)
        guard url.path.hasPrefix("/"), parts.count == 2, let i = Int(parts[0]), let generation = Int(parts[1]),
              states.indices.contains(i), case .ready(let data, generation) = states[i] else { return nil }
        return data
    }

    private func enqueue(_ i: Int) {
        if case .url = faces.sources[i], !allowed.contains(faces.sources[i]) { return }
        if states[i] == .idle { states[i] = .loading }
        queue.append(i)
        pump()
    }

    private func pump() {
        while tasks.count < Self.concurrency, !queue.isEmpty {
            let i = queue.removeFirst()
            let source = faces.sources[i]
            let configuration = configuration
            tasks[i] = Task { [weak self, fetch] in
                let data = await fetch(source)
                guard let self, self.configuration == configuration else { return }
                tasks[i] = nil
                finish(i, data)
                pump()
            }
        }
    }

    private func finish(_ i: Int, _ data: Data?) {
        let next: State
        if let data {
            // 読み直して同じ画像なら世代を進めない。ページの行を描き直さない。
            if case .ready(let current, _) = states[i], current == data { return }
            generation += 1
            next = .ready(data, generation)
        } else {
            next = .failed
        }
        guard next != states[i] else { return }
        // ページへ渡すURLが替わるときだけ知らせる。初めての読み込みに失敗しただけなら、頭文字のままで何も変わらない。
        var shown = false
        if case .ready = states[i] { shown = true }
        if case .ready = next { shown = true }
        states[i] = next
        guard shown else { return }
        for view in views.allObjects { view.authorImagesChanged() }
    }
}

/// 作者の画像を読んで縮める。通信とファイルの読み込みと縮める処理は、どれもメインスレッドの外で行う。
enum GitAuthorImageLoader {
    /// 1枚の上限。描画差分の画像と同じ(parliamentの `IMAGE_BYTES_LIMIT`)。
    static let byteLimit = 4 << 20
    static let timeout: TimeInterval = 10
    /// 縮める前の画素数の上限。小さく圧縮した巨大な画像で、展開に時間とメモリを使わない。
    static let pixelLimit = 40_000_000
    /// 縮めた画像の短い辺。行の18 ptの丸を、3倍の画面でもぼかさずに描ける。
    static let side = 64

    @Sendable static func load(_ source: GitAuthorFaces.Source) async -> Data? {
        let bytes: Data? = switch source {
        case .file(let path): await FileIO.run { readFile(path) }
        case .url(let url): await download(url)
        }
        guard let bytes else { return nil }
        return await FileIO.run { thumbnail(bytes) }
    }

    /// 上限までの通常ファイル。名前付きパイプなどで待たないよう、開くときは待たない指定にする。
    static func readFile(_ path: String) -> Data? {
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
              status.st_size <= byteLimit else { return nil }
        guard let data = try? handle.read(upToCount: byteLimit + 1), data.count <= byteLimit else { return nil }
        return data
    }

    private static let session = makeSession()

    /// クッキーとキャッシュを使わない取得。テストは `protocols` で応答を差し替え、`timeout` を縮める。
    static func makeSession(timeout: TimeInterval = timeout, protocols: [AnyClass]? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        if let protocols { configuration.protocolClasses = protocols }
        return URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
    }

    static func download(_ url: URL, session: URLSession = session) async -> Data? {
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  response.expectedContentLength <= Int64(byteLimit) else { return nil }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > byteLimit { return nil }
            }
            return data
        } catch {
            return nil
        }
    }

    /// 転送先も https に限る。転送を断ると、転送の応答(3xx)が返り、画像として読まない。
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            request.url?.scheme?.lowercased() == "https" ? request : nil
        }
    }

    /// 短い辺を `side` まで縮めたPNG。画像として読めなければ nil。SVGはImageIOで読めないので nil になる。
    static func thumbnail(_ data: Data, pixelLimit: Int = pixelLimit) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let pixels = width.multipliedReportingOverflow(by: height)
        guard !pixels.overflow, pixels.partialValue <= pixelLimit else { return nil }
        let long = max(width, height)
        let short = min(width, height)
        // 縦長・横長の画像も、丸に切り抜いたときの短い辺で `side` を保つ。拡大はしない。
        let size = min(long, Int((Double(side) * Double(long) / Double(short)).rounded(.up)), side * 16)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: size,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
