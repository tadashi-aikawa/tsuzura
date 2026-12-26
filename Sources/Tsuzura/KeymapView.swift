import AppKit
import TsuzuraCore

/// オーバーレイはウィンドウ全体を覆い、手前のパネルだけを中央に配置する。
final class KeymapView: NSView {
    private typealias Section = (String, [(String, String)])
    private static let copyPaths = ("yf  yp  yr", "名前・絶対パス・Git相対パス")
    private static let gitSections: [Section] = [
        ("サイドバー", [
            ("Tab", "ファイル・見出しを切り替え"),
            ("j  k or ↓  ↑", "次・前のファイルまたは見出し"),
            ("gg  G", "先頭・末尾へ"),
            ("/  ?", "パスまたは見出しを下・上へ検索"),
            ("n  N", "同じ方向・逆方向に再検索"),
            ("Enter", "ファイルを編集・フォルダを開く"),
            ("o", "フォルダを新しいタブで開く"),
            copyPaths,
        ]),
        ("ファイルとリポジトリ", [
            ("gz", "リポジトリを選んでGitビューを開く"),
            ("z  e", "以前のフォルダ・最近更新されたファイル"),
            ("f", "選んだ行の作業ツリーの配下を検索"),
            ("r", "最近開いたファイル"),
        ]),
        ("未コミット変更", [
            ("Space", "ステージ・アンステージ"),
            ("a", "全件ステージ・アンステージ"),
            ("d  D", "未ステージの変更を戻す・全件戻す"),
            ("c", "コミットメッセージを編集"),
            ("C", "直前のコミットを修正"),
        ]),
        ("コミットグラフ", [
            ("J  K or ⇧↓  ⇧↑", "次・前の行"),
            ("F", "件名・作者・hashで絞り込む"),
            ("v", "範囲選択を開始・終了"),
            ("Esc", "範囲・固定の解除、ハイライトの消去"),
            ("b", "ブランチとタグの一覧を表示・非表示"),
            ("B", "固定したブランチへ切り替え"),
            ("P", "今のブランチをpush"),
            ("R", "グラフと差分を再読み込み"),
        ]),
        ("差分と画像", [
            ("⌘C", "選択した本文をコピー"),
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
            ("j  k", "下・上へ"),
            ("Space  j  k", "Git差分のある次・前の項目へ"),
            ("gg  G", "先頭・末尾へ"),
            ("h or -", "親フォルダへ"),
            ("l or Enter", "開く"),
            ("gx", "既定のアプリで開く"),
            ("Ctrl+O or ⌘O", "履歴を戻る"),
            ("Ctrl+I or ⌘I", "履歴を進む"),
            (".  P", "隠しファイル・プレビューの表示切替"),
            (",m  ,M  ,,", "更新の古い順・新しい順・標準"),
        ]),
        ("検索とパス入力", [
            ("/  ?", "名前を下・上へ検索"),
            ("n  N", "同じ方向・逆方向に再検索"),
            ("s", "表示中の行へジャンプ"),
            ("f  F", "配下の名前・全文を検索"),
            ("z  e", "以前のフォルダ・最近更新されたファイル"),
            ("r", "最近開いたファイル"),
            ("⌘L  i  a", "パスを全選択・空欄・末尾から入力"),
            ("gr  gs  gl", "Gitルート・変更一覧・Gitビュー"),
            ("gz", "リポジトリを選んでGitビューを開く"),
        ]),
        ("ファイル操作", [
            ("v  Esc", "範囲選択を切り替え・選択解除"),
            ("yy  x  p", "コピー・切り取り・貼り付け"),
            ("dd", "ゴミ箱へ移動"),
            ("y  d", "選択中の項目をコピー・ゴミ箱へ移動"),
            ("c  o", "名前の変更・新規作成"),
            ("u", "取り消し"),
            ("Ctrl+R or ⌘R", "やり直し"),
            copyPaths,
        ]),
        ("ペイン", [
            ("Ctrl+W  v  s", "右・下に分割"),
            ("Ctrl+W  h  j  k  l", "左・下・上・右へ"),
            ("Ctrl+W  w  =", "次へ・大きさをそろえる"),
            ("Ctrl+W  c  o", "閉じる・ほかを閉じる"),
            ("Ctrl+Enter or ⌘Enter", "行・候補を右に開く"),
            ("Ctrl+S or ⌘S", "カーソル行を下に開く"),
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

    private static let rowHeight: CGFloat = 24
    private static let padding: CGFloat = 22
    private static let headerHeight: CGFloat = 44

    private let rows = Rows()
    let panel = NSView()
    let scroll = NSScrollView()
    private let title: NSTextField
    private let hint = NSTextField(labelWithString: "")
    private var groups: [NSView] = []

    init(git: Bool) {
        title = NSTextField(labelWithString: git ? "Gitビューのキーマップ" : "エクスプローラーのキーマップ")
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
            (git ? "⌘T or :tabnew" : "t or ⌘T or :tabnew", "新しいタブ"),
            ("gt  gT", "次・前のタブ"),
            ("Ctrl+Tab or ⌘⇧]", "次のタブ"),
            ("Ctrl+⇧Tab or ⌘⇧[", "前のタブ"),
            (":tabc", "タブを閉じる"),
            ("⌘W", "タブを閉じる・最後なら隠す"),
            ("q or :q or ZZ or ZQ", git ? "Gitビューを閉じる" : "ペインを閉じる・最後なら隠す"),
            ("g?", "キーマップを表示"),
        ])
        groups = ((git ? Self.gitSections : Self.explorerSections) + [tabs]).map(Self.makeGroup)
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
        // 末尾のタブ操作と、その手前の2組は両ビューで同じ列に置く。
        let sections = groups.dropLast()
        let left = sections.dropLast(2), right = sections.suffix(2), common = groups[sections.endIndex]
        let leftWidth = left.map(\.frame.width).max() ?? 0
        let rightWidth = right.map(\.frame.width).max() ?? 0
        let tabWidth = common.frame.width
        // フォントの実測幅が大きいときは、列を減らす前にパネルの左右の余白を使う。
        let columnsWidth = leftWidth + rightWidth + tabWidth
        let scrollerWidth: CGFloat = 17
        let threeColumnWidth = columnsWidth + 96 + scrollerWidth
        let width = min(max(1048, threeColumnWidth), max(0, bounds.width - 24))
        let available = width - scrollerWidth
        let three = width >= threeColumnWidth
        let two = available >= max(leftWidth + rightWidth + 64, tabWidth + padding * 2)
        func place(_ column: ArraySlice<NSView>, x: CGFloat) -> CGFloat {
            var y = padding
            for group in column {
                group.frame.origin = NSPoint(x: x, y: y)
                y = group.frame.maxY + padding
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
            common.frame.origin = NSPoint(x: divider + gap, y: padding)
            height = max(first, second, common.frame.maxY + padding)
        } else {
            let y: CGFloat
            if two {
                let gap = floor((available - leftWidth - rightWidth) / 4)
                y = max(place(left, x: gap), place(right, x: leftWidth + 3 * gap))
            } else {
                y = place(sections, x: padding)
            }
            commonOrigin = NSPoint(x: 0, y: y)
            common.frame.origin = NSPoint(x: groups[0].frame.minX, y: y + padding)
            height = common.frame.maxY + padding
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
