import AppKit
import TsuzuraCore

enum EditorShortcut {
    static let quickSwitch = "j"
    static let undo = "u", redo = "r", cut = "d", copy = "y", paste = "p"
    static let link = "gx", file = "gf", save = ":w", saveAndClose = "ZZ", close = ":q", keymap = "g?"
    static let escape = "Esc"
}

struct ListShortcut {
    let vim: String
    let key: String
    let modifiers: NSEvent.ModifierFlags

    init(_ vim: String = "", _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) {
        self.vim = vim
        self.key = key
        self.modifiers = modifiers
    }

    var keyLabel: String {
        let label: String = switch key {
        case "\r": "Enter"
        case "\u{f705}": "F2"
        case "\u{8}": "⌫"
        default: key.uppercased()
        }
        return (modifiers.contains(.command) ? "⌘" : "") + (modifiers.contains(.shift) ? "⇧" : "") + label
    }

    var alternatives: String {
        vim.replacingOccurrences(of: "⌃", with: "Ctrl+").replacingOccurrences(of: "↩", with: "Enter")
            + " or " + keyLabel
    }

    static let open = Self("l", "\r", []), right = Self("⌃↩", "\r"), down = Self("⌃S", "s")
    static let external = Self("gx"), rename = Self("c", "\u{f705}", [])
    // NSMenuItem の後退削除は 0x08。KeyStroke の 0x7f を渡すと前方削除になる。
    static let copy = Self("yy", "c"), cut = Self("x", "x"), paste = Self("p", "v"), trash = Self("dd", "\u{8}")
    static let copySelected = Self("y", copy.key), trashSelected = Self("d", trash.key)
    static let create = Self("o"), folder = Self("", "n", [.command, .shift])
    static let hidden = Self("."), standard = Self(",,"), newest = Self(",M"), oldest = Self(",m")
    static let undo = Self("u", "z"), redo = Self("⌃R", "z", [.command, .shift]), selectAll = Self("", "a")
    static let back = Self("⌃O", "o"), forward = Self("⌃I", "i"), parent = Self("h")
    static let preview = Self("P"), root = Self("gr"), git = Self("gl"), path = Self("", "l")
    static let find = Self("f"), grep = Self("F"), visited = Self("z"), history = Self("r")
    static let name = Self(GitShortcut.name), absolute = Self(GitShortcut.absolute), relative = Self(GitShortcut.relative)
    static let none = Self()
}

enum GitShortcut {
    static let open = "Enter", folder = "o", stage = "Space", discard = "d"
    static let name = "yf", absolute = "yp", relative = "yr"
    static let range = "v", switchBranch = "B", push = "P", copy = "c"
}

enum TabShortcut {
    static let new = "t", newCommand = ":tabnew", close = ":tabc"
    static let newEquivalent = "t", closeEquivalent = "w"
    static let newKeys = "⌘" + newEquivalent.uppercased() + " or " + newCommand
    static let reopen = ListShortcut("", "t", [.command, .shift])
    static let next = ListShortcut("gt", "]", [.command, .shift])
    static let previous = ListShortcut("gT", "[", [.command, .shift])
    static let movement = next.vim + "  " + previous.vim
}

enum LayoutShortcut {
    static let prefix = "Ctrl+W", right = "v", down = "s", close = "c"
    static let split = prefix + "  " + right + "  " + down
    static func hint(_ key: String) -> String { prefix.replacingOccurrences(of: "Ctrl+", with: "⌃") + " " + key }
}

/// オーバーレイはウィンドウ全体を覆い、手前のパネルだけを中央に配置する。
final class KeymapView: NSView {
    enum Context: String {
        case explorer = "エクスプローラー"
        case git = "Gitビュー"
        case editor = "エディター"
    }

