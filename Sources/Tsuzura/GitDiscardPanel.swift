import AppKit
import TsuzuraCore

/// ウィンドウは確認パネルを開いている間のキーをすべて渡す。
protocol GitConfirmPanel: NSView {
    var finish: ((Bool) -> Void)? { get set }
    func handle(_ event: NSEvent)
}

extension GitConfirmPanel {
    func handle(_ event: NSEvent) {
        guard !event.isARepeat else { return }
        switch KeyStroke(event: event) {
        case KeyStroke("\r"): finish?(true)
        case KeyStroke("\u{1b}"): finish?(false)
        default: break
        }
    }
}

extension GitDiffFile {
    /// パネルに並べる1行。ファイルツリーと同じ状態の印と、中央を省くパス。
    @MainActor func panelRow() -> (mark: NSTextField, path: NSTextField) {
        let (letter, color): (String, NSColor) = switch status {
        case .added: ("A", PaneStyle.gitAdded)
        case .modified: ("M", PaneStyle.gitModified)
        case .deleted: ("D", PaneStyle.gitConflict)
        case .renamed: ("R", PaneStyle.gitUntracked)
        }
        let mark = NSTextField(labelWithString: letter)
        mark.font = PaneFont.gitStatus
        mark.textColor = color
        let name = NSTextField(labelWithString: path)
        name.font = .systemFont(ofSize: 12)
        name.toolTip = path
        name.lineBreakMode = .byTruncatingMiddle
        return (mark, name)
    }
}

final class GitDiscardPanel: NSView, GitConfirmPanel {
    private enum Scope { case selection, entireWorktree, message }
    private let scope: Scope
    let title: NSTextField
    private let root: NSTextField
    let target: NSTextField
    let count: NSTextField
    private let more = NSTextField(labelWithString: "")
    private var rows: [(mark: NSTextField, path: NSTextField)] = []
    private(set) var notes: [NSTextField] = []
    let cancel: GitPanelButton
    let restore: GitPanelButton
    let warning: NSImageView?
    private(set) var panel = NSRect.zero
    var finish: ((Bool) -> Void)?

    convenience init(_ plan: GitStaging.Plan, files: [GitDiffFile]) {
        let entireWorktree = plan.entireWorktree
        let path = displayPath(plan.snapshot.root.path, home: NSHomeDirectory())
        let multiple = entireWorktree || plan.folder != nil
        let trash = plan.trashCount
        let tracked = plan.count - trash
        let deleted = plan.deletedCount
        let scope = entireWorktree ? "作業ツリー全体" : plan.folder != nil ? "このフォルダ内" : "このファイル"
        let question = tracked == 0
            ? (multiple ? "\(scope)の新規ファイルをゴミ箱へ移しますか？" : "新規ファイルをゴミ箱へ移しますか？")
            : "\(scope)の未ステージの変更を戻しますか？"
        let relative = plan.folder == nil ? plan.singlePath : plan.folder?.path.map { "\($0)/" }
        let verb = tracked == 0 ? "ゴミ箱へ移す" : multiple ? "戻す" : "変更を戻す"
        let amount = multiple ? "\(plan.count)件を" : ""
        let action = (entireWorktree ? "全" : "") + amount + verb
        self.init(question: question, root: entireWorktree ? "" : path, target: entireWorktree ? path : (relative ?? scope),
                  count: multiple ? "\(plan.count)件" : "", action: action,
                  scope: entireWorktree ? .entireWorktree : .selection)
        root.toolTip = plan.snapshot.root.path
        if !entireWorktree, let relative {
            target.toolTip = plan.snapshot.root.appending(path: relative).path
        } else {
            target.toolTip = plan.snapshot.root.path
        }
        if multiple {
            for file in plan.discardPreview(in: files, limit: 5) {
                let row = file.panelRow()
                rows.append(row)
                addSubview(row.mark)
                addSubview(row.path)
            }
            if plan.count > rows.count { more.stringValue = "ほか\(plan.count - rows.count)件" }
        }
        if tracked > deleted {
            addNote((multiple ? "\(tracked - deleted)件の" : "") + "変更を破棄します。元に戻せません。")
        }
        if deleted > 0 {
            let files = multiple ? "削除したファイル\(deleted)件" : "削除したファイル"
            addNote(trash > 0 ? "\(files)を復元し、新規\(trash)件をゴミ箱へ移します。" : "\(files)を復元します。")
        } else if trash > 0 {
            addNote(multiple ? "新規ファイル\(trash)件をゴミ箱へ移します。" : "ゴミ箱から戻せます。")
        }
        var kept = plan.skipped > 0 ? "サブモジュール\(plan.skipped)件は対象外です。" : ""
        if plan.hasStagedChanges { kept += "ステージ済みの変更は残ります。" }
        if !kept.isEmpty { addNote(kept, secondary: true) }
    }

