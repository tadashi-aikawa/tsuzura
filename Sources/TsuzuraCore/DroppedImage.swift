import Foundation
import ImageIO
import UniformTypeIdentifiers

extension FileActions {
    package func droppedImages(at urls: [URL]) async -> [PasteSource] {
        await FileIO.run { urls.compactMap(fileSystem.droppedImage(at:)).map(PasteSource.copied) }
    }
}

extension LocalFileSystem {
    // 後でコピーするファイルのIDは、画像を検査する前に記録する。
    public func droppedImage(at url: URL) -> FileReference? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              UTType(filenameExtension: url.pathExtension)?.supportsImageDimensions == true,
              let file = try? reference(at: url),
              let image = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(image) as String?, UTType(type)?.supportsImageDimensions == true,
              CGImageSourceGetCount(image) > 0, CGImageSourceGetStatus(image) == .statusComplete else { return nil }
        return file
    }
}
