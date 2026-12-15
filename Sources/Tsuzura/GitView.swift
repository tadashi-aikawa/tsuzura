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
    private(set) var state = GitViewState()
    private(set) var graph: GitCommitGraph?
    private(set) var loading: Task<Void, Never>?
    private(set) var drawing: Task<Void, Never>?
    // 取得中に選択を移しても新しいグラフは受け取る。行とファイルの revision とは分ける。
    private var revision = 0
    private var displayedRevision: Int?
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
        web.frame = NSRect(x: 0, y: 0, width: bounds.width, height: min(240, max(0, bounds.height - 7)))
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
        displayedRevision = nil
        loading?.cancel()
        drawing?.cancel()
        loading = nil
        drawing = nil
    }

    func reload(automatically: Bool = false) {
        loading?.cancel()
        revision += 1
        if !automatically { statusMessage = Self.loadingMessage }
        loading = Task { [weak self, reader, web, request = revision] in
            defer { if !Task.isCancelled { self?.loading = nil } }
            do {
                let graph = try await reader.graph(limit: 2_000)
                guard !Task.isCancelled, self?.revision == request else { return }
                // 直前の描画が完了していれば、同じ履歴の再送とスクロール位置の変更を避ける。
                if automatically, let self, displayedRevision != nil, self.graph == graph {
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
                state.reload(graph)
                self.graph = graph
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

    func move(by offset: Int) {
        let previous = state.revision
        state.moveRow(by: offset)
        if previous != state.revision { drawSelection() }
    }

    private func drawSelection() {
        guard let index else { return }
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

    // WKUserContentControllerはハンドラーを保持する。閉じたタブを残さないよう弱参照で渡す。
    private final class SelectionHandler: NSObject, WKScriptMessageHandler {
        weak var view: GitView?
        init(_ view: GitView) { self.view = view }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let view, view.window != nil, message.frameInfo.isMainFrame,
                  let version = view.displayedRevision,
                  let body = message.body as? [String: Int], body["version"] == version,
                  let index = body["index"], view.state.rows.indices.contains(index) else { return }
            view.rowClicked?()
            view.keys = GitViewKeys()
            view.state.select(view.state.rows[index])
            view.drawSelection()
        }
    }
}
