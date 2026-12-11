import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import TsuzuraCore

private func withImageDimensionsFolder(_ test: (URL, LocalFileSystem) throws -> Void) throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: folder) }
    try test(folder, LocalFileSystem { _ in throw CocoaError(.featureUnsupported) })
}

private func bitmap(width: Int, height: Int, red: CGFloat = 0) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: red, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try #require(context.makeImage())
}

@Test(arguments: [
    (CGImagePropertyOrientation.up, 48, 32), (.upMirrored, 48, 32),
    (.down, 48, 32), (.downMirrored, 48, 32),
    (.left, 32, 48), (.leftMirrored, 32, 48),
    (.right, 32, 48), (.rightMirrored, 32, 48),
])
func imageDimensionsFollowJPEGOrientation(orientation: CGImagePropertyOrientation, width: Int, height: Int) throws {
    try withImageDimensionsFolder { folder, fs in
        let url = folder.appending(component: "orientation.jpg")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try bitmap(width: 48, height: 32),
                                   [kCGImagePropertyOrientation: orientation.rawValue] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let dimensions = try #require(fs.readImageDimensions(url))
        #expect(dimensions.width == width && dimensions.height == height)
    }
}

@Test func imageDimensionsUseTheCanvasOfAnAnimatedGIF() throws {
    try withImageDimensionsFolder { folder, fs in
        let url = folder.appending(component: "animation.gif")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil))
        let frameProperties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]] as CFDictionary
        for red: CGFloat in [0, 1] {
            CGImageDestinationAddImage(destination, try bitmap(width: 24, height: 16, red: red), frameProperties)
        }
        try #require(CGImageDestinationFinalize(destination))

        // 6バイトのGIFヘッダーに続くLogical Screen Descriptorで、フレームより大きな表示領域を指定する。
        var data = try Data(contentsOf: url)
        data.replaceSubrange(6..<10, with: [32, 0, 20, 0])
        try data.write(to: url)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 2)
        let dimensions = try #require(fs.readImageDimensions(url))
        #expect(dimensions.width == 32 && dimensions.height == 20)
    }
}

@Test func imageDimensionsReadHEIC() throws {
    try withImageDimensionsFolder { folder, fs in
        let url = folder.appending(component: "image.heic")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.heic.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try bitmap(width: 64, height: 48), nil)
        try #require(CGImageDestinationFinalize(destination))
        let dimensions = try #require(fs.readImageDimensions(url))
        #expect(dimensions.width == 64 && dimensions.height == 48)
    }
}

@Test func imageDimensionsExcludeVectorFormats() throws {
    try withImageDimensionsFolder { folder, fs in
        let pdf = folder.appending(component: "image.pdf")
        var box = CGRect(x: 0, y: 0, width: 48, height: 32)
        let context = try #require(CGContext(pdf as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()

        let svg = folder.appending(component: "image.svg")
        try Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="48" height="32"/>"#.utf8).write(to: svg)
        let eps = folder.appending(component: "image.eps")
        try Data("%!PS-Adobe-3.0 EPSF-3.0\n%%BoundingBox: 0 0 48 32\nshowpage\n".utf8).write(to: eps)
        for url in [pdf, svg, eps] {
            let type = try #require(UTType(filenameExtension: url.pathExtension))
            #expect(!type.supportsImageDimensions)
            #expect(fs.readImageDimensions(url) == nil)
        }
    }
}

@Test func imageDimensionsExcludeItemsThatAreNotRegularFiles() throws {
    try withImageDimensionsFolder { folder, fs in
        let directory = folder.appending(component: "directory.png", directoryHint: .isDirectory)
        let link = folder.appending(component: "missing-target.png")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appending(component: "missing.png"))
        #expect(fs.readImageDimensions(directory) == nil)
        #expect(fs.readImageDimensions(link) == nil)
    }
}
