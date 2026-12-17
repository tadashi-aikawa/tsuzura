import AppKit
import TsuzuraCore

/// ペインを分割していても、ウィンドウ全体の幅を使って表示する。
final class KeymapView: NSView {
    private typealias Section = (String, [(String, String)])
    private static let gitSections: [Section] = [
        ("ファイルツリー", [
            ("j  k", "次・前のファイル"),
            ("/  ?", "パスを下・上へ検索"),
            ("n  N", "同じ方向・逆方向に再検索"),
            ("p  P", "逆方向に再検索"),
            ("Enter  e", "ファイルを編集・フォルダを開く"),
            ("o", "フォルダを新しいタブで開く"),
        ]),
        ("コミットグラフ", [
            ("J  K", "次・前の行"),
            ("F  f", "件名・作者・hashで絞り込む"),
            ("v", "範囲選択を開始・終了"),
            ("Esc", "範囲選択・固定を解除"),
            ("b", "ブランチとタグの一覧を表示・非表示"),
            ("r", "グラフと差分を再読み込み"),
        ]),
        ("差分", [
            ("d  u", "半ページ下・上へ"),
            ("gg  G", "先頭・末尾へ"),
            ("]  [", "次・前の変更"),
            ("Ctrl+J  Ctrl+K", "次・前の変更"),
            ("s", "左右・1列を切り替え"),
            ("t", "描画・ソースを切り替え"),
            ("i", "画像の表示方法を切り替え"),
            ("Space", "変更前・変更後の画像を切り替え"),
        ]),
    ]
    private static let explorerSections: [Section] = [
        ("移動と表示", [
            ("j  k", "下・上へ"),
            ("gg  G", "先頭・末尾へ"),
            ("h  -", "親フォルダへ"),
            ("l  Enter", "開く"),
            ("gx", "既定のアプリで開く"),
            ("Ctrl+O  ⌘O", "履歴を戻る"),
            ("Ctrl+I  ⌘I", "履歴を進む"),
            (".  P", "隠しファイル・プレビューの表示切替"),
            (",m  ,M  ,,", "更新の古い順・新しい順・標準"),
        ]),
        ("検索とパス入力", [
            ("/  ?", "名前を下・上へ検索"),
            ("n  N", "同じ方向・逆方向に再検索"),
            ("s", "表示中の行へジャンプ"),
            ("f  F", "配下の名前・全文を検索"),
            ("z  e", "以前のフォルダ・最近のファイル"),
            ("⌘L  i  a", "パスを全選択・空欄・末尾から入力"),
            ("gr  gs  gl", "Gitルート・変更一覧・Gitビュー"),
        ]),
        ("ファイル操作", [
            ("v  Esc", "範囲選択を切り替え・選択解除"),
            ("yy  x  p", "コピー・切り取り・貼り付け"),
            ("dd", "ゴミ箱へ移動"),
            ("y  d", "選択中の項目をコピー・ゴミ箱へ移動"),
            ("r  o", "改名・新規作成"),
            ("u  Ctrl+R / ⌘R", "取り消し・やり直し"),
        ]),
        ("ペイン", [
            ("Ctrl+W  v / s", "右・下に分割"),
            ("Ctrl+W  h j k l", "左・下・上・右のペインへ"),
            ("Ctrl+W  w / =", "次のペインへ・大きさをそろえる"),
            ("Ctrl+W  c / o", "閉じる・今のペインだけ残す"),
        ]),
    ]

    private final class Rows: NSView {
        override var isFlipped: Bool { true }
    }

    let scroll = NSScrollView()
    private let rows = Rows()
    private let title: NSTextField
    private let hint = NSTextField(labelWithString: "j k  スクロール　Esc  閉じる")

    init(git: Bool) {
        title = NSTextField(labelWithString: git ? "Gitビューのキーマップ" : "エクスプローラーのキーマップ")
        super.init(frame: .zero)
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        addSubview(title)
        addSubview(hint)
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = rows
        addSubview(scroll)
        let common: [Section] = [
            ("名前とパスのコピー", [
                ("yf  yp  yr", "名前・絶対パス・Git相対パス"),
            ]),
            ("タブとウィンドウ", [
                (git ? "⌘T  :tabnew" : "t  ⌘T  :tabnew", "新しいタブ"),
                ("gt  gT", "次・前のタブ"),
                ("Ctrl+Tab  ⌘⇧]", "次のタブ"),
                ("Ctrl+⇧Tab  ⌘⇧[", "前のタブ"),
                (":tabc", "タブを閉じる"),
                ("⌘W", "タブを閉じる・最後なら隠す"),
                ("q  :q", git ? "Gitビューを閉じる" : "ペインを閉じる・最後なら隠す"),
                ("g?", "キーマップを表示"),
            ]),
        ]
        var y: CGFloat = 0
        for (name, bindings) in (git ? Self.gitSections : Self.explorerSections) + common {
            let heading = NSTextField(labelWithString: name)
            heading.font = .systemFont(ofSize: 12, weight: .semibold)
            heading.textColor = PaneStyle.mode
            heading.frame = NSRect(x: 0, y: y + 8, width: 240, height: 20)
            rows.addSubview(heading)
            y += 32
            for (key, action) in bindings {
                let keys = NSTextField(labelWithString: key)
                keys.font = PaneFont.monospaced(ofSize: 12, weight: .medium)
                keys.frame = NSRect(x: 0, y: y, width: 132, height: 20)
                rows.addSubview(keys)
                let label = NSTextField(labelWithString: action)
                label.font = .systemFont(ofSize: 12)
                label.frame = NSRect(x: 134, y: y, width: 270, height: 20)
                rows.addSubview(label)
                y += 23
            }
        }
        rows.frame.size = NSSize(width: 404, height: y + 8)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func draw(_ dirtyRect: NSRect) {
        PaneStyle.list.setFill()
        bounds.fill()
        PaneStyle.divider.setFill()
        NSRect(x: 0, y: bounds.height - 38, width: bounds.width, height: 1).fill()
    }

    override func layout() {
        super.layout()
        let inset = max(12, (bounds.width - 440) / 2)
        title.frame = NSRect(x: inset, y: bounds.height - 29, width: 222, height: 21)
        hint.frame = NSRect(x: bounds.width - inset - 160, y: bounds.height - 26, width: 160, height: 18)
        scroll.frame = NSRect(x: inset, y: 0, width: bounds.width - inset * 2, height: max(0, bounds.height - 38))
        rows.frame.size.width = scroll.contentSize.width
    }

    func handle(_ key: KeyStroke?) {
        let clip = scroll.contentView
        let step: CGFloat = switch key {
        case KeyStroke("j"): 23
        case KeyStroke("k"): -23
        case KeyStroke("d"), KeyStroke(" "): clip.bounds.height / 2
        case KeyStroke("u"): -clip.bounds.height / 2
        default: 0
        }
        let y = min(max(0, rows.bounds.height - clip.bounds.height), max(0, clip.bounds.minY + step))
        clip.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(clip)
    }
}