    private typealias Section = (String, [(String, String)])
    private static let copyPaths = ([GitShortcut.name, GitShortcut.absolute, GitShortcut.relative].joined(separator: "  "),
                                    "名前・絶対パス・Git相対パス")
    private static let numberedTabs = ("⌘1〜⌘8  ⌘9", "左から1〜8番目・最後のタブ")
    private static let gitSections: [Section] = [
        ("サイドバー", [
            ("Tab", "ファイル・見出しを切り替え"),
            ("j  k or ↓  ↑", "次・前のファイルまたは見出し"),
            ("gg  G", "先頭・末尾へ"),
            ("/  ?", "パスまたは見出しを下・上へ検索"),
            ("n  N", "同じ方向・逆方向に再検索"),
            (GitShortcut.open, "ファイルを編集・フォルダを開く"),
            (GitShortcut.folder, "フォルダを新しいタブで開く"),
            copyPaths,
        ]),
        ("ファイルとリポジトリ", [
            ("gz", "リポジトリを選んでGitビューを開く"),
            (ListShortcut.visited.vim + "  e", "以前のフォルダ・最近更新されたファイル"),
            (ListShortcut.find.vim, "選んだ行の作業ツリーの配下を検索"),
            (ListShortcut.history.vim, "最近開いたファイル"),
        ]),
        ("未コミット変更", [
            (GitShortcut.stage, "ステージ・アンステージ"),
            ("a", "全件ステージ・アンステージ"),
            (GitShortcut.discard + "  D", "未ステージの変更を戻す・全件戻す"),
            ("c", "コミットメッセージを編集"),
            ("C", "直前のコミットを修正"),
        ]),
        ("コミットグラフ", [
            ("J  K or ⇧↓  ⇧↑", "次・前の行"),
            ("F", "件名・作者・hashで絞り込む"),
            (GitShortcut.range, "範囲選択を開始・終了"),
            ("Esc", "範囲・固定の解除、ハイライトの消去"),
            ("b", "ブランチとタグの一覧を表示・非表示"),
            (GitShortcut.switchBranch, "固定したブランチへ切り替え"),
            (GitShortcut.push, "今のブランチをpush"),
            ("R", "グラフと差分を再読み込み"),
        ]),
        ("差分と画像", [
            ("⌘" + GitShortcut.copy.uppercased(), "選択した本文をコピー"),
            ("PageDown  PageUp", "1ページ下・上へ"),
            ("Ctrl+D or ⌘D", "半ページ下へ"),
            ("Ctrl+U or ⌘U", "半ページ上へ"),
            ("]  [", "次・前の変更"),
            ("Ctrl+J  Ctrl+K", "次・前の変更"),
            ("m", "未ステージとステージ済みを切り替え"),
            ("s", "左右・1列を切り替え"),
            ("t", "描画・ソースを切り替え"),
            ("i", "画像の表示方法を切り替え"),
            ("x", "変更前・変更後の画像を切り替え"),
        ]),
    ]
    private static let explorerSections: [Section] = [
        ("移動と表示", [
            ("j  k or ↓  ↑", "下・上へ"),
            ("Space  j  k", "Git差分のある次・前の項目へ"),
            ("gg  G", "先頭・末尾へ"),
            ("Home  End", "先頭・末尾へ"),
            ("PageUp  PageDown", "1ページ上・下へ"),
            (ListShortcut.parent.vim + " or - or ←", "親フォルダへ"),
            ("→", "フォルダに入る"),
            (ListShortcut.open.alternatives, "開く"),
            (ListShortcut.external.vim, "既定のアプリで開く"),
            (ListShortcut.back.alternatives, "履歴を戻る"),
            (ListShortcut.forward.alternatives, "履歴を進む"),
            (ListShortcut.hidden.vim + "  " + ListShortcut.preview.vim, "隠しファイル・プレビューの切替"),
            ([ListShortcut.oldest, .newest, .standard].map(\.vim).joined(separator: "  "), "更新の古い順・新しい順・標準"),
        ]),
        ("検索とパス入力", [
            ("/  ?", "名前を下・上へ検索"),
            ("n  N", "同じ方向・逆方向に再検索"),
            ("s", "表示中の行へジャンプ"),
            (ListShortcut.find.vim + "  " + ListShortcut.grep.vim, "配下の名前・全文を検索"),
            (ListShortcut.visited.vim + "  e", "以前のフォルダ・最近更新されたファイル"),
            (ListShortcut.history.vim, "最近開いたファイル"),
            (ListShortcut.path.keyLabel + "  i  a", "パスを全選択・空欄・末尾から入力"),
            (ListShortcut.root.vim + "  gs  " + ListShortcut.git.vim, "Gitルート・変更一覧・Gitビュー"),
            ("gz", "リポジトリを選んでGitビューを開く"),
        ]),
        ("ファイル操作", [
            ("v  Esc", "範囲選択を切り替え・選択解除"),
            ("⇧↓  ⇧↑", "範囲を下・上へ伸縮"),
            ("⇧クリック", "クリックした行まで範囲選択"),
            ("⌘クリック", "1行の選択を切り替え"),
            (ListShortcut.selectAll.keyLabel, "すべてを選択"),
            ([ListShortcut.copy, .cut, .paste].map(\.vim).joined(separator: "  "), "コピー・切り取り・貼り付け"),
            ([ListShortcut.copy, .cut, .paste].map(\.keyLabel).joined(separator: "  "), "コピー・切り取り・貼り付け"),
            (ListShortcut.trash.alternatives, "ゴミ箱へ移動"),
            (ListShortcut.copySelected.vim + "  " + ListShortcut.trashSelected.vim, "選択中の項目をコピー・ゴミ箱へ移動"),
            (ListShortcut.rename.alternatives, "名前の変更"),
            (ListShortcut.create.vim, "新規作成"),
            (ListShortcut.folder.keyLabel, "フォルダを作成"),
            (ListShortcut.undo.vim, "取り消し"),
            (ListShortcut.redo.vim.replacingOccurrences(of: "⌃", with: "Ctrl+") + " or ⌘R", "やり直し"),
            (ListShortcut.undo.keyLabel + "  " + ListShortcut.redo.keyLabel, "取り消し・やり直し"),
            copyPaths,
        ]),
        ("ペイン", [
            (LayoutShortcut.split, "右・下に分割"),
            ("Ctrl+W  h  j  k  l", "左・下・上・右へ"),
            ("Ctrl+W  w  =", "次へ・大きさをそろえる"),
            (LayoutShortcut.prefix + "  " + LayoutShortcut.close + "  o", "閉じる・ほかを閉じる"),
            (ListShortcut.right.alternatives, "行・候補を右に開く"),
            (ListShortcut.down.alternatives, "カーソル行を下に開く"),
        ]),
    ]

