import AppKit
import Foundation
import MacToolsPluginKit

@MainActor
protocol R2ClipboardWriting: AnyObject {
    func copy(_ value: String)
}

@MainActor
final class R2SystemClipboardWriter: R2ClipboardWriting {
    func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}

enum R2ClipboardPayload: Equatable, Sendable {
    case fileURL(URL)
    case imageData(Data, suggestedName: String)
}

@MainActor
protocol R2ClipboardReading: AnyObject {
    func readPayload() -> R2ClipboardPayload?
}

/// Reads Finder file URLs or image bitmap data from the system pasteboard for instant upload.
@MainActor
final class R2SystemClipboardReader: R2ClipboardReading {
    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    func readPayload() -> R2ClipboardPayload? {
        let urlOptions: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: urlOptions) as? [URL] {
            for candidate in urls {
                let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey])
                if values?.isRegularFile == true {
                    return .fileURL(candidate)
                }
            }
        }

        // Prefer PNG data directly from screenshots before transcoding NSImage TIFF representations.
        let imageTypes: [(NSPasteboard.PasteboardType, String)] = [
            (.png, "clipboard.png"),
            (NSPasteboard.PasteboardType("public.jpeg"), "clipboard.jpg"),
            (NSPasteboard.PasteboardType("public.heic"), "clipboard.heic"),
            (NSPasteboard.PasteboardType("org.webmproject.webp"), "clipboard.webp"),
            (.tiff, "clipboard.tiff"),
        ]
        for (pasteboardType, suggestedName) in imageTypes {
            if let data = pasteboard.data(forType: pasteboardType), !data.isEmpty {
                return .imageData(data, suggestedName: suggestedName)
            }
        }

        if let image = NSImage(pasteboard: pasteboard),
           let tiffData = image.tiffRepresentation,
           !tiffData.isEmpty {
            return .imageData(tiffData, suggestedName: "clipboard.png")
        }
        return nil
    }
}

@MainActor
protocol R2UploadCompletionNotifying: AnyObject {
    func notify(fileName: String, result: R2UploadResult) -> Bool
}

@MainActor
final class R2SystemUploadCompletionNotifier: R2UploadCompletionNotifying {
    private let localization: PluginLocalization

    init(localization: PluginLocalization) {
        self.localization = localization
    }

    func notify(fileName: String, result: R2UploadResult) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = localization.string(
            "completion.title",
            defaultValue: "R2 上传完成"
        )
        alert.informativeText = localization.format(
            "completion.message",
            defaultValue: "%@ 已上传到 R2。",
            fileName
        )
        if result.url != nil {
            alert.addButton(withTitle: localization.string(
                "completion.copyLink",
                defaultValue: "复制链接"
            ))
        }
        alert.addButton(withTitle: localization.string(
            "common.ok",
            defaultValue: "好的"
        ))
        PluginPresentationSafety.prepareForWindowOrdering()
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        return result.url != nil && response == .alertFirstButtonReturn
    }
}

final class R2ProgressRelay: @unchecked Sendable {
    private let lock = NSLock()
    private let handler: @Sendable (Double) -> Void
    private var lastPercentage = 0

    init(handler: @escaping @Sendable (Double) -> Void) {
        self.handler = handler
    }

    func report(_ progress: Double) {
        let clamped = min(1, max(0, progress))
        let percentage = Int(clamped * 100)
        let shouldReport = lock.withLock {
            guard percentage > lastPercentage else { return false }
            lastPercentage = percentage
            return true
        }
        guard shouldReport else { return }
        handler(Double(percentage) / 100)
    }
}

enum R2UploadStatus: Equatable {
    case idle
    case preparing(String)
    case uploading(String, progress: Double)
    case succeeded(R2UploadResult)
    case failed(String)

    var isUploading: Bool {
        switch self {
        case .preparing, .uploading:
            true
        case .idle, .succeeded, .failed:
            false
        }
    }

    var errorMessage: String? {
        if case let .failed(message) = self { message } else { nil }
    }

    var subtitle: String {
        subtitle(localization: PluginLocalization(bundle: .main))
    }

    func subtitle(localization: PluginLocalization) -> String {
        switch self {
        case .idle:
            localization.string(
                "status.idle",
                defaultValue: "上传文件到 Cloudflare R2"
            )
        case let .preparing(name):
            localization.format(
                "status.preparing",
                defaultValue: "准备上传 %@…",
                name
            )
        case let .uploading(name, progress):
            localization.format(
                "status.uploading",
                defaultValue: "正在上传 %@… %d%%",
                name,
                Int(progress * 100)
            )
        case let .succeeded(result):
            localization.format(
                "status.succeeded",
                defaultValue: "上传完成：%@",
                result.objectKey
            )
        case .failed:
            localization.string("status.failed", defaultValue: "上传失败")
        }
    }
}
