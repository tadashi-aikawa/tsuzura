import Foundation

/// Gitビューの2つの境目で利用者が決めた大きさ。上段と下のコミットグラフの間の高さと、ファイルツリーとソース差分の間の幅。
/// どちらもドラッグで決めるまでは nil で、既定の大きさを使う。
///
/// 値はptの絶対値で持つ。グラフの行数とファイル名の長さはウィンドウの大きさに比例しないため、比率にしない。
/// ウィンドウのリサイズでは値を書き換えず、使う時点で最小の大きさに収める。全Gitビューで共有する。
/// ツリーの幅の最小と、幅を収める計算はWeb側(`scripts/git-view/diff.css` の `--tree-min`・`--diff-min`)にある。
package struct GitViewSplit: Equatable, Sendable {
    /// 上段とコミットグラフの間の帯の高さ。
    package static let gap: CGFloat = 7
    /// コミットグラフの最小の高さ。行2つと上下の余白。
    /// 2つの最小と帯の和は、ウィンドウの最小の大きさでタブの行があるときのGitビューの高さ(142 pt)に収める。
    package static let minimumGraphHeight: CGFloat = 68
    /// 上段(パスの行とソース差分)の最小の高さ。パスの行と差分の1〜2行。
    package static let minimumUpperHeight: CGFloat = 64
    /// 既定のグラフの高さの上限。これより低いGitビューでは上段と半分ずつにする。
    package static let defaultGraphHeight: CGFloat = 240

    package var graphHeight: CGFloat?
    package var treeWidth: CGFloat?

    package init(graphHeight: CGFloat? = nil, treeWidth: CGFloat? = nil) {
        self.graphHeight = graphHeight
        self.treeWidth = treeWidth
    }

    /// 高さ `total` のGitビューで、コミットグラフに割り当てる高さ。
    package func graph(in total: CGFloat) -> CGFloat {
        let space = max(0, total - Self.gap)
        let low = Self.minimumGraphHeight
        let high = space - Self.minimumUpperHeight
        // 両方の最小が収まらない低さでは、最小の大きさの比で分け、どちらも0にしない。
        guard high >= low else { return (space * low / (low + Self.minimumUpperHeight)).rounded(.down) }
        return min(high, max(low, graphHeight ?? min(Self.defaultGraphHeight, space / 2)))
    }

    /// 保存した値とWebから届いた値を受け取れるか。壊れた値は捨てて既定の大きさを使う。
    package static func validated(_ value: Double?) -> CGFloat? {
        guard let value, value.isFinite, value > 0, value <= 100_000 else { return nil }
        return CGFloat(value)
    }
}

/// Gitビューの差分の並べ方。描画差分とソース差分で共通の1つで、全Gitビューで共有する。
/// 生の値は差分のページ(`scripts/git-view/diff.js` の `layout`)とUserDefaultsへそのまま渡す。
package enum GitDiffLayout: String, Sendable {
    /// 左に変更前、右に変更後を並べる。既定。
    case split
    /// 1列に重ねる。
    case unified

    package var toggled: Self { self == .split ? .unified : .split }
}

/// Gitビューの画像の見せ方。TSUZURAで足したもので、parliamentには無い。並べ方と同じく全Gitビューで共有する。
/// 生の値は差分のページ(`scripts/git-view/diff.js` の `imageMode`)とUserDefaultsへそのまま渡す。
package enum GitImageMode: String, Sendable, CaseIterable {
    /// 新旧を並べる。既定。
    case pair
    /// 変わった画素を赤で塗った1枚にする。
    case highlight
    /// 同じ位置で新旧を切り替える。
    case flip

    /// `i` で巡る次の見せ方。
    package var next: Self {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}