    private static let editorSections: [Section] = [
        ("入力と保存", [
            ("i  a  o", "手前・後ろ・下の新しい行で入力"),
            (EditorShortcut.escape, "ノーマルモードに戻る"),
            (EditorShortcut.save + "  Enter", "保存"),
            (EditorShortcut.close + "  Enter", "閉じる"),
            (":wq  Enter", "保存して閉じる"),
            (EditorShortcut.saveAndClose + " or :x", "変更があれば保存して閉じる"),
            ("ZQ or :q!", "保存せずに閉じる"),
            (EditorShortcut.undo, "取り消し"),
            ("Ctrl+\(EditorShortcut.redo.uppercased()) or ⌘\(EditorShortcut.redo.uppercased())", "やり直し"),
            (EditorShortcut.keymap, "キーマップを表示"),
        ]),
        ("ガターのGit差分", [
            ("Space  j  k", "次・前の差分へ"),
            ("Space  d  u", "差分を表示・HEADに戻す"),
        ]),
        ("ペインとタブ", [
            (LayoutShortcut.split, "右・下に分割"),
            ("Ctrl+W  h  j  k  l", "左・下・上・右へ"),
            (TabShortcut.newKeys, "新しいタブ"),
            (TabShortcut.reopen.keyLabel, "閉じたタブを開き直す"),
            (TabShortcut.movement, "次・前のタブ"),
            numberedTabs,
            (TabShortcut.close, "タブを閉じる"),
        ]),
        ("ファイルとフォルダ", [
            ("⌘" + EditorShortcut.quickSwitch.uppercased() + " or Ctrl+J", "次のキーで候補を開く"),
            ("e  " + ListShortcut.visited.vim + "  g", "最近の更新・履歴・リポジトリ"),
            (ListShortcut.find.vim + "  " + ListShortcut.history.vim, "配下を検索・最近開いたファイル"),
            (EditorShortcut.file + "  gF", "パスかWikiリンクを開く・行番号も使う"),
            (EditorShortcut.link, "パスかURLを既定のアプリで開く"),
            ("Space  o", "ファイルのフォルダを開く"),
        ]),
        ("カーソル移動", [
            ("h  j  k  l", "左・下・上・右へ"),
            ("gj  gk", "折り返しを含めて下・上へ"),
            ("w  b  e", "次・前の単語へ・単語の末尾へ"),
            ("0  ^  $", "行頭・最初の非空白文字・行末へ"),
            ("gg  G", "先頭行・最終行へ"),
            ("{  }  %", "前・次の段落へ・対応する括弧へ"),
            ("f  t  F  T", "行内で文字を探す"),
            ("Ctrl+D or ⌘D", "半ページ下へ"),
            ("Ctrl+U or ⌘U", "半ページ上へ"),
            ("zz  zt  zb", "今の行を中央・上・下へ"),
            ((ListShortcut.back.vim + "  " + ListShortcut.forward.vim).replacingOccurrences(of: "⌃", with: "Ctrl+"),
             "ジャンプリストを戻る・進む"),
        ]),
        ("編集と範囲選択", [
            ("I  A  O", "行頭・行末・上の新しい行で入力"),
            ("x  r  J", "1文字削除・置換・行を連結"),
            ("\(EditorShortcut.cut)  c  \(EditorShortcut.copy)", "範囲を削除・変更・コピー"),
            ("dd  cc  yy", "行を削除・変更・コピー"),
            ("iw  aw  ip  ap", "単語・段落の範囲を指定"),
            (EditorShortcut.paste + "  P", "後ろ・手前に貼り付け"),
            ("v  V", "文字・行単位で選択"),
            ("gu  gU  g~", "小文字・大文字に変換・反転"),
            (">>  <<", "インデントを右・左へ"),
            ("gcc", "行のコメントを切り替え"),
            ("⌘A  ⌘X", "数値を増やす・減らす"),
            (".", "直前の変更を繰り返す"),
        ]),
        ("ジャンプと本文の検索", [
            ("s", "表示中の文字列へジャンプ"),
            ("/  ?", "下・上へ検索"),
            ("n  N", "同じ方向・逆方向に再検索"),
            ("*  #", "カーソル位置の語を下・上へ検索"),
            ("gn  gN", "次・前の一致を選択"),
            ("↑  ↓", "検索中に履歴をたどる"),
            ("Tab  ⇧Tab", "検索中に次・前の補完候補へ"),
        ]),
    ]

