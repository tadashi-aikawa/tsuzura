import Foundation

public enum PasteSource: Sendable {
    case external(URL)
    case copied(FileReference)

    var url: URL {
        switch self {
        case .external(let url): url
        case .copied(let file): file.url
        }
    }
}

public struct FileReport: Sendable {
    public enum Item: Sendable {
        case success(URL)
        case failure(name: String, reason: String)
    }

    public private(set) var items: [Item] = []

    public var destinations: [URL] {
        items.compactMap { if case .success(let url) = $0 { url } else { nil } }
    }

    public func deliveryFailed(_ reason: String) -> Self {
        var report = self
        report.items = items.map {
            if case .success(let url) = $0 { .failure(name: url.lastPathComponent, reason: reason) } else { $0 }
        }
        return report
    }

    public func message(verb: String, empty: String = "対象のファイルがありません") -> String {
        guard !items.isEmpty else { return empty }
        let failures = items.compactMap { item -> String? in
            if case .failure(let name, let reason) = item { return "「\(name)」\(reason)" }
            return nil
        }
        let count = items.count - failures.count
        var parts: [String] = []
        if count > 0 { parts.append("\(count)件を\(verb)") }
        if !failures.isEmpty { parts.append("\(failures.count)件失敗　" + failures.joined(separator: "、")) }
        return parts.joined(separator: "　")
    }

    @discardableResult
    mutating func record(_ name: String, operation: () throws -> URL) -> Bool {
        do {
            items.append(.success(try operation()))
            return true
        } catch {
            items.append(.failure(name: name, reason: error.localizedDescription))
            return false
        }
    }
}

public struct FileActions: Sendable {
    let fileSystem: any FileSystem
    public init(fileSystem: any FileSystem) { self.fileSystem = fileSystem }

    public func transferable(_ targets: [FileReference]) -> (files: [FileReference], report: FileReport) {
        var report = FileReport()
        let files = targets.filter { file in
            report.record(file.url.lastPathComponent) {
                try fileSystem.verify(file)
                return file.url
            }
        }
        return (files, report)
    }

    public func paste(_ sources: [PasteSource], into directory: URL) async -> FileReport {
        await FileIO.run {
            // FinderのURLには照合用のIDがない。先頭の大きなコピーを始める前に全件を記録する。
            let references = sources.map { source in
                Result {
                    switch source {
                    case .copied(let file): file
                    case .external(let url): try fileSystem.reference(at: url)
                    }
                }
            }
            var report = FileReport()
            for (source, reference) in zip(sources, references) {
                report.record(source.url.lastPathComponent) { try fileSystem.copy(reference.get(), into: directory) }
            }
            return report
        }
    }

    public func trash(_ targets: [FileReference]) async -> FileReport {
        var report = FileReport()
        for file in targets {
            let result: Result<URL, any Error>
            do {
                try await fileSystem.trash(file)
                result = .success(file.url)
            } catch {
                result = .failure(error)
            }
            report.record(file.url.lastPathComponent) { try result.get() }
        }
        return report
    }

    public func rename(_ source: FileReference, to name: String) async -> FileReport {
        await FileIO.run {
            var report = FileReport()
            report.record(source.url.lastPathComponent) { try fileSystem.rename(source, to: name) }
            return report
        }
    }

    public func create(_ name: String, in directory: URL) async -> FileReport {
        await FileIO.run {
            var report = FileReport()
            report.record(name) { try fileSystem.create(named: name, in: directory) }
            return report
        }
    }
}
