import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Output of image/file preprocessing prior to S3 upload.
struct R2PreprocessedUploadFile: Equatable, Sendable {
    let fileURL: URL
    let isTemporary: Bool
    let byteCount: Int

    func cleanupIfTemporary() {
        guard isTemporary else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }
}

protocol R2WebPEncoding: Sendable {
    func encodeWebP(inputURL: URL, outputURL: URL, quality: Int) throws
}

/// Invokes Homebrew `cwebp` explicitly and surfaces missing binary or encoding errors without fallback.
struct R2SystemWebPEncoder: R2WebPEncoding {
    let executablePath: String

    init(executablePath: String = "/opt/homebrew/bin/cwebp") {
        self.executablePath = executablePath
    }

    func encodeWebP(inputURL: URL, outputURL: URL, quality: Int) throws {
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            throw R2UploadError.webpEncoderUnavailable
        }

        let clampedQuality = min(100, max(10, quality))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = [
            "-quiet",
            "-q",
            String(clampedQuality),
            inputURL.path,
            "-o",
            outputURL.path,
        ]
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0,
              FileManager.default.fileExists(atPath: outputURL.path) else {
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let detail = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "cwebp exited with code \(process.terminationStatus)"
            throw R2UploadError.imageProcessingFailed(detail)
        }
    }
}

protocol R2ImagePreprocessing: Sendable {
    func preprocess(fileURL: URL, configuration: R2Configuration) throws -> R2PreprocessedUploadFile
    func preprocessClipboardImage(
        data: Data,
        suggestedName: String,
        configuration: R2Configuration
    ) throws -> R2PreprocessedUploadFile
}

/// Handles privacy metadata stripping, width-based downscaling, and explicit format conversion for images.
struct R2ImagePreprocessor: R2ImagePreprocessing {
    private let webpEncoder: any R2WebPEncoding
    private let tempDirectory: URL

    init(
        webpEncoder: any R2WebPEncoding = R2SystemWebPEncoder(),
        tempDirectory: URL = FileManager.default.temporaryDirectory
    ) {
        self.webpEncoder = webpEncoder
        self.tempDirectory = tempDirectory
    }

    func preprocess(fileURL: URL, configuration: R2Configuration) throws -> R2PreprocessedUploadFile {
        guard fileURL.isFileURL else {
            throw R2UploadError.invalidFile
        }
        guard Self.isSupportedRasterImage(url: fileURL) else {
            let fileSizeValue = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return R2PreprocessedUploadFile(fileURL: fileURL, isTemporary: false, byteCount: fileSizeValue)
        }

        let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else {
            throw R2UploadError.invalidFile
        }
        let byteCount = values.fileSize ?? 0

        let needsConversion = configuration.imageFormat != .original
        let needsResize = configuration.maxImageWidth > 0
        let needsStrip = configuration.stripMetadata
        if !needsConversion && !needsResize && !needsStrip {
            return R2PreprocessedUploadFile(fileURL: fileURL, isTemporary: false, byteCount: byteCount)
        }

        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else {
            throw R2UploadError.imageProcessingFailed("无法读取图片内容。")
        }

        // Preserve animated multi-frame images or clean originals without extra recompression when untouched.
        let frameCount = CGImageSourceGetCount(source)
        if !needsConversion && !needsResize && (frameCount > 1 || !hasPrivacyMetadata(in: source)) {
            return R2PreprocessedUploadFile(fileURL: fileURL, isTemporary: false, byteCount: byteCount)
        }

        return try processImageSource(
            source,
            originalURL: fileURL,
            originalBytes: byteCount,
            configuration: configuration
        )
    }