    private final class Keycap: NSTextField {
        override func draw(_ dirtyRect: NSRect) {
            let edge = effectiveAppearance.hasHighContrast ? NSColor.labelColor : NSColor.separatorColor
            let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
            PaneStyle.tabBar.setFill()
            outline.fill()
            edge.setStroke()
            outline.stroke()
            let text = attributedStringValue
            text.draw(at: NSPoint(x: floor((bounds.width - text.size().width) / 2),
                                 y: floor((bounds.height - text.size().height) / 2)))
        }
    }

    private final class Rows: NSView {
        override var isFlipped: Bool { true }
        var commonArea = NSRect.zero {
            didSet { if commonArea != oldValue { needsDisplay = true } }
        }

        override func draw(_ dirtyRect: NSRect) {
            PaneStyle.preview.setFill()
            commonArea.fill()
            PaneStyle.tabDivider.setFill()
            var line = commonArea
            if commonArea.minX > 0 { line.size.width = 1 } else { line.size.height = 1 }
            line.fill()
        }
    }

    private static let rowHeight: CGFloat = 21
    private static let padding: CGFloat = 22
    private static let headerHeight: CGFloat = 44

    private let rows = Rows()
    let panel = NSView()
    let scroll = NSScrollView()
    private let title: NSTextField
    private let hint = NSTextField(labelWithString: "")
    private var groups: [NSView] = []

    private let context: Context

