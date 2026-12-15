import AppKit
import TsuzuraCore
import WebKit

extension GitViewError {
    var status: String {
        switch self {
        case .noWorktree: "Gitの作業ツリーが見つかりません"
        case .unavailable: "Gitを実行できません"
        case .failed(let message): message.isEmpty ? "Gitの実行に失敗しました" : message
        case .timedOut: "Gitの読み込みを時間上限で打ち切りました"
        case .outputLimit: "Gitの読み込みを出力上限で打ち切りました"
        case .cancelled: ""
        case .invalidOutput, .unsupportedSelection: "Gitの出力を読み取れません"
        }
    }
}

@MainActor
final class GitView: NSView {
    let reader: GitViewReader
    let web = WebPreview(content: .gitGraph)
    let diff = WebPreview(content: .gitDiff)
    private(set) var diffLoading: Task<Void, Never>?
    private(set) var fileDrawing: Task<Void, Error>?
    private var treeRevision: Int?
    private(set) var state = GitViewState()
    private(set) var graph: GitCommitGraph?
    private(set) var loading: Task<Void, Never>?
    private(set) var drawing: Task<Void, Never>?
    // エディターが必要とするのは選択中のパスだけ。本文の取得と両方の WebKit の描画は待たない。
    private var readingGraph = false { didSet { resumeFileListWaiters() } }
    private var readingFiles = false { didSet { resumeFileListWaiters() } }
    private var fileListWaiters: [CheckedContinuation<Void, Never>] = []
    var isReadingFileList: Bool { readingGraph || readingFiles }
    // 取得中に選択を移しても新しいグラフは受け取る。行とファイルの revision とは分ける。
    private var revision = 0
    private var displayedRevision: Int?
    // 応答待ちを打ち切っても、同じ世代のグラフが遅れて描けたらクリックを受け取る。
    private var submittedRevision: Int?
    private static let loadingMessage = "コミットを取得中…"
    var keys = GitViewKeys()
    // 自動更新の完了時に、外から渡されたパスを開けなかった理由を消さない。
    private(set) var statusMessage = "" {
        didSet { statusChanged?() }
    }
    var statusChanged: (() -> Void)?
    var rowClicked: (() -> Void)?
    var index: Int? { state.selection.flatMap { state.rows.firstIndex(of: $0) } }

    override var acceptsFirstResponder: Bool { true }