    func preprocessClipboardImage(
        data: Data,
        suggestedName: String,
        configuration: R2Configuration
    ) throws -> R2PreprocessedUploadFile {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else {
            throw R2UploadError.clipboardEmpty
        }

        let safeBaseName = suggestedName.isEmpty ? "clipboard" : suggestedName
        let tempURL = makeTemporaryFileURL(stem: safeBaseName, pathExtension: "png")
        let targetFormat: R2ImageOutputFormat = configuration.imageFormat == .original
            ? .png
            : configuration.imageFormat

        var clipboardConfig = configuration
        clipboardConfig.imageFormat = targetFormat
        return try processImageSource(
            source,
            originalURL: tempURL,
            originalBytes: data.count,
            configuration: clipboardConfig
        )
    }

    private func processImageSource(
        _ source: CGImageSource,
        originalURL: URL,
        originalBytes: Int,
        configuration: R2Configuration
    ) throws -> R2PreprocessedUploadFile {
        let baseStem = originalURL.deletingPathExtension().lastPathComponent
        let sanitizedStem = baseStem.isEmpty ? "image" : baseStem
        let sourceTypeIdentifier = CGImageSourceGetType(source) as String?
        let isWebPSource = sourceTypeIdentifier == "org.webmproject.webp"
        let targetIsWebP = configuration.imageFormat == .webp
            || (configuration.imageFormat == .original && isWebPSource)

        let decodedCGImage = try decodeAndResizeIfNeeded(
            from: source,
            maxImageWidth: configuration.maxImageWidth
        )
        let preservedProperties = configuration.stripMetadata
            ? nil
            : filteredNonPixelProperties(from: source)

        if targetIsWebP {
            let intermediatePNG = makeTemporaryFileURL(stem: "\(sanitizedStem)_src", pathExtension: "png")
            defer { try? FileManager.default.removeItem(at: intermediatePNG) }
            try writeCGImage(
                decodedCGImage.image,
                to: intermediatePNG,
                typeIdentifier: UTType.png.identifier,
                quality: 100,
                metadata: preservedProperties
            )
            let outputURL = makeTemporaryFileURL(stem: sanitizedStem, pathExtension: "webp")
            try webpEncoder.encodeWebP(
                inputURL: intermediatePNG,
                outputURL: outputURL,
                quality: configuration.imageQuality
            )
            let size = try fileSize(at: outputURL)
            return R2PreprocessedUploadFile(fileURL: outputURL, isTemporary: true, byteCount: size)
        }

        let destinationSpec = try destinationFormatSpec(
            for: configuration.imageFormat,
            originalExtension: originalURL.pathExtension,
            sourceTypeIdentifier: sourceTypeIdentifier
        )

        // Skip re-encoding if no resize occurred, metadata wasn't present, and format stays identical.
        if configuration.imageFormat == .original,
           !decodedCGImage.didResize,
           configuration.stripMetadata,
           !hasPrivacyMetadata(in: source),
           FileManager.default.fileExists(atPath: originalURL.path) {
            return R2PreprocessedUploadFile(
                fileURL: originalURL,
                isTemporary: false,
                byteCount: originalBytes
            )
        }

        let outputURL = makeTemporaryFileURL(
            stem: sanitizedStem,
            pathExtension: destinationSpec.pathExtension
        )
        try writeCGImage(
            decodedCGImage.image,
            to: outputURL,
            typeIdentifier: destinationSpec.typeIdentifier,
            quality: configuration.imageQuality,
            metadata: preservedProperties
        )
        let size = try fileSize(at: outputURL)
        return R2PreprocessedUploadFile(fileURL: outputURL, isTemporary: true, byteCount: size)
    }

    private func decodeAndResizeIfNeeded(
        from source: CGImageSource,
        maxImageWidth: Int
    ) throws -> (image: CGImage, didResize: Bool) {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let rawWidth = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let rawHeight = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let orientation = properties?[kCGImagePropertyOrientation] as? Int ?? 1
        let swapsAxes = (5...8).contains(orientation)
        let orientedWidth = swapsAxes ? rawHeight : rawWidth
        let orientedHeight = swapsAxes ? rawWidth : rawHeight

        if maxImageWidth > 0, orientedWidth > maxImageWidth, orientedHeight > 0 {
            let scale = Double(maxImageWidth) / Double(orientedWidth)
            let scaledHeight = max(1, Int((Double(orientedHeight) * scale).rounded()))
            let maxPixelSize = max(maxImageWidth, scaledHeight)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            guard let resized = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw R2UploadError.imageProcessingFailed("缩放图片失败。")
            }
            return (resized, true)
        }