    init(_ context: Context) {
        self.context = context
        title = NSTextField(labelWithString: context.rawValue + "のキーマップ")
        super.init(frame: .zero)
        addSubview(panel)
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 12
        panel.layer?.masksToBounds = true
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        panel.addSubview(title)
        panel.addSubview(hint)
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = rows
        panel.addSubview(scroll)

        let tabs: Section = ("タブとウィンドウ", [
            ((context == .git ? "" : TabShortcut.new + " or ") + TabShortcut.newKeys, "新しいタブ"),
            (TabShortcut.reopen.keyLabel, "閉じたタブを開き直す"),
            (TabShortcut.movement, "次・前のタブ"),
            ("Ctrl+Tab or " + TabShortcut.next.keyLabel, "次のタブ"),
            ("Ctrl+⇧Tab or " + TabShortcut.previous.keyLabel, "前のタブ"),
            Self.numberedTabs,
            (TabShortcut.close, "タブを閉じる"),
            ("⌘" + TabShortcut.closeEquivalent.uppercased(), "タブを閉じる・最後なら隠す"),
            ("q or :q or ZZ or ZQ", context == .git ? "Gitビューを閉じる" : "ペインを閉じる・最後なら隠す"),
            (EditorShortcut.keymap, "キーマップを表示"),
        ])
        let sections = switch context {
        case .git: Self.gitSections + [tabs]
        case .explorer: Self.explorerSections + [tabs]
        case .editor: Self.editorSections
        }
        groups = sections.map(Self.makeGroup)
        for group in groups { rows.addSubview(group) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    // キーの幅はグループごとに実測し、説明文の開始位置をそろえる。
    private static func makeGroup(_ section: Section) -> NSView {
        let group = NSView()
        let height = 26 + rowHeight * CGFloat(section.1.count)
        let heading = NSTextField(labelWithString: section.0)
        heading.font = .systemFont(ofSize: 12, weight: .semibold)
        heading.textColor = PaneStyle.mode
        heading.sizeToFit()
        heading.frame.origin = NSPoint(x: 0, y: height - heading.frame.height)
        group.addSubview(heading)
        let keyFont = PaneFont.monospaced(ofSize: 12, weight: .medium)
        var labels: [NSTextField] = []
        var widest: CGFloat = 0
        for (index, binding) in section.1.enumerated() {
            let y = height - 26 - CGFloat(index) * rowHeight - rowHeight / 2
            var x: CGFloat = 0
            for token in binding.0.split(separator: " ") {
                let alternative = token == "or"
                let field = alternative ? NSTextField(labelWithString: "or") : Keycap(labelWithString: String(token))
                field.font = alternative ? .systemFont(ofSize: 11) : keyFont
                field.textColor = alternative ? PaneStyle.gitIgnored : .labelColor
                if alternative {
                    field.sizeToFit()
                } else {
                    field.frame.size = NSSize(width: max(20, ceil(field.intrinsicContentSize.width) + 6), height: 19)
                }
                field.frame.origin = NSPoint(x: x, y: floor(y - field.frame.height / 2))
                group.addSubview(field)
                x = field.frame.maxX + 4
            }
            widest = max(widest, x - 4)
            let action = NSTextField(labelWithString: binding.1)
            action.font = .systemFont(ofSize: 12)
            action.textColor = PaneStyle.gitBranch
            action.sizeToFit()
            action.frame.origin.y = floor(y - action.frame.height / 2)
            labels.append(action)
            group.addSubview(action)
        }
        for label in labels { label.frame.origin.x = widest + 14 }
        group.frame.size = NSSize(width: group.subviews.map(\.frame.maxX).max() ?? 0, height: height)
        return group
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        NSColor.black.withAlphaComponent(dark ? 0.46 : 0.28).setFill()
        bounds.fill()
        let outline = NSBezierPath(roundedRect: panel.frame, xRadius: 12, yRadius: 12)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -8)
        shadow.shadowBlurRadius = 22
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.24)
        shadow.set()
        PaneStyle.list.setFill()
        outline.fill()
        NSGraphicsContext.restoreGraphicsState()
        PaneStyle.tabDivider.setStroke()
        outline.stroke()
        PaneStyle.tabDivider.setFill()
        NSRect(x: panel.frame.minX, y: panel.frame.maxY - Self.headerHeight,
               width: panel.frame.width, height: 1).fill()
    }

