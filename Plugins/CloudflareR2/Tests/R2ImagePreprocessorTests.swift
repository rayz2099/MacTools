import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import CloudflareR2Plugin

final class R2ImagePreprocessorTests: XCTestCase {

    func testPreprocessStripsExifAndGPSMetadataWhilePreservingFormat() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let srcURL = tempDir.appendingPathComponent("camera.jpg")
        try writeSampleJPEG(to: srcURL, width: 400, height: 300, includePrivacyMetadata: true)

        let cfg = makeConfig(imageFormat: .original, maxImageWidth: 0, stripMetadata: true)
        let prep = R2ImagePreprocessor(tempDirectory: tempDir)
        let output = try prep.preprocess(fileURL: srcURL, configuration: cfg)
        defer { output.cleanupIfTemporary() }

        XCTAssertTrue(output.isTemporary)
        XCTAssertEqual(output.fileURL.pathExtension.lowercased(), "jpg")

        let dstSource = try XCTUnwrap(CGImageSourceCreateWithURL(output.fileURL as CFURL, nil))
        let props = CGImageSourceCopyPropertiesAtIndex(dstSource, 0, nil) as? [CFString: Any]
        let exif = props?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        XCTAssertNil(exif?[kCGImagePropertyExifUserComment])
        XCTAssertNil(props?[kCGImagePropertyGPSDictionary])
        XCTAssertNil(props?[kCGImagePropertyIPTCDictionary])
    }

    func testPreprocessDownscalesImagesExceedingMaxWidth() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let srcURL = tempDir.appendingPathComponent("wide.png")
        try writeSamplePNG(to: srcURL, width: 200, height: 100)

        let cfg = makeConfig(imageFormat: .original, maxImageWidth: 80, stripMetadata: true)
        let prep = R2ImagePreprocessor(tempDirectory: tempDir)
        let output = try prep.preprocess(fileURL: srcURL, configuration: cfg)
        defer { output.cleanupIfTemporary() }

        XCTAssertTrue(output.isTemporary)
        let dstSource = try XCTUnwrap(CGImageSourceCreateWithURL(output.fileURL as CFURL, nil))
        let props = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(dstSource, 0, nil) as? [CFString: Any]
        )
        let pixelWidth = props[kCGImagePropertyPixelWidth] as? Int
        let pixelHeight = props[kCGImagePropertyPixelHeight] as? Int
        XCTAssertEqual(pixelWidth, 80)
        XCTAssertEqual(pixelHeight, 40)
    }

    func testPreprocessConvertsPNGToJPEG() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let srcURL = tempDir.appendingPathComponent("shot.png")
        try writeSamplePNG(to: srcURL, width: 64, height: 64)

        let cfg = makeConfig(imageFormat: .jpeg, imageQuality: 80, maxImageWidth: 0, stripMetadata: true)
        let prep = R2ImagePreprocessor(tempDirectory: tempDir)
        let output = try prep.preprocess(fileURL: srcURL, configuration: cfg)
        defer { output.cleanupIfTemporary() }

        XCTAssertTrue(output.isTemporary)
        XCTAssertEqual(output.fileURL.pathExtension.lowercased(), "jpg")
        let dstSource = try XCTUnwrap(CGImageSourceCreateWithURL(output.fileURL as CFURL, nil))
        let typeID = CGImageSourceGetType(dstSource) as String?
        XCTAssertEqual(typeID, UTType.jpeg.identifier)
    }

    func testWebPEncodingUsesInjectedEncoderAndMissingBinaryFailsExplicitly() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let srcURL = tempDir.appendingPathComponent("clip.png")
        try writeSamplePNG(to: srcURL, width: 40, height: 40)

        let mockEncoder = WebPEncoderMock()
        let prepWithMock = R2ImagePreprocessor(webpEncoder: mockEncoder, tempDirectory: tempDir)
        let cfg = makeConfig(imageFormat: .webp, imageQuality: 75, maxImageWidth: 0, stripMetadata: true)
        let output = try prepWithMock.preprocess(fileURL: srcURL, configuration: cfg)
        defer { output.cleanupIfTemporary() }

        XCTAssertTrue(output.isTemporary)
        XCTAssertEqual(output.fileURL.pathExtension.lowercased(), "webp")
        XCTAssertEqual(mockEncoder.recordedQuality, 75)

        let missingPath = tempDir.appendingPathComponent("missing-cwebp").path
        let missingEncoder = R2SystemWebPEncoder(executablePath: missingPath)
        let prepMissing = R2ImagePreprocessor(webpEncoder: missingEncoder, tempDirectory: tempDir)
        XCTAssertThrowsError(try prepMissing.preprocess(fileURL: srcURL, configuration: cfg)) { err in
            XCTAssertEqual(err as? R2UploadError, .webpEncoderUnavailable)
        }
    }

    func testPreprocessPassesThroughNonImageFilesUntouched() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("notes.txt")
        let content = Data("plain text".utf8)
        try content.write(to: fileURL)

        let cfg = makeConfig(imageFormat: .webp, maxImageWidth: 100, stripMetadata: true)
        let prep = R2ImagePreprocessor(
            webpEncoder: R2SystemWebPEncoder(executablePath: "/nonexistent/cwebp"),
            tempDirectory: tempDir
        )
        let output = try prep.preprocess(fileURL: fileURL, configuration: cfg)

        XCTAssertFalse(output.isTemporary)
        XCTAssertEqual(output.fileURL, fileURL)
        XCTAssertEqual(output.byteCount, content.count)
    }

    private func makeConfig(
        imageFormat: R2ImageOutputFormat,
        imageQuality: Int = 85,
        maxImageWidth: Int = 0,
        stripMetadata: Bool = true
    ) -> R2Configuration {
        R2Configuration(
            accountID: "",
            bucket: "image",
            accessKeyID: "ak",
            publicBaseURL: "",
            objectPrefix: "u-pic",
            endpointURL: "http://api.minio.internal.linran.top",
            imageFormat: imageFormat,
            imageQuality: imageQuality,
            maxImageWidth: maxImageWidth,
            stripMetadata: stripMetadata
        )
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "r2-prep-tests-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeSampleJPEG(
        to url: URL,
        width: Int,
        height: Int,
        includePrivacyMetadata: Bool
    ) throws {
        let image = try makeCGImage(width: width, height: height)
        let dest = try XCTUnwrap(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        )
        var props: [CFString: Any] = [:]
        if includePrivacyMetadata {
            props[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifUserComment: "secret-exif"]
            props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 30.25]
            props[kCGImagePropertyIPTCDictionary] = [kCGImagePropertyIPTCCaptionAbstract: "caption"]
        }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func writeSamplePNG(to url: URL, width: Int, height: Int) throws {
        let image = try makeCGImage(width: width, height: height)
        let dest = try XCTUnwrap(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func makeCGImage(width: Int, height: Int) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        )
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(ctx.makeImage())
    }
}

private final class WebPEncoderMock: R2WebPEncoding, @unchecked Sendable {
    private let lock = NSLock()
    private var lastQuality: Int?

    var recordedQuality: Int? { lock.withLock { lastQuality } }

    func encodeWebP(inputURL: URL, outputURL: URL, quality: Int) throws {
        lock.withLock { lastQuality = quality }
        try Data("RIFF\0\0\0\0WEBP".utf8).write(to: outputURL)
    }
}