        let transformOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if orientedWidth > 0, orientedHeight > 0, orientation != 1 {
            let maxDimension = max(orientedWidth, orientedHeight)
            var orientedOptions = transformOptions
            orientedOptions[kCGImageSourceThumbnailMaxPixelSize] = maxDimension
            if let orientedImage = CGImageSourceCreateThumbnailAtIndex(source, 0, orientedOptions as CFDictionary) {
                return (orientedImage, false)
            }
        }

        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw R2UploadError.imageProcessingFailed("解码图片失败。")
        }
        return (image, false)
    }

    private func writeCGImage(
        _ image: CGImage,
        to destinationURL: URL,
        typeIdentifier: String,
        quality: Int,
        metadata: [CFString: Any]?
    ) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            typeIdentifier as CFString,
            1,
            nil
        ) else {
            throw R2UploadError.imageProcessingFailed("不支持导出为目标格式。")
        }

        var options = metadata ?? [:]
        if typeIdentifier == UTType.jpeg.identifier || typeIdentifier == UTType.heic.identifier {
            let qualityFraction = Double(min(100, max(10, quality))) / 100.0
            options[kCGImageDestinationLossyCompressionQuality] = qualityFraction
        }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: destinationURL)
            throw R2UploadError.imageProcessingFailed("写入输出图片失败。")
        }
    }

    private func destinationFormatSpec(
        for format: R2ImageOutputFormat,
        originalExtension: String,
        sourceTypeIdentifier: String?
    ) throws -> (typeIdentifier: String, pathExtension: String) {
        switch format {
        case .png:
            return (UTType.png.identifier, "png")
        case .jpeg:
            return (UTType.jpeg.identifier, "jpg")
        case .webp:
            return ("org.webmproject.webp", "webp")
        case .original:
            let ext = originalExtension.isEmpty ? "png" : originalExtension
            if let sourceTypeIdentifier, !sourceTypeIdentifier.isEmpty {
                return (sourceTypeIdentifier, ext)
            }
            if let utType = UTType(filenameExtension: ext) {
                return (utType.identifier, ext)
            }
            throw R2UploadError.imageProcessingFailed("无法识别原始图片格式。")
        }
    }

    private func hasPrivacyMetadata(in source: CGImageSource) -> Bool {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return false
        }
        let sensitiveKeys: [CFString] = [
            kCGImagePropertyExifDictionary,
            kCGImagePropertyGPSDictionary,
            kCGImagePropertyTIFFDictionary,
            kCGImagePropertyIPTCDictionary,
        ]
        return sensitiveKeys.contains { properties[$0] != nil }
    }

    private func filteredNonPixelProperties(from source: CGImageSource) -> [CFString: Any]? {
        guard var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }
        properties[kCGImagePropertyOrientation] = 1
        return properties
    }

    private func makeTemporaryFileURL(stem: String, pathExtension: String) -> URL {
        let dir = tempDirectory.appendingPathComponent("mactools-r2-prep", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let extSuffix = pathExtension.isEmpty ? "" : ".\(pathExtension)"
        let fileName = "\(UUID().uuidString.prefix(8))_\(stem)\(extSuffix)"
        return dir.appendingPathComponent(fileName)
    }

    private func fileSize(at url: URL) throws -> Int {
        let attrs = try url.resourceValues(forKeys: [.fileSizeKey])
        return attrs.fileSize ?? 0
    }

    private static func isSupportedRasterImage(url: URL) -> Bool {
        let ext = url.pathExtension
        guard !ext.isEmpty, let utType = UTType(filenameExtension: ext) else {
            return false
        }
        if utType.conforms(to: .svg) {
            return false
        }
        return utType.conforms(to: .image)
    }
}