    init(reader: GitViewReader) {
        self.reader = reader
        super.init(frame: .zero)
        addSubview(web)
        addSubview(diff)
        diff.configuration.userContentController.add(SelectionHandler(self), contentWorld: .defaultClient,
                                                     name: "diffAction")
        diff.processTerminated = { [weak self] in
            self?.stopDiff()
            self?.statusMessage = "差分の表示が終了しました。rで読み直せます"
        }
        web.configuration.userContentController.add(SelectionHandler(self), contentWorld: .defaultClient,
                                                    name: "selectCommit")
        web.processTerminated = { [weak self] in
            self?.stop()
            self?.web.isHidden = true
            self?.statusMessage = "コミットグラフの表示が終了しました。rで読み直せます"
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layout() {
        super.layout()
        let height = min(240, max(0, (bounds.height - 7) / 2))
        web.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
        diff.frame = NSRect(x: 0, y: height + 7, width: bounds.width, height: max(0, bounds.height - height - 7))
    }

    override func draw(_ dirtyRect: NSRect) {
        PaneStyle.preview.setFill()
        // macOSではdirtyRectがビューの外まで届くことがある。隣のステータス行に重ねない。
        dirtyRect.intersection(bounds).fill()
        PaneStyle.list.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: web.frame.maxY + 7).fill()
        PaneStyle.tabDivider.setFill()
        for y in [web.frame.maxY, web.frame.maxY + 6] {
            NSRect(x: 0, y: y, width: bounds.width, height: 1).fill()
        }
    }

    func stop() {
        stopDiff()
        readingGraph = false
        submittedRevision = nil
        displayedRevision = nil
        loading?.cancel()
        drawing?.cancel()
        loading = nil
        drawing = nil
    }

    func waitForFileList() async {
        guard isReadingFileList else { return }
        await withCheckedContinuation { fileListWaiters.append($0) }
    }

    private func resumeFileListWaiters() {
        guard !isReadingFileList, !fileListWaiters.isEmpty else { return }
        for waiter in fileListWaiters { waiter.resume() }
        fileListWaiters.removeAll()
    }

    func reload(automatically: Bool = false) {
        loading?.cancel()
        readingGraph = true
        revision += 1
        if !automatically { statusMessage = Self.loadingMessage }
        loading = Task { [weak self, reader, web, request = revision] in
            defer {
                if !Task.isCancelled {
                    self?.readingGraph = false
                    self?.loading = nil
                }
            }
            do {
                let graph = try await reader.graph(limit: 2_000)
                guard !Task.isCancelled, self?.revision == request else { return }
                // 直前の描画が完了していれば、同じ履歴の再送とスクロール位置の変更を避ける。
                if automatically, let self, displayedRevision != nil, self.graph == graph {
                    // 同じ件数でも作業ツリーのパスと本文は変わりうる。
                    if state.selection == .uncommitted || diffLoading == nil { readFiles(refresh: true) }
                    if !statusMessage.isEmpty { statusMessage = "" }
                    return
                }
                let data = try await FileIO.run { Result { try JSONEncoder().encode(graph) } }.get()
                try Task.checkCancellation()
                try await web.prepareIfNeeded()
                guard let self, !Task.isCancelled, request == revision else { return }
                // 旧グラフの行番号を新しいグラフへ送らない。
                drawing?.cancel()
                displayedRevision = nil
                let previous = state.revision
                state.reload(graph, keepingFiles: automatically && treeRevision != nil)
                self.graph = graph
                readFiles(refresh: state.revision == previous)
                readingGraph = false
                submittedRevision = request
                try await web.runScript("return gitGraph.load(json, name, generation, index)", arguments: [
                    "json": String(decoding: data, as: UTF8.self), "name": reader.root.lastPathComponent,
                    "generation": request, "index": index ?? -1,
                ])
                guard !Task.isCancelled else { return }
                displayedRevision = request
                web.isHidden = false
                statusMessage = ""
            } catch {
                guard !Task.isCancelled else { return }
                self?.statusMessage = (error as? GitViewError)?.status ?? "コミットグラフを表示できません"
            }
        }
    }

    func clearError() {
        if loading == nil, !statusMessage.isEmpty { statusMessage = "" }
    }

    func move(by offset: Int, repeating: Bool = false) {
        let previous = state.revision
        state.moveRow(by: offset)
        if previous != state.revision { drawSelection(repeating: repeating) }
    }

    private func drawSelection(repeating: Bool = false) {
        guard let index else { return }
        readFiles(repeating: repeating)
        clearError()
        statusChanged?()
        // 長押しのたびに履歴を送り直さない。描画待ちの間もCoreは次の打鍵を受け取る。
        drawing?.cancel()
        drawing = Task { [weak self, web] in
            guard !Task.isCancelled else { return }
            do {
                try await web.runScript("return gitGraph.select(index)", arguments: ["index": index])
            } catch {
                if !Task.isCancelled { self?.statusMessage = "コミットの選択を表示できません" }
            }
        }
    }

    private func stopDiff() {
        diffLoading?.cancel()
        diffLoading = nil
        readingFiles = false
        fileDrawing?.cancel()
        treeRevision = nil
        diff.isHidden = true
    }

    private func invalidateTree() {
        fileDrawing?.cancel()
        // 長押しの間、最初の1回だけ旧ツリーを操作不能にする。グラフは応答を待たない。
        guard treeRevision != nil else { return }
        treeRevision = nil
        diff.alphaValue = 0.5
        diff.callAsyncJavaScript("gitDiff.pending(revision)", arguments: ["revision": state.revision],
                                 in: nil, in: .defaultClient, completionHandler: nil)
    }

    private func readFiles(repeating: Bool = false, refresh: Bool = false) {
        diffLoading?.cancel()
        readingFiles = true
        if !refresh { invalidateTree() }
        let request = state.revision
        diffLoading = Task { [weak self, reader, diff, selection = state.selection] in
            do {
                let files: [GitDiffFile]
                var message = "変更のあるファイルはありません"
                do {
                    if let selection {
                        files = try await reader.files(for: selection, repeating: repeating)
                    } else {
                        files = []
                    }
                } catch {
                    try Task.checkCancellation()
                    files = []
                    message = (error as? GitViewError)?.status ?? "ファイルの一覧を取得できません"
                }
                guard let self, !Task.isCancelled, state.revision == request else { return }
                if refresh, treeRevision != nil, state.files == files, let file = state.file {
                    readingFiles = false
                    // 本文が同じときは WebKit を呼ばず、展開した行とスクロール位置も残す。
                    try await readContent(file, request: request, previous: state.content)
                    return
                }
                state.setFiles(files, for: request)
                invalidateTree()
                readingFiles = false
                let current = state.revision
                let json = try await FileIO.run { Result { try JSONEncoder().encode(files) } }.get()
                try Task.checkCancellation()
                try await diff.prepareIfNeeded()
                guard !Task.isCancelled, state.revision == current else { return }
                let tree = String(decoding: json, as: UTF8.self)
                if let file = state.file {
                    try await readContent(file, request: current, tree: tree)
                } else {
                    try await show(["message": message], request: current, tree: tree)
                }
            } catch {
                if !Task.isCancelled { self?.diffFailed() }
            }
        }
    }

    private func diffFailed() {
        stopDiff()
        statusMessage = "差分を表示できません。rで読み直せます"
    }

    func moveFile(by offset: Int, repeating: Bool) {
        guard treeRevision != nil else { return }
        let previous = state.revision
        state.moveFile(by: offset)
        if previous != state.revision { updateFile(repeating: repeating) }
    }

    private func updateFile(repeating: Bool = false) {
        guard let file = state.file, treeRevision != nil else { return }
        diffLoading?.cancel()
        readingFiles = false
        fileDrawing?.cancel()
        let request = state.revision
        let draw = Task { [weak self] in
            try Task.checkCancellation()
            guard let self, state.revision == request else { return }
            try await drawFile()
        }
        fileDrawing = draw
        diffLoading = Task { [weak self] in
            do {
                try await draw.value
                guard let self, !Task.isCancelled, state.revision == request else { return }
                diff.isHidden = false
                try await readContent(file, request: request, repeating: repeating)
            } catch {
                if !Task.isCancelled { self?.diffFailed() }
            }
        }
    }

    private func drawFile() async throws {
        guard let treeRevision else { return }
        try await diff.runScript("return gitDiff.select(null, generation, index, revision)", arguments: [
            "generation": treeRevision,
            "index": state.fileIndex ?? -1, "revision": state.revision,
        ])
    }

    private func readContent(_ file: GitDiffFile, request: Int, repeating: Bool = false,
                             previous: GitDiffContent? = nil, tree: String? = nil) async throws {
        let content: GitDiffContent
        do {
            content = try await reader.content(of: file, explicit: state.explicitlyOpened, repeating: repeating)
        } catch {
            guard !Task.isCancelled, state.revision == request else { return }
            // 次の自動更新で同じ本文を取得できたときも、エラーのままにしない。
            state.setContent(nil, for: request)
            try await show(["message": (error as? GitViewError)?.status ?? "ファイルを読み取れません"],
                           request: request, tree: tree)
            return
        }
        guard !Task.isCancelled, state.revision == request, content != previous else { return }
        state.setContent(content, for: request)
        let data: [String: Any]
        switch content {
        case .binary: data = ["message": "バイナリファイルです"]
        case .tooLarge: data = ["message": "ファイルが大きすぎるため差分を表示できません"]
        case .unreadable: data = ["message": "ファイルを読み取れません"]
        case .deferred:
            let message = file.additions.map {
                "変更が \(($0 + file.deletions).formatted()) 行あるので、本文はまだ表示していません"
            } ?? "変更が5,000行を超えるため、本文はまだ表示していません"
            data = ["message": message, "deferred": true]
        case .text(let old, let new):
            if (old ?? "").utf8.elementsEqual((new ?? "").utf8) {
                data = ["message": file.oldPath == nil ? "中身は変わっていません" : "名前だけが変わりました"]
            } else {
                data = ["oldText": old ?? "", "newText": new ?? ""]
            }
        }
        try await show(data, request: request, tree: tree)
    }

    private func show(_ data: [String: Any], request: Int, tree: String?) async throws {
        guard let tree else {
            try await diff.runScript("return gitDiff.show(revision, data)", arguments: ["revision": request, "data": data])
            return
        }
        // ツリーだけ先に差し替えると本文の取得中に空白が見える。両方を同じ描画で更新する。
        treeRevision = request
        try await diff.runScript("return gitDiff.select(json, revision, index, revision, data)", arguments: [
            "json": tree, "revision": request, "index": state.fileIndex ?? -1, "data": data,
        ])
        // 同じツリー内のファイル移動で取得タスクだけが取り消されても、薄い表示を解除する。
        guard treeRevision == request else { return }
        diff.alphaValue = 1
        diff.isHidden = false
    }

    func scrollDiff(_ pages: Any) {
        guard treeRevision != nil, !diff.isHidden else { return }
        diff.callAsyncJavaScript("gitDiff.scroll(pages)", arguments: ["pages": pages], in: nil,
                                 in: .defaultClient, completionHandler: nil)
    }

    private func handleDiffAction(_ value: Any) {
        guard let treeRevision, let action = value as? [String: Any],
              action["version"] as? Int == treeRevision else { return }
        if let indices = action["visible"] as? [Int] {
            state.setVisibleFiles(indices)
            return
        }
        rowClicked?()
        keys = GitViewKeys()
        clearError()
        statusChanged?()
        if let index = action["index"] as? Int, state.files.indices.contains(index), index != state.fileIndex {
            state.selectFile(at: index)
            updateFile()
        } else if action["explicit"] as? Int == state.revision, state.content == .deferred {
            state.requestDeferredContent()
            updateFile()
        }
    }

    // WKUserContentControllerはハンドラーを保持する。閉じたタブを残さないよう弱参照で渡す。
    private final class SelectionHandler: NSObject, WKScriptMessageHandler {
        weak var view: GitView?
        init(_ view: GitView) { self.view = view }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let view, view.window != nil, !view.isHidden, message.frameInfo.isMainFrame else { return }
            if message.name == "diffAction" {
                view.handleDiffAction(message.body)
                return
            }
            guard let version = view.submittedRevision,
                  let body = message.body as? [String: Int], body["version"] == version,
                  let index = body["index"], view.state.rows.indices.contains(index) else { return }
            view.rowClicked?()
            view.keys = GitViewKeys()
            guard index != view.index else { view.statusChanged?(); return }
            view.state.select(view.state.rows[index])
            view.drawSelection()
        }
    }
}
