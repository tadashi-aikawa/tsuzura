import AppKit
import TsuzuraCore

extension GitView {
    // 同じ行番号や同じパスが残っていても、開いたあとに読み直した対象へ操作を渡さない。
    private func menuTarget(matching matches: @escaping @MainActor (GitView) -> Bool) -> @MainActor () -> GitView? {
        { [weak self, generation = revision] in
            guard let self, acceptsMenu else { return nil }
            guard generation == revision, matches(self) else {
                pane?.setStatus(Self.retryClickMessage)
                return nil
            }
            return self
        }
    }

    func treeMenu() -> NSMenu {
        let menu = ShortcutMenu(title: "")
        let folder = state.activeFolder
        let selection = state.revision
        let target = menuTarget { view in
            view.state.revision == selection && view.state.activeFolder?.firstFile == folder?.firstFile
                && view.state.activeFolder?.depth == folder?.depth && view.state.outline != .shown
        }
        let copyTarget = pathCopyTarget
        let available = copyTarget != nil
        let canResolve: Bool
        switch copyTarget?.source {
        case nil, .unavailable: canResolve = false
        default: canResolve = available
        }
        let stage = (try? plan(.toggle))?.operation
        func add(_ title: String, _ key: String, _ command: GitViewKeys.Command, enabled: Bool) {
            menu.addCommand(title, vim: key, enabled: enabled && pane?.allowsGitCommand(command) == true) {
                guard let view = target() else { return }
                if case .staging(let action) = command {
                    guard view.pane?.canStageFromTree(action) == true, let current = try? view.plan(action),
                          action != .toggle || current.operation == stage else {
                        view.pane?.setStatus(Self.retryClickMessage)
                        return
                    }
                }
                view.performClick(command)
                if let window = view.window as? BrowserWindow, view.pane?.discardPanel != nil, !window.applicationIsActive {
                    window.activateForInput()
                }
            }
        }
        if folder == nil {
            add("開く", GitShortcut.open, .open, enabled: canResolve)
        }
        add(folder == nil ? "親フォルダを新しいタブで開く" : "フォルダを新しいタブで開く",
            GitShortcut.folder, .openFolder, enabled: canResolve)
        menu.addItem(.separator())
        add(stage == .unstage ? "アンステージ" : "ステージ", GitShortcut.stage, .staging(.toggle),
            enabled: stage != nil && pane?.canStageFromTree(.toggle) == true)
        add("変更を戻す…", GitShortcut.discard, .staging(.discard),
            enabled: pane?.canStageFromTree(.discard) == true && (try? plan(.discard)) != nil)
        menu.addItem(.separator())
        func addCopy(_ title: String, _ key: String, _ format: PathCopyFormat, enabled: Bool) {
            let allowed = enabled && pane?.allowsGitCommand(.copyPath(format)) == true
            menu.addCommand(title, vim: key, enabled: allowed) { [weak self] in
                guard let self, let pane else { return }
                pane.invalidateFeedback()
                pane.setStatus("")
                pane.copyGitPath(format, target: copyTarget, in: self)
            }
        }
        addCopy("名前をコピー", GitShortcut.name, .name, enabled: available)
        addCopy("絶対パスをコピー", GitShortcut.absolute, .absolute, enabled: canResolve)
        addCopy("相対パスをコピー", GitShortcut.relative, .gitRelative, enabled: available)
        return menu
    }

