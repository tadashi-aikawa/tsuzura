import Foundation

package enum GitViewSelection: Equatable, Sendable {
    case commit(String)
    case range(from: String, to: String)
    case uncommitted
}

package struct GitViewState {
    package private(set) var rows: [GitViewSelection] = []
    package private(set) var selection: GitViewSelection?
    package private(set) var files: [GitDiffFile] = []
    package private(set) var fileIndex: Int?
    package var file: GitDiffFile? { fileIndex.map { files[$0] } }
    package private(set) var content: GitDiffContent? {
        // 開いた区間のキーは本文の上の位置なので、本文が替わったら捨てる(parliamentも差分を移ると捨てる)。
        didSet {
            if content != oldValue {
                expandedFolds = []
                document += 1
            }
        }
    }
    // 描画差分で開いた、変更の無い区間のキー。キーの形はWebの markdown/fold-code.ts が決め、Coreは中を見ない。
    // t でソース差分へ切り替えても保つ。parliamentも描画とソースのタブの切り替えでは捨てない。
    // 1つの文書の中では増えるだけなので、その数が文書の中での開き方の版になる。
    package private(set) var expandedFolds: [String] = []
    package private(set) var visibleFiles: [Int]?
    // 同じ行へ戻った場合や r で読み直した場合も、古い要求の応答を受け取らない。
    package private(set) var revision = 0 {
        didSet { document += 1 }
    }
    // 表示する文書の番号。新旧の本文・選んだ行とファイル・描画かソースかのどれかが替わるたびに進む。
    // 開いた区間が空のままでも、本文が替われば進む。描画差分の画像の数と大きさの勘定、読み込みの取り消し、
    // 畳んだ区間を開く要求、Webへの画像と開いた区間の知らせは、どれもこの番号で今の文書かを照らす。
    // 自動更新で一覧が同じでも、本文が替われば進むので、`revision` だけでは足りない。
    package private(set) var document = 0
    private var preferredPath: Data?
    private var openedPaths = Set<Data>()
    package var explicitlyOpened: Bool { file.map { openedPaths.contains($0.rawPath) } ?? false }
    // Markdownを描画差分で見るか。行やファイルを移っても保ち、Gitビューを閉じると捨てる。
    // ソース差分で読み進めている途中に、次のファイルで描画差分へ戻されないようにするため。
    package private(set) var prefersRenderedMarkdown = true
    // プレビューとエディターと同じく、拡張子 md と markdown を大文字小文字を区別せずに判定する。
    package var fileIsMarkdown: Bool {
        file.map { FileTextPreview.isMarkdown(URL(fileURLWithPath: $0.path)) } ?? false
    }

    package init() {}

    // Markdownでないファイルでは切り替えず、false を返す。
    package mutating func toggleRenderedMarkdown() -> Bool {
        guard fileIsMarkdown else { return false }
        prefersRenderedMarkdown.toggle()
        document += 1
        return true
    }

    package mutating func reload(_ graph: GitCommitGraph, keepingFiles: Bool = false) {
        rows = graph.rows
        let previous = selection
        if let previous, rows.contains(previous) {
            // 自動更新で行が残ったときは、一覧の取得後に差し替えの要否を決める。
            if keepingFiles { return }
            preferredPath = file?.rawPath ?? preferredPath
        } else {
            selection = graph.initialSelection
            preferredPath = nil
            openedPaths.removeAll()
        }
        files = []
        visibleFiles = nil
        fileIndex = nil
        content = nil
        revision += 1
    }

    package mutating func select(_ row: GitViewSelection) {
        guard row != selection, rows.contains(row) else { return }
        selection = row
        openedPaths.removeAll()
        preferredPath = nil
        files = []
        visibleFiles = nil
        fileIndex = nil
        content = nil
        revision += 1
    }

    package mutating func moveRow(by offset: Int) {
        guard let selection else { return }
        guard let i = rows.firstIndex(of: selection) else {
            // HEAD が取得上限の外でも、K で表示中の最も古いコミットへ戻れるようにする。
            if offset < 0, let last = rows.last { select(last) }
            return
        }
        if rows.indices.contains(i + offset) { select(rows[i + offset]) }
    }

    package mutating func setFiles(_ listing: [GitDiffFile], for request: Int) {
        guard request == revision, selection != nil else { return }
        let path = preferredPath ?? file?.rawPath
        files = listing
        visibleFiles = nil
        fileIndex = path.flatMap { path in files.firstIndex { $0.rawPath == path } }
            ?? files.indices.first
        content = nil
        preferredPath = nil
        revision += 1
    }

    package mutating func selectFile(at index: Int) {
        guard files.indices.contains(index), fileIndex != index else { return }
        fileIndex = index
        content = nil
        revision += 1
    }

    package mutating func setContent(_ value: GitDiffContent?, for request: Int) {
        guard request == revision, fileIndex != nil else { return }
        content = value
    }

    // 描画差分の畳んだ区間を開く。替わる前の文書へのクリックと、描画差分を出していないときは断る。
    // 開いて上限を超えるかはWebが数えてから送るので、ここでは数えない。数えた時点の開いた区間の数
    // (`expanded`)が今と違えば、別の区間が先に開いているので断る。
    package mutating func expandFold(_ key: String, document: Int, expanded: Int) -> Bool {
        guard document == self.document, expanded == expandedFolds.count, content != nil, fileIsMarkdown,
              prefersRenderedMarkdown, !key.isEmpty, !expandedFolds.contains(key) else { return false }
        expandedFolds.append(key)
        return true
    }

    package mutating func requestDeferredContent() {
        guard content == .deferred, let file else { return }
        openedPaths.insert(file.rawPath)
        content = nil
        revision += 1
    }

    package mutating func setVisibleFiles(_ indices: [Int]) {
        guard indices.allSatisfy(files.indices.contains) else { return }
        visibleFiles = indices
    }

    // ツリーの開閉で隠れたファイルを飛ばす。添字は Core の一覧に対するもの。
    package mutating func moveFile(by offset: Int, visible: [Int]? = nil) {
        guard let index = fileIndex else { return }
        guard let visible = visible ?? visibleFiles else { return selectFile(at: index + offset) }
        if let i = visible.firstIndex(of: index) {
            if visible.indices.contains(i + offset) { selectFile(at: visible[i + offset]) }
        } else if let next = offset > 0 ? visible.first(where: { $0 > index }) : visible.last(where: { $0 < index }) {
            selectFile(at: next)
        }
    }
}

