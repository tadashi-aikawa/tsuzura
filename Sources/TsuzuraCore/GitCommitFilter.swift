import Foundation

/// Gitビューのコミットグラフの絞り込み。parliamentの `commit-graph-filter.ts` と、欄のEnterのhashの判定を写した。
package enum GitCommitFilter {
    /// hashの前方一致は4字から。Gitの短縮hashの下限と同じ。
    /// `add`・`de` のような短い16進の語が、件名と無関係にhashの頭で当たらないようにする。
    static let minimumHashPrefix = 4

    /// 絞り込みの語。空白で区切り、大文字・小文字を区別しない。重なった語は1つにする。
    /// 発言やノートから写したhashに付いてくるバッククォートは、語ごとに外す。
    package static func terms(_ query: String) -> [String] {
        // parliamentと同じく、重なりは外す前の語で見て、外したあとに空の語を捨てる。
        var words: [String] = []
        for word in query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init) where !words.contains(word) {
            words.append(word)
        }
        return words.map(\.trimmingBackquotes).filter { !$0.isEmpty }
    }

    /// 件名・作者・hashで絞り込み、当たったコミットのhashを返す。語が無ければ nil。
    /// 語はすべて満たす(AND)。件名と作者は部分一致、hashは4字以上の前方一致。本文は照合しない。
    package static func hits(in commits: [GitCommitGraph.Commit], query: String) -> Set<String>? {
        let terms = terms(query)
        guard !terms.isEmpty else { return nil }
        var hits = Set<String>()
        for commit in commits {
            let subject = commit.subject.lowercased()
            let author = commit.author.lowercased()
            if terms.allSatisfy({ term in
                subject.contains(term) || author.contains(term)
                    || term.count >= minimumHashPrefix && commit.hash.hasPrefix(term)
            }) {
                hits.insert(commit.hash)
            }
        }
        return hits
    }

    /// 欄のEnterでhashとして開く語。7〜40字か64字の16進なら、前後の空白とバッククォートを外した小文字を返す。
    package static func hash(_ query: String) -> String? {
        let value = query.trimmingCharacters(in: .whitespaces).trimmingBackquotes
            .trimmingCharacters(in: .whitespaces).lowercased()
        guard value.count >= 7 && value.count <= 40 || value.count == 64,
              value.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else { return nil }
        return value
    }
}

private extension String {
    var trimmingBackquotes: String {
        var value = Substring(self)
        while value.first == "`" { value = value.dropFirst() }
        while value.last == "`" { value = value.dropLast() }
        return String(value)
    }
}
