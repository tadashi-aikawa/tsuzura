import AppKit
import TsuzuraCore

/// ペイン内に重ねて、キー入力とファーストレスポンダーはエディターに残す。
final class EditorGitPreview: NSView {
    let content = NSTextView()
    let scroll = NSScrollView()

    init(_ previews: [EditorGitBase.Preview], beside line: NSRect, in editor: FileEditorView) {
        let text = NSMutableAttributedString()
        for preview in previews {
            if text.length > 0 { text.append(NSAttributedString(string: "\n\n", attributes: [.font: PaneFont.defaultPreview])) }
            text.append(Self.formatted(preview))
        }
        let x = editor.scrollView.frame.minX + 4
        let width = min(max(1, editor.bounds.width - x - 6), max(180, min(620, ceil(text.size().width) + 40)))
        let below = line.minY - 8, above = editor.bounds.maxY - line.maxY - 8
        let limit = min(320, max(above, below, 1))
        let measured = text.boundingRect(with: NSSize(width: max(1, width - 40), height: .greatestFiniteMagnitude),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading])
        let height = min(limit, ceil(measured.height) + 18)
        let y = below >= height || below >= above ? line.minY - height - 4 : line.maxY + 4
        super.init(frame: NSRect(x: x, y: floor(y), width: width, height: height))
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        let dropShadow = NSShadow()
        dropShadow.shadowOffset = NSSize(width: 0, height: -3)
        dropShadow.shadowBlurRadius = 9
        dropShadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
        shadow = dropShadow
        scroll.frame = bounds.insetBy(dx: 3, dy: 3)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        content.frame = NSRect(origin: .zero, size: scroll.contentSize)
        content.isEditable = false
        content.isSelectable = false
        content.drawsBackground = false
        content.isVerticallyResizable = true
        content.autoresizingMask = [.width]
        content.textContainer?.widthTracksTextView = true
        content.textContainerInset = NSSize(width: 3, height: 5)
        scroll.documentView = content
        content.textStorage?.setAttributedString(text)
        addSubview(scroll)
        setAccessibilityLabel("Git差分")
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        // 初期化中の描画用の外観は、アプリで固定した外観と異なることがある。
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = PaneStyle.candidates.cgColor
            layer?.borderColor = PaneStyle.divider.cgColor
        }
    }

    private static func formatted(_ preview: EditorGitBase.Preview) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let style = NSParagraphStyle.editorTabs(for: PaneFont.editor)
        style.headIndent = ("+ " as NSString).size(withAttributes: [.font: PaneFont.editor]).width
        func append(_ block: String, prefix: String, color: NSColor) {
            guard !block.isEmpty else { return }
            // 全面置換した長いファイルでも、開くたびに全文をTextKitでレイアウトしない。
            let truncated = block.utf8.count > 32 * 1024
            let body = truncated ? String(decoding: block.utf8.prefix(32 * 1024), as: UTF8.self) : block
            let rows = body.dropLast(body.hasSuffix("\n") ? 1 : 0).split(separator: "\n", omittingEmptySubsequences: false)
            let lines = prefix + rows.joined(separator: "\n" + prefix)
            result.append(NSAttributedString(string: lines, attributes: [
                .font: PaneFont.editor, .paragraphStyle: style, .foregroundColor: color,
            ]))
            if truncated || !body.hasSuffix("\n") {
                result.append(NSAttributedString(string: truncated ? "\n… 以下省略" : "\n\\ 末尾に改行なし",
                    attributes: [.font: PaneFont.defaultPreview, .foregroundColor: NSColor.secondaryLabelColor]))
            }
        }
        append(preview.before, prefix: "- ", color: PaneStyle.gitConflict)
        if !preview.after.isEmpty {
            result.append(NSAttributedString(string: "\n", attributes: [.font: PaneFont.editor]))
            append(preview.after, prefix: "+ ", color: PaneStyle.gitAdded)
        }
        return result
    }
}
