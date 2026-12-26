import Foundation
import UniformTypeIdentifiers

/// ペインいっぱいに表示できるファイルの種類。種類ごとに描く仕組みが違う。
package enum MediaKind: Equatable, Sendable {
    /// AVFoundationで再生する動画と音声。
    case player
    /// 画像と、Quick Lookが描ける3Dモデル。
    case quickLook
    /// Quick LookもAVFoundationも扱えず、WebKitで再生する動画。
    case webVideo
    /// Quick Lookのビューが白紙になり、WebKitで描くSVG。
    case webImage
    /// Quick Lookが扱えず、WebKitで描く3Dモデル。
    case webModel

    /// Quick Lookの拡張が受け付ける3Dモデル。FBXとBlenderのファイルはアイコンしか出ないので含めない。
    private static let quickLookModels: Set<String> = [
        "usdz", "usd", "usda", "usdc", "reality", "abc", "obj", "stl", "ply", "scn", "dae",
    ]

    /// ディスクを確かめて決める。リンク切れと、FIFOなど通常のファイルでないものは `nil`。
    package init?(_ url: URL, in fileSystem: some FileSystem) {
        guard fileSystem.isRegularFile(url) else { return nil }
        self.init(url)
    }

    /// 拡張子だけで決め、ファイルは読まない。表示できない種類なら `nil`。
    package init?(_ url: URL) {
        let name = url.pathExtension.lowercased()
        switch name {
        case "webm": self = .webVideo
        case "svg": self = .webImage
        case "glb": self = .webModel
        // システムではどちらもMPEG-2の動画だが、AVFoundationは再生できない。`.ts` と `.mts` はTypeScriptにも使う。
        case "ts", "mts", "m2ts": return nil
        case _ where Self.quickLookModels.contains(name): self = .quickLook
        default:
            guard let type = UTType(filenameExtension: name) else { return nil }
            if type.conforms(to: .image) { self = .quickLook }
            else if type.conforms(to: .movie) || type.conforms(to: .audio) { self = .player }
            else { return nil }
        }
    }
}
