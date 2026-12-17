import AppKit
import TsuzuraCore

@MainActor
enum GitSyncAlert {
    static func permission(_ plan: GitSync) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "この作業ツリーでGitの実行を許可しますか？"
        alert.informativeText = """
        Git設定やフックからプログラムが起動することがあります。信頼できる場合だけ許可してください。
        TSUZURAを終了するまで、この作業ツリーと接続先の許可を覚えます。
        """
        alert.accessoryView = output(plan.root.path + "\n\n" + plan.connections)
        confirm(alert, button: plan.action == .push ? "許可して送信内容を確認" : "許可して\(plan.action.rawValue)")
        return alert
    }

    static func push(_ plan: GitSync) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "送信先とコミットを確認してください"
        alert.informativeText = plan.pushSummary ?? ""
        alert.accessoryView = output(plan.commits.joined(separator: "\n"))
        confirm(alert, button: "↑ \(plan.commits.count)件をpush")
        return alert
    }

    private static func confirm(_ alert: NSAlert, button: String) {
        let cancel = alert.addButton(withTitle: "キャンセル")
        cancel.keyEquivalent = "\r"
        alert.addButton(withTitle: button).keyEquivalent = ""
        alert.window.initialFirstResponder = cancel
    }

    static func failure(_ title: String, detail: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.accessoryView = output(detail)
        alert.addButton(withTitle: "閉じる")
        return alert
    }

    private static func output(_ text: String) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 168))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let view = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        view.isEditable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 5, height: 6)
        view.font = PaneFont.preview
        view.string = text
        scroll.documentView = view
        return scroll
    }
}
