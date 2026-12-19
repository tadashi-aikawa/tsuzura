import AppKit

@MainActor
enum GitSyncAlert {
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
        view.font = PaneFont.defaultPreview
        view.string = text
        scroll.documentView = view
        return scroll
    }
}