    convenience init(reset plan: GitReset) {
        self.init(question: "hard でリセットしますか？", root: plan.root.path, target: plan.movement,
                  count: "", action: "hard でリセット", scope: .entireWorktree)
        restore.singleClickOnly = true
        for path in plan.paths.prefix(5) {
            let mark = NSTextField(labelWithString: "•")
            let label = NSTextField(labelWithString: path)
            label.font = .systemFont(ofSize: 12)
            label.toolTip = path
            label.lineBreakMode = .byTruncatingMiddle
            rows.append((mark, label))
            addSubview(mark)
            addSubview(label)
        }
        if plan.paths.count > rows.count { more.stringValue = "ほか\(plan.paths.count - rows.count)件" }
        addNote(plan.counts)
        addNote(plan.paths.isEmpty ? "破棄する未コミットの変更はありません"
                : "未コミットの変更を\(plan.paths.count)件破棄します。元に戻せません。")
        if plan.hasAdditions { addNote("移動先にないステージ済みの新規ファイルはゴミ箱に移さず削除します。") }
        if plan.submodules > 0 { addNote("サブモジュール\(plan.submodules)件の中身は対象外です。") }
    }

    convenience init(discardingMessage branch: String) {
        self.init(question: "コミットメッセージを破棄しますか？", root: "", target: branch,
                  count: "", action: "破棄する", scope: .message)
        addNote("下書きも破棄します。元に戻せません。")
    }

