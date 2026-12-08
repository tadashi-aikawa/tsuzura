import Foundation

public enum PathDestination: Sendable {
    case directory(URL)
    case file(URL)
}

func pathComponents(of path: String) -> [String] {
    // スラッシュ直後のファイル名が結合文字で始まっても、パスの区切りはバイト単位で扱う。
    path.utf8.split(separator: 0x2F).map { String(decoding: $0, as: UTF8.self) }
}

package struct PathInput: Sendable {
    let text: String
    let directory: URL
    let home: URL

    package init(_ text: String, directory: URL, home: URL) {
        self.text = text
        self.directory = directory
        self.home = home
    }

    var url: URL { resolve(text) }

    package var completionQuery: PathCompletionQuery {
        if text == "~" { return PathCompletionQuery(parent: home, prefix: "~/", fragment: "") }
        guard let slash = text.utf8.lastIndex(of: 0x2F) else {
            return PathCompletionQuery(parent: directory, prefix: "", fragment: text)
        }
        let end = text.utf8.index(after: slash)
        let prefix = String(decoding: text.utf8[..<end], as: UTF8.self)
        let fragment = String(decoding: text.utf8[end...], as: UTF8.self)
        return PathCompletionQuery(parent: resolve(prefix), prefix: prefix, fragment: fragment)
    }

    private func resolve(_ input: String) -> URL {
        let path: String
        if input == "~" { return home }
        if input.utf8.starts(with: [0x7E, 0x2F]) {
            let rest = String(decoding: input.utf8.dropFirst(2), as: UTF8.self)
            path = append(rest, to: home)
        } else if input.utf8.first == 0x2F {
            path = input
        } else {
            path = append(input, to: directory)
        }
        var components: [String] = []
        for component in pathComponents(of: path) {
            switch component {
            case ".": break
            case "..":
                if !components.isEmpty { components.removeLast() }
            default: components.append(component)
            }
        }
        return URL(filePath: "/" + components.joined(separator: "/"),
                   directoryHint: path.hasSuffix("/") ? .isDirectory : .notDirectory)
    }

    private func append(_ relativePath: String, to directory: URL) -> String {
        let base = directory.path
        return (base.hasSuffix("/") ? base : base + "/") + relativePath
    }

    package func destination(in fileSystem: any FileSystem) async -> PathDestination? {
        guard !text.isEmpty, !text.utf8.contains(0) else { return nil }
        return await FileIO.run { fileSystem.destination(forPath: url) }
    }
}

package struct PathCompletionQuery: Sendable {
    package let parent: URL
    let prefix: String
    let fragment: String

    package var parentKey: Data { Data(parent.path.utf8) }

    package func folders(in fileSystem: any DirectoryReading) async -> [String] {
        await FileIO.run {
            let rows = (try? fileSystem.contents(of: parent, showsHiddenFiles: true)) ?? []
            return rows.filter(\.isDirectory).sorted(by: FileEntry.listedBefore).map(\.name)
        }
    }

    package func completions(from folders: [String]) -> PathCompletions {
        let limit = 50
        let showsHidden = fragment.hasPrefix(".")
        var prefixMatches: [(String, [NSRange])] = []
        var substringMatches: [(String, [NSRange])] = []
        for name in folders where showsHidden || !name.hasPrefix(".") {
            if fragment.isEmpty {
                prefixMatches.append((name, []))
            } else if let match = name.range(of: fragment, options: [.caseInsensitive]) {
                let result = (name, [NSRange(match, in: name)])
                if match.lowerBound == name.startIndex { prefixMatches.append(result) }
                else if substringMatches.count < limit { substringMatches.append(result) }
            }
            if prefixMatches.count == limit { break }
        }
        let candidates = (prefixMatches + substringMatches.prefix(limit - prefixMatches.count)).map { name, ranges in
            PathCandidate(path: parent.appending(component: name, directoryHint: .isDirectory).path,
                          displayPath: name, matches: ranges, modificationDate: nil)
        }
        return PathCompletions(prefix: prefix, fragment: fragment, candidates: candidates, prefixMatchCount: prefixMatches.count)
    }
}

package struct PathCompletions: Sendable {
    let prefix: String
    let fragment: String
    package let candidates: [PathCandidate]
    var names: [String] { candidates.map(\.displayPath) }
    let prefixMatchCount: Int

    package enum Tab: Equatable {
        case replace(String)
        case selectFirst
    }

    package func text(for row: Int) -> String { prefix + candidates[row].displayPath }

    package func tab(selectedRow: Int?) -> Tab? {
        if let selectedRow { return .replace(text(for: selectedRow) + "/") }
        guard let first = names.first else { return nil }
        if prefixMatchCount <= 1 { return .replace(prefix + first + "/") }
        let common = names.prefix(prefixMatchCount).dropFirst().reduce(first) {
            $0.commonPrefix(with: $1, options: .caseInsensitive)
        }
        let extendsFragment = fragment.isEmpty ? !common.isEmpty :
            common.range(of: fragment, options: [.anchored, .caseInsensitive]).map { $0.upperBound < common.endIndex } == true
        if extendsFragment {
            return .replace(prefix + common)
        }
        return .selectFirst
    }
}
