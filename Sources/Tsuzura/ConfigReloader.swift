import AppKit
import TsuzuraCore

/// 設定ファイルを読み、保存されるたびに開いているウィンドウへ反映する。
@MainActor
final class ConfigReloader {
    private weak var browser: BrowserWindowController?
    private let globalHotKey: GlobalHotKeyController
    private let authors: GitAuthorImages
    private var task: Task<Void, Never>?
    /// 反映している設定。最初の1件を受け取るまでは `nil`。読めなかったときも既定の設定を入れ、そのあとの保存を起動時の設定として扱わない。
    private var applied: TsuzuraConfig?
    /// 表示中の誤りの知らせ。直ったときに、この知らせだけを消す。
    private var notice = ""
    /// 1件を受け取って処理し終えた。かかった時間を渡す。テストと計測が使う。
    var didReceive: ((Duration) -> Void)?

    init(url: URL, home: URL, browser: BrowserWindowController, globalHotKey: GlobalHotKeyController,
         authors: GitAuthorImages = .shared, delay: DispatchTimeInterval = .milliseconds(200),
         system: ConfigWatcher.System = ConfigWatcher.System()) {
        self.browser = browser
        self.globalHotKey = globalHotKey
        self.authors = authors
        let watcher = ConfigWatcher(url: url, home: home, delay: delay, system: system)
        task = Task { [weak self] in
            for await update in watcher.updates {
                guard let self else { return }
                receive(update)
            }
        }
    }

    isolated deinit { task?.cancel() }

    private func receive(_ update: ConfigWatcher.Update) {
        guard let browser else { return }
        let start = ContinuousClock.now
        defer { didReceive?(start.duration(to: .now)) }
        var errors = applied == nil ? launch(update, in: browser) : reload(update.load, in: browser)
        if let failure = update.watchFailure {
            errors.append("設定ファイルの変更を監視できません。変更したらTSUZURAを起動し直してください: \(failure)")
        }
        show(errors, in: browser)
    }

    /// 起動時は、使える項目だけを反映する。
    private func launch(_ update: ConfigWatcher.Update, in browser: BrowserWindowController) -> [String] {
        let (settings, errors) = switch update.load {
        case .success(let settings): (settings ?? TsuzuraConfig(), [String]())
        case .failure(let error): (TsuzuraConfig(), [error.localizedDescription])
        }
        // 自動で通信してよい範囲は、ここで終了まで固定する。設定を読めないか、起動時に読んだ内容でなければ、どこへも通信しない。
        let connections = update.isLaunch ? settings : TsuzuraConfig()
        browser.activePane.operations.configureAutoFetch(connections.autoFetchFolders)
        authors.launch(with: GitAuthorFaces(connections.gitAuthors))
        return errors + settings.errors.map(\.localizedDescription)
            + apply(settings, fonts: PaneFont.resolve(settings.fonts), to: browser)
    }

    /// 起動したあとは、誤りが1つでもあれば前の設定のまま動かす。消えたときも、作り直されるのを待つ。
    private func reload(_ load: ConfigWatcher.Load, in browser: BrowserWindowController) -> [String] {
        switch load {
        case .failure(let error): return [error.localizedDescription]
        case .success(nil): return []
        case .success(let settings?):
            let fonts = PaneFont.resolve(settings.fonts)
            // 書きかけの名前で既定のフォントへ戻さないよう、使えるフォントが無い箇所も誤りとして扱う。
            let errors = settings.errors.map(\.localizedDescription) + (fonts?.unusable ?? [])
            guard errors.isEmpty else { return errors }
            return apply(settings, fonts: fonts, to: browser)
        }
    }

    /// 反映している設定と違う項目だけを替える。`fonts` は解決し終えたフォントで、変わっていなければ `nil`。
    private func apply(_ settings: TsuzuraConfig, fonts: PaneFont.Resolved?, to browser: BrowserWindowController) -> [String] {
        let previous = applied
        applied = settings
        if settings.appearance != previous?.appearance { TsuzuraApp.applyAppearance(settings.appearance) }
        // あとから開くペインは、開いた元のペインの値を引き継ぐ。
        if previous == nil || settings.grepCommand != previous?.grepCommand {
            for pane in browser.panes { pane.grepCommand = settings.grepCommand }
        }
        if settings.gitRepositoryParents != previous?.gitRepositoryParents {
            browser.activePane.operations.gitRepositoryParents = settings.gitRepositoryParents
        }
        if settings.gitAuthors != previous?.gitAuthors { authors.configure(GitAuthorFaces(settings.gitAuthors)) }
        if let fonts { PaneFont.apply(fonts) }
        // ホットキーの登録だけは、試すまで失敗が分からない。失敗したら前のキーを残し、ほかの項目は反映したままにする。
        // 同じ設定の保存でも試し直せるよう、登録できているかは `GlobalHotKeyController` が見分ける。
        return (fonts?.errors ?? []) + [globalHotKey.configure(settings.globalHotKey)].compactMap { $0 }
    }

    private func show(_ errors: [String], in browser: BrowserWindowController) {
        if !notice.isEmpty {
            for pane in browser.panes where pane.statusMessage == notice { pane.setStatus("") }
        }
        notice = errors.joined(separator: "　")
        if !notice.isEmpty { browser.activePane.setStatus(notice) }
    }
}