    private init(question: String, root path: String, target name: String, count amount: String,
                 action: String, scope: Scope) {
        self.scope = scope
        title = NSTextField(labelWithString: question)
        root = NSTextField(labelWithString: path)
        target = NSTextField(labelWithString: name)
        count = NSTextField(labelWithString: amount)
        // Shift+D と hard はキャンセルから始め、実行を選んだときだけボタンを赤くする。
        let red = NSColor(srgbRed: 0.76, green: 0.16, blue: 0.18, alpha: 1)
        cancel = GitPanelButton(title: scope == .message ? "キャンセル  Esc" : "キャンセル", hoverColor: PaneStyle.buttonHover,
                                fillColor: scope == .entireWorktree ? PaneStyle.discardAllCancel : PaneStyle.button)
        if scope == .entireWorktree {
            cancel.keyboardFocus = true
            restore = GitPanelButton(title: action, hoverColor: PaneStyle.buttonHover,
                                     fillColor: PaneStyle.discardAllCancel, focusColor: red)
        } else {
            let darkRed = NSColor(srgbRed: 0.64, green: 0.10, blue: 0.13, alpha: 1)
            restore = GitPanelButton(title: scope == .message ? action + "  Enter" : action, hoverColor: darkRed,
                                     hoverTextColor: .white, fillColor: red, textColor: .white)
        }
        warning = scope == .entireWorktree ? NSImageView() : nil
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        if let warning {
            title.textColor = PaneStyle.discardAllAccent
            warning.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 100, weight: .medium))
            warning.contentTintColor = PaneStyle.discardAllAccent
            warning.alphaValue = 0.15
            warning.setAccessibilityElement(false)
            addSubview(warning)
        }
        root.font = .systemFont(ofSize: 12)
        root.textColor = .secondaryLabelColor
        target.font = .systemFont(ofSize: 13, weight: .medium)
        count.font = target.font
        count.alignment = .right
        for label in [root, target] { label.lineBreakMode = .byTruncatingMiddle }
        more.font = root.font
        more.textColor = .secondaryLabelColor
        for label in [title, root, target, count, more] { addSubview(label) }
        for button in [cancel, restore] {
            button.target = self
            button.action = #selector(choose(_:))
            addSubview(button)
        }
        setAccessibilityRole(.group)
        setAccessibilityLabel(title.stringValue)
    }

    required init?(coder: NSCoder) { fatalError() }
    private func addNote(_ text: String, secondary: Bool = false) {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12)
        if secondary { label.textColor = .secondaryLabelColor }
        notes.append(label)
        addSubview(label)
    }
    override var acceptsFirstResponder: Bool { true }

    @objc private func choose(_ sender: NSButton) { finish?(sender === restore) }

    func handle(_ event: NSEvent) {
        guard !event.isARepeat else { return }
        switch KeyStroke(event: event) {
        case KeyStroke("\r"): finish?(scope != .entireWorktree || restore.keyboardFocus)
        case KeyStroke("\u{1b}"): finish?(false)
        case KeyStroke("\t") where scope == .entireWorktree:
            restore.keyboardFocus.toggle()
            cancel.keyboardFocus = !restore.keyboardFocus
        default: break
        }
    }

    override func mouseDown(with event: NSEvent) {
        if !panel.contains(convert(event.locationInWindow, from: nil)) { finish?(false) }
    }

    override func layout() {
        super.layout()
        let width = min(520, max(0, bounds.width - 24))
        // 高さが足りないときは一覧を省く。対象・件数・変更を破棄する警告とボタンは残す。
        let available = bounds.height - 8
        let base = 114 + 17 * CGFloat(notes.count) + (root.stringValue.isEmpty ? 0 : 17)
        let list = rows.isEmpty ? 0 : 10 + 18 * CGFloat(rows.count + (more.stringValue.isEmpty ? 0 : 1))
        let compact = base > available
        let showList = !rows.isEmpty && base + list <= available
        let height = compact ? 80 + 16 * CGFloat(notes.count) : base + (showList ? list : 0)
        panel = NSRect(x: floor(bounds.midX - width / 2), y: floor(bounds.midY - height / 2),
                       width: width, height: height)
        let inset: CGFloat = compact ? 5 : 14
        var row = NSRect(x: panel.minX + 16, y: panel.maxY - inset - 20, width: width - 32, height: 20)
        title.frame = row
        row.origin.y -= compact ? 18 : 24
        let countWidth = count.stringValue.isEmpty ? 0 : ceil(count.intrinsicContentSize.width) + 8
        count.frame = NSRect(x: row.maxX - countWidth, y: row.minY, width: countWidth, height: 19)
        target.frame = NSRect(x: row.minX, y: row.minY, width: row.width - countWidth, height: 19)
        root.isHidden = compact || root.stringValue.isEmpty
        row.size.height = 17
        if !root.isHidden {
            row.origin.y -= 17
            root.frame = row
        }
        if showList { row.origin.y -= 10 }
        for (badge, name) in rows {
            badge.isHidden = !showList
            name.isHidden = !showList
            guard showList else { continue }
            row.origin.y -= 18
            badge.frame = NSRect(x: row.minX, y: row.minY, width: 16, height: 16)
            name.frame = NSRect(x: row.minX + 20, y: row.minY, width: row.width - 20, height: 17)
        }
        more.isHidden = !showList || more.stringValue.isEmpty
        if !more.isHidden {
            row.origin.y -= 18
            more.frame = row
        }
        row.origin.y -= compact ? 2 : 10
        for note in notes {
            row.origin.y -= compact ? 16 : 17
            note.frame = row
        }
        restore.frame.origin = NSPoint(x: panel.maxX - 16 - restore.frame.width, y: panel.minY + inset)
        cancel.frame.origin = NSPoint(x: restore.frame.minX - 10 - cancel.frame.width, y: restore.frame.minY)
        if let warning {
            let space = target.frame.minY - restore.frame.maxY
            let size = min(108, space)
            warning.frame = NSRect(x: panel.maxX - 20 - size, y: restore.frame.maxY + floor((space - size) / 2),
                                   width: size, height: size)
        }
        for button in [cancel, restore] { button.updateHover() }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.32).setFill()
        bounds.fill()
        let shape = NSBezierPath(roundedRect: panel, xRadius: 9, yRadius: 9)
        (warning == nil ? PaneStyle.preview : PaneStyle.discardAllBackground).setFill()
        shape.fill()
        (warning == nil ? PaneStyle.tabDivider : PaneStyle.discardAllAccent.withAlphaComponent(0.65)).setStroke()
        shape.stroke()
    }
}