package struct GitViewKeys {
    package enum Command: Equatable {
        case moveRow(Int), moveFile(Int), halfPage(Int), top, bottom, reload, open, close
        case toggleRendered, tab(TabCommand), layout(LayoutCommand), consumed
    }

    private var prefix = PanePrefixKeys()
    private var pendingG = false
    package var commandLine: String? { prefix.commandLine }
    // 一覧と同じく、メニューのショートカットを消費するのは : と Ctrl+W の途中だけ。
    package var awaitingPrefixKey: Bool { prefix.isPending }
    package var isPending: Bool { pendingG || prefix.isPending }
    package init() {}

    // 未割り当てのキーもここで消費する。一覧のファイル操作へは渡さない。
    package mutating func interpret(_ key: KeyStroke?, isRepeat: Bool = false) -> Command {
        if isRepeat {
            // 長押しでは gg を発火させず、指を離した後の1打を g の続きにも使わない。
            if key == KeyStroke("g") { pendingG = false }
            guard !isPending else { return .consumed }
            return Self.movement(key) ?? .consumed
        }
        let afterG = pendingG
        pendingG = false
        switch prefix.interpret(key, mode: .navigation) {
        case .consumed: return .consumed
        case .command(let layout): return .layout(layout)
        case .paneCommand(.closeOrHide): return .close
        case .paneCommand(.tab(let command)): return .tab(command)
        case .paneCommand: return .consumed
        case .pass: break
        }
        if afterG {
            switch key {
            case KeyStroke("g"): return .top
            case KeyStroke("t"): return .tab(.next)
            case KeyStroke("t", modifiers: .shift): return .tab(.previous)
            default: return .consumed
            }
        }
        if let movement = Self.movement(key) { return movement }
        switch key {
        case KeyStroke("g"): pendingG = true; return .consumed
        case KeyStroke("g", modifiers: .shift): return .bottom
        case KeyStroke("r"): return .reload
        // 長押しでは切り替えない。キーリピートは上の movement だけを通す。
        case KeyStroke("t"): return .toggleRendered
        case KeyStroke("e"), KeyStroke("\r"): return .open
        case KeyStroke("q"): return .close
        default: return .consumed
        }
    }

    private static func movement(_ key: KeyStroke?) -> Command? {
        switch key {
        case KeyStroke("j", modifiers: .shift): .moveRow(1)
        case KeyStroke("k", modifiers: .shift): .moveRow(-1)
        case KeyStroke("j"): .moveFile(1)
        case KeyStroke("k"): .moveFile(-1)
        case KeyStroke("d"): .halfPage(1)
        case KeyStroke("u"): .halfPage(-1)
        default: nil
        }
    }
}
