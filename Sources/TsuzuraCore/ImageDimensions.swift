import Foundation
import ImageIO
import UniformTypeIdentifiers

package extension UTType {
    var supportsImageDimensions: Bool {
        conforms(to: .image) && self != .pdf && self != .svg && identifier != "com.adobe.encapsulated-postscript"
    }
}

extension LocalFileSystem {
    public func readImageDimensions(_ url: URL) -> (width: Int, height: Int)? {
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }

        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let identifier = CGImageSourceGetType(source) as String?,
              UTType(identifier)?.supportsImageDimensions == true else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0 else { return nil }

        let orientation = (properties[kCGImagePropertyOrientation] as? UInt32)
            .flatMap(CGImagePropertyOrientation.init(rawValue:))
        switch orientation {
        case .left, .leftMirrored, .right, .rightMirrored: return (height, width)
        default: return (width, height)
        }
    }
}