    override func layout() {
        super.layout()
        let margin: CGFloat = bounds.height < 400 ? 12 : Self.padding
        let padding = Self.padding
        // エディターはガイドの順で末尾の編集と検索を、ほかは共通のタブ操作を右端に置く。
        let last = groups.suffix(context == .editor ? 2 : 1)
        let sections = groups.dropLast(last.count)
        let left = sections.dropLast(2), right = sections.suffix(2)
        let leftWidth = left.map(\.frame.width).max() ?? 0
        let rightWidth = right.map(\.frame.width).max() ?? 0
        let tabWidth = last.map(\.frame.width).max() ?? 0
        // フォントの実測幅が大きいときは、列を減らす前にパネルの左右の余白を使う。
        let columnsWidth = leftWidth + rightWidth + tabWidth
        let scrollerWidth: CGFloat = 17
        let threeColumnWidth = columnsWidth + 96 + scrollerWidth
        let width = min(max(1048, threeColumnWidth), max(0, bounds.width - 24))
        let available = width - scrollerWidth
        let three = width >= threeColumnWidth
        let two = available >= max(leftWidth + rightWidth + 64, tabWidth + padding * 2)
        func place(_ column: ArraySlice<NSView>, x: CGFloat, top: CGFloat = 0) -> CGFloat {
            // 3列では既定の高さで全行が見えるようにグループ間の余白を詰める。
            let spacing: CGFloat = three ? 16 : padding
            var y = top + spacing
            for group in column {
                group.frame.origin = NSPoint(x: x, y: y)
                y = group.frame.maxY + spacing
            }
            return y
        }
        let commonOrigin: NSPoint
        let height: CGFloat
        if three {
            let gap = min(padding, floor((available - columnsWidth) / 6))
            let divider = min(max(leftWidth + rightWidth + 4 * gap, width - 370),
                              available - tabWidth - 2 * gap)
            let first = place(left, x: gap)
            let second = place(right, x: floor((divider + leftWidth - rightWidth) / 2))
            commonOrigin = NSPoint(x: divider, y: 0)
            height = max(first, second, place(last, x: divider + gap))
        } else {
            let y: CGFloat
            if two {
                let gap = floor((available - leftWidth - rightWidth) / 4)
                y = max(place(left, x: gap), place(right, x: leftWidth + 3 * gap))
            } else {
                y = place(sections, x: padding)
            }
            commonOrigin = NSPoint(x: 0, y: y)
            height = place(last, x: groups[0].frame.minX, top: y)
        }

        let body = min(height, max(0, bounds.height - margin * 2 - Self.headerHeight))
        let total = body + Self.headerHeight
        panel.frame = NSRect(x: floor((bounds.width - width) / 2), y: floor((bounds.height - total) / 2),
                             width: width, height: total)
        if scroll.hasVerticalScroller != (body < height) { scroll.hasVerticalScroller = body < height }
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: body)
        rows.frame.size = NSSize(width: scroll.contentSize.width, height: height)
        rows.commonArea = NSRect(origin: commonOrigin, size: NSSize(width: width - commonOrigin.x, height: height - commonOrigin.y))
        let navigation = width < 600 ? "↓ ↑  j k  PgDn PgUp　Esc" : "↓ ↑  j k  スクロール　PageDown PageUp  ページ移動　Esc  閉じる"
        let message = body < height ? navigation : "Esc  閉じる"
        if hint.stringValue != message { hint.stringValue = message }
        title.sizeToFit()
        hint.sizeToFit()
        title.frame.origin = NSPoint(x: padding, y: body + floor((Self.headerHeight - title.frame.height) / 2))
        hint.frame.origin = NSPoint(x: width - padding - hint.frame.width, y: body + floor((Self.headerHeight - hint.frame.height) / 2))
        needsDisplay = true
    }

    func handle(_ key: KeyStroke?) {
        let clip = scroll.contentView
        let step: CGFloat = switch key {
        case KeyStroke("j"), KeyStroke("\u{f701}"): Self.rowHeight
        case KeyStroke("k"), KeyStroke("\u{f700}"): -Self.rowHeight
        case KeyStroke("\u{f72d}"): clip.bounds.height
        case KeyStroke("\u{f72c}"): -clip.bounds.height
        case KeyStroke("d"), KeyStroke(" "): clip.bounds.height / 2
        case KeyStroke("u"): -clip.bounds.height / 2
        default: 0
        }
        let y = min(max(0, rows.bounds.height - clip.bounds.height), max(0, clip.bounds.minY + step))
        clip.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(clip)
    }
}
