import Foundation

struct GitDescendantListing: Sendable {
    typealias End = GitWorktree.End

    struct Request {
        let directory: URL
        let deadline: ContinuousClock.Instant
        var onlyWorktreeRoot = false
    }

    static let outputLimit = 32 * 1024 * 1024
    typealias Reader = @Sendable (Request, @Sendable () -> Bool, inout Int, (Data) -> Bool) -> End

    let read: Reader

    init(read: @escaping Reader) { self.read = read }

    init(configurationHome: URL? = nil) {
        read = { request, isCancelled, remainingBytes, visit in
            guard remainingBytes > 0 else { return .outputLimit }
            guard let worktree = GitWorktree(containing: request.directory, onlyRoot: request.onlyWorktreeRoot,
                                             isCancelled: isCancelled),
                  let executable = GitWorktree.executable() else { return .unavailable }

            return worktree.read(["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "."],
                                 executable: executable, configurationHome: configurationHome, mode: .descendants,
                                 deadline: request.deadline, isCancelled: isCancelled,
                                 remainingBytes: &remainingBytes, visit: visit)
        }
    }
}

// Git は階層をまたいでパスを返す。元の出力と各パスの位置だけを保持し、
// フォルダを開く順番が来たときに直下の候補を取り出す。
struct GitDescendantPaths {
    struct Folder {
        fileprivate let indices: Range<Int>
        fileprivate let prefixLength: Int
    }

    private let data: Data
    private let paths: [Range<UInt32>]

    var root: Folder { Folder(indices: paths.indices, prefixLength: 0) }

    init(_ data: Data, while shouldContinue: () -> Bool) {
        var paths: [Range<UInt32>] = []
        var start = data.startIndex
        while shouldContinue(), let end = data[start...].firstIndex(of: 0) {
            let bytes = data[start..<end]
            let range = UInt32(start)..<UInt32(end)
            start = end + 1
            guard let components = Self.components(of: bytes) else { continue }
            let nameBytes = components.reduce(0) { $0 + $1.utf8.count }
            let separatorCount = bytes.last == 0x2F ? components.count : components.count - 1
            if bytes.count == nameBytes + separatorCount { paths.append(range) }
        }
        // 区切りの "/" を名前に使えるバイトより前に置くと、同じ子に属するパスが連続する。
        if shouldContinue() {
            data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var comparisons = 0
                try? paths.sort {
                    comparisons += 1
                    if comparisons % 1024 == 0, !shouldContinue() { throw CancellationError() }
                    return bytes[Int($0.lowerBound)..<Int($0.upperBound)].lexicographicallyPrecedes(
                        bytes[Int($1.lowerBound)..<Int($1.upperBound)], by: { lhs, rhs in
                            (lhs == 0x2F ? 0 : lhs) < (rhs == 0x2F ? 0 : rhs)
                        })
                }
            }
        }
        self.data = data
        self.paths = paths
    }

    static func components(of bytes: Data) -> [String]? {
        guard bytes.first != 0x2F, let path = String(bytes: bytes, encoding: .utf8) else { return nil }
        let components = pathComponents(of: path)
        guard !components.isEmpty,
              !components.contains(where: { $0 == "." || $0 == ".." || $0.lowercased() == ".git" }) else { return nil }
        return components
    }

    func enumerateChildren(of folder: Folder, while shouldContinue: () -> Bool,
                           visit: (String, Bool, Folder?) -> Void) {
        var index = folder.indices.lowerBound
        while index < folder.indices.upperBound, shouldContinue() {
            let start = Int(paths[index].lowerBound) + folder.prefixLength
            let end = Int(paths[index].upperBound)
            let nameBytes = data[start..<(data[start..<end].firstIndex(of: 0x2F) ?? end)]
            var inferredDirectory = false
            var firstDescendant: Int?
            while index < folder.indices.upperBound, shouldContinue() {
                let path = paths[index]
                let nameStart = Int(path.lowerBound) + folder.prefixLength
                let nameEnd = nameStart + nameBytes.count
                let pathEnd = Int(path.upperBound)
                guard nameEnd <= pathEnd, data[nameStart..<nameEnd] == nameBytes,
                      nameEnd == pathEnd || data[nameEnd] == 0x2F else { break }
                if nameEnd < pathEnd { inferredDirectory = true }
                if nameEnd + 1 < pathEnd, firstDescendant == nil { firstDescendant = index }
                index += 1
            }
            guard shouldContinue() else { return }
            let children = firstDescendant.map {
                Folder(indices: $0..<index, prefixLength: folder.prefixLength + nameBytes.count + 1)
            }
            visit(String(decoding: nameBytes, as: UTF8.self), inferredDirectory, children)
        }
    }
}