    func commitMenu() -> NSMenu {
        let menu = ShortcutMenu(title: "")
        let commit: GitCommitGraph.Commit?
        if case .commit(let hash) = state.current {
            commit = graph?.commits.first { $0.hash == hash }
        } else {
            commit = nil
        }
        menu.addCommand("hashをコピー", enabled: commit != nil) { [weak self] in
            if let commit { self?.pane?.copyGitText(commit.hash) }
        }
        menu.addCommand("件名をコピー", enabled: commit != nil) { [weak self] in
            if let commit { self?.pane?.copyGitText(commit.subject) }
        }
        menu.addItem(.separator())
        let target = menuTarget { view in
            guard let commit else { return false }
            return view.state.current == .commit(commit.hash) && view.state.rangeAnchor == nil
        }
        let canSelect = commit != nil && pane?.allowsGitCommand(.toggleRange) == true
        menu.addCommand("ここから範囲を選ぶ", vim: GitShortcut.range, enabled: canSelect) {
            target()?.performClick(.toggleRange)
        }
        let canReset = resetTarget != nil && resetTarget != graph?.head && graph?.branch != nil
            && pane?.canStartGitOperation == true && graph?.syncRepository.map { pane?.operations.isReserved($0) == false } == true
        menu.addCommand("ここへリセット…", vim: GitShortcut.reset, enabled: canReset) {
            guard let view = target() else { return }
            view.pane?.startReset(activation: MenuActivation(in: view.window))
        }
        return menu
    }

    func refMenu(_ target: GitCommitGraph.Ref, graph: GitCommitGraph) -> NSMenu {
        let menu = ShortcutMenu(title: "")
        let source = menuTarget { $0.graph == graph }
        let ref = target.ref
        let current = graph.branch?.utf8.elementsEqual(ref.utf8) == true
        let operations = pane?.operations
        if !ref.hasPrefix("refs/tags/") {
            let checkedOut = graph.worktrees.contains { $0.branch?.utf8.elementsEqual(ref.utf8) == true }
                || graph.unresolvedCheckoutRefs.contains { $0.utf8.elementsEqual(ref.utf8) }
            let tracked = ref.hasPrefix("refs/remotes/") && graph.refs.contains { $0.upstream?.utf8.elementsEqual(ref.utf8) == true }
            let canChangeTree = (try? operations?.checkTree(reader.worktreeRoot, operation: GitSwitch.operation)) != nil
            let canStart = pane?.canStartGitOperation == true
            let canSwitch = canStart && !current && !checkedOut && !tracked && canChangeTree
                && graph.syncRepository.map { operations?.isReserved($0) == false } == true
            menu.addCommand("切り替え…", vim: GitShortcut.switchBranch, enabled: canSwitch) {
                guard let view = source() else { return }
                view.switchRequested?(ref, graph, MenuActivation(in: view.window))
            }
            if current {
                let canSync = canStart && graph.syncRepository.map { operations?.canSync($0) == true } == true
                    && target.hash == graph.head && target.upstream?.hasPrefix("refs/remotes/") == true
                    && graph.refs.contains { target.upstream?.utf8.elementsEqual($0.ref.utf8) == true }
                    && (target.ahead == 0 || target.behind == 0) && target.ahead != nil && target.behind != nil
                menu.addCommand("pull", enabled: canSync && canChangeTree) {
                    source()?.syncRequested?(.pull, graph, nil)
                }
                menu.addCommand("push…", vim: GitShortcut.push, enabled: canSync && (target.ahead ?? 0) > 0) {
                    guard let view = source() else { return }
                    view.syncRequested?(.push, graph, MenuActivation(in: view.window))
                }
            }
            menu.addItem(.separator())
        }
        menu.addCommand("名前をコピー") { [weak self] in
            self?.pane?.copyGitText(String(ref.split(separator: "/", maxSplits: 2).last ?? ""))
        }
        return menu
    }

    func canCopyDiffSelection(_ selected: Bool) -> Bool {
        selected && pane?.allowsGitCommand(.copySelection) == true
    }

    func diffMenu(document: Int, selected: Bool) -> NSMenu {
        let menu = ShortcutMenu(title: "")
        let target = menuTarget { $0.state.document == document }
        menu.addCommand("コピー", keyEquivalent: GitShortcut.copy, enabled: canCopyDiffSelection(selected)) {
            target()?.performClick(.copySelection)
        }
        return menu
    }
}
