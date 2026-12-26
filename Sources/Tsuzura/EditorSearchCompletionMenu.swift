import AppKit
import TsuzuraCore

@MainActor
final class EditorSearchCompletionMenu {
    private let list = PathCompletionList()
    private weak var editor: FileEditorView?
    private weak var field: NSTextField?
    private var scan: Task<Void, Never>?
    private var leadingText = ""
    private var offset = 0

    init(in pane: NSView, above field: NSTextField, editor: FileEditorView) {
        self.field = field
        self.editor = editor
        list.availableHeight = { [weak editor] in
            // 検索を始めてすぐ補完すると、検索欄の分だけ本文が縮む前の高さが残っている。
            editor?.superview?.layoutSubtreeIfNeeded()
            return editor?.bounds.height ?? 0
        }
        list.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(list)
        NSLayoutConstraint.activate([
            list.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: field.topAnchor, constant: -2),
        ])
        list.chooseRow = { [weak self] row in self?.select(row) }
    }

    func dismiss() {
        scan?.cancel()
        scan = nil
        if !list.isHidden { list.show(words: []) }
    }

    func close() {
        dismiss()
        list.removeFromSuperview()
    }

    func cycle(backward: Bool, input: String) {
        let step = backward ? -1 : 1
        if let row = list.selectedRow, !list.words.isEmpty {
            select((row + step + list.words.count) % list.words.count)
            return
        }
        if scan != nil { offset += step; return }
        guard let request = editor?.model.wordCompletion(for: input) else { return }
        leadingText = request.leadingText
        offset = backward ? -1 : 0
        if request.usesBackgroundScan {
            scan = Task { [weak self] in
                let words = await request.backgroundCandidates()
                guard !Task.isCancelled, let self else { return }
                scan = nil
                show(words)
            }
        } else { show(request.candidates()) }
    }

    private func show(_ words: [String]) {
        guard !words.isEmpty, editor != nil, field?.currentEditor() != nil else { return }
        list.show(words: words)
        select((offset % words.count + words.count) % words.count)
    }

    private func select(_ row: Int) {
        guard list.words.indices.contains(row), let input = field?.currentEditor() as? NSTextView,
              !input.hasMarkedText() else { return }
        let value = leadingText + list.words[row]
        list.select(row)
        input.string = value
        input.setSelectedRange(NSRange(location: value.utf16.count, length: 0))
        input.scrollRangeToVisible(input.selectedRange())
        editor?.previewSearch(value)
    }
}
