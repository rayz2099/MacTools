import Foundation
import MacToolsPluginKit
import XCTest

@testable import CloudflareR2Plugin

@MainActor
final class CloudflareR2PluginTests: XCTestCase {

    func testExecuteAndShortcutOpenPickerButUnknownActionDoesNot() {
        var count = 0
        let h = makeHarness(filePicker: {
            count += 1
            return nil
        })
        h.plugin.handleAction(.invokeAction(controlID: "other"))
        XCTAssertEqual(count, 0)
        h.plugin.handleAction(.invokeAction(controlID: "execute"))
        XCTAssertEqual(count, 1)
        h.plugin.handleShortcutAction(id: CloudflareR2Plugin.ShortcutID.upload)
        XCTAssertEqual(count, 2)
    }

    func testShortcutAndActionDefinitionsIncludeClipboardAndFileUpload() {
        let harness = makeHarness()
        let shortcutIDs = Set(harness.plugin.shortcutDefinitions.map(\.id))
        let expectedIDs: Set<String> = [
            CloudflareR2Plugin.ShortcutID.uploadClipboard,
            CloudflareR2Plugin.ShortcutID.upload,
        ]
        XCTAssertEqual(shortcutIDs, expectedIDs)

        let pairs = harness.plugin.actionDefinitions.map { ($0.key.actionID, $0) }
        let actionsByID = Dictionary(uniqueKeysWithValues: pairs)
        let clipboardAction = actionsByID[CloudflareR2Plugin.ShortcutID.uploadClipboard]
        let fileAction = actionsByID[CloudflareR2Plugin.ShortcutID.upload]
        XCTAssertNotNil(clipboardAction)
        XCTAssertNotNil(fileAction)
        XCTAssertTrue(clipboardAction?.capabilities.contains(.foregroundInteractive) == true)
        XCTAssertTrue(fileAction?.capabilities.contains(.foregroundInteractive) == true)
    }

    func testMenuUploadDoesNotImplicitlySavePartialConfigurationOrSecret() async {
        let h = makeHarness(fileURL: URL(fileURLWithPath: "/tmp/file.txt"))
        h.store.secretAccessKey = "half-written"
        h.store.accountID = "edited-but-unsaved"
        h.plugin.handleAction(.invokeAction(controlID: "execute"))
        await waitUntil { if case .succeeded = h.plugin.status { true } else { false } }
        XCTAssertEqual(h.secrets.saveCount, 0)
        XCTAssertEqual(try? h.secrets.loadSecret(), "stored-secret")
        XCTAssertEqual(h.store.secretAccessKey, "half-written")
    }

    func testMissingConfigurationRequestsSettingsWithoutPicker() {
        var pickerCount = 0
        let h = makeHarness(
            configured: false,
            filePicker: {
                pickerCount += 1
                return nil
            })
        var settingsCount = 0
        h.plugin.requestSettingsPresentation = { settingsCount += 1 }
        h.plugin.handleAction(.invokeAction(controlID: "execute"))
        XCTAssertEqual(pickerCount, 0)
        XCTAssertEqual(settingsCount, 1)
        XCTAssertEqual(h.plugin.status, .failed("请先在设置中完成 R2 配置。"))
    }

    func testProgressUpdatesSubtitleAndCopyButtonCopiesPublicURL() async {
        let result = R2UploadResult(
            objectKey: "file.txt", url: URL(string: "https://files.example.com/file.txt"))
        let uploader = R2UploaderMock(outcome: .success(result), progressValues: [0.42])
        let h = makeHarness(fileURL: URL(fileURLWithPath: "/tmp/file.txt"), uploader: uploader)
        h.plugin.handleAction(.invokeAction(controlID: "execute"))
        await waitUntil { h.plugin.status == .succeeded(result) }
        XCTAssertEqual(h.clipboard.values, ["https://files.example.com/file.txt"])
        XCTAssertEqual(h.notifier.notifications, [.init(fileName: "file.txt", result: result)])
        XCTAssertEqual(h.plugin.rowState.subtitle, "上传完成：file.txt")
    }

    func testExistingObjectCanBeOverwritten() async {
        let result = R2UploadResult(objectKey: "file.txt", url: nil)
        let checker = R2ObjectCheckerMock(results: [true])
        let h = makeHarness(
            fileURL: URL(fileURLWithPath: "/tmp/file.txt"),
            uploader: R2UploaderMock(outcome: .success(result)),
            objectChecker: checker,
            conflictResolutions: [.overwrite]
        )
        h.plugin.handleAction(.invokeAction(controlID: "execute"))
        await waitUntil { h.plugin.status == .succeeded(result) }
        let checkedNames = await checker.names
        XCTAssertEqual(checkedNames, ["file.txt"])
        XCTAssertEqual(h.progressPresenter.conflictingFileNames, ["file.txt"])
    }

    func testExistingObjectCanBeRenamedBeforeUpload() async {
        let result = R2UploadResult(objectKey: "renamed.txt", url: nil)
        let checker = R2ObjectCheckerMock(results: [true, false])
        let h = makeHarness(
            fileURL: URL(fileURLWithPath: "/tmp/file.txt"),
            uploader: R2UploaderMock(outcome: .success(result)),
            objectNames: ["file.txt", "renamed.txt"],
            objectChecker: checker,
            conflictResolutions: [.rename]
        )
        h.plugin.handleAction(.invokeAction(controlID: "execute"))
        await waitUntil { h.plugin.status == .succeeded(result) }
        let checkedNames = await checker.names
        XCTAssertEqual(checkedNames, ["file.txt", "renamed.txt"])
        XCTAssertEqual(h.progressPresenter.requestedFileNames.first, "file.txt")
        let suggestedName = h.progressPresenter.requestedFileNames.last
        XCTAssertNotEqual(suggestedName, "file.txt")
        XCTAssertEqual((suggestedName! as NSString).pathExtension, "txt")
        XCTAssertEqual(h.progressPresenter.progressFileNames, ["renamed.txt"])
    }

    func testCancellingConflictResolutionDoesNotUpload() async {
        let uploader = R2UploaderMock(
            outcome: .success(R2UploadResult(objectKey: "file.txt", url: nil)))
        let h = makeHarness(
            fileURL: URL(fileURLWithPath: "/tmp/file.txt"),
            uploader: uploader,
            objectChecker: R2ObjectCheckerMock(results: [true]),
            conflictResolutions: [.cancelled]
        )
        h.plugin.handleAction(.invokeAction(controlID: "execute"))
        await waitUntil { h.plugin.status == .idle }
        let objectNames = await uploader.objectNames
        XCTAssertTrue(objectNames.isEmpty)
    }

    func testFailureUpdatesPanelWithoutSuccessSideEffects() async {
        let h = makeHarness(
            fileURL: URL(fileURLWithPath: "/tmp/file.txt"),
            uploader: R2UploaderMock(outcome: .failure(.httpStatus(403))))
        h.plugin.handleAction(.invokeAction(controlID: "execute"))
        await waitUntil { if case .failed = h.plugin.status { true } else { false } }
        XCTAssertEqual(h.plugin.status, .failed("上传失败（HTTP 403）。"))
        XCTAssertTrue(h.clipboard.values.isEmpty)
        XCTAssertTrue(h.notifier.notifications.isEmpty)
    }

    func testCancelReturnsToIdleAndLateCancelledErrorCannotOverwriteState() async {
        let uploader = R2UploaderMock(outcome: .failureURLCancelled, suspended: true)
        let h = makeHarness(fileURL: URL(fileURLWithPath: "/tmp/file.txt"), uploader: uploader)
        h.plugin.handleAction(.invokeAction(controlID: "execute"))
        await waitUntil { h.plugin.status.isUploading }
        h.plugin.cancelUpload()
        XCTAssertEqual(h.plugin.status, .idle)
        await uploader.resume()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(h.plugin.status, .idle)
    }

    func testDeactivationStopsActionUploadTask() async throws {
        let uploader = R2UploaderMock(
            outcome: .success(R2UploadResult(objectKey: "action.txt", url: nil)),
            suspended: true
        )
        let h = makeHarness(
            fileURL: URL(fileURLWithPath: "/tmp/action.txt"),
            uploader: uploader
        )
        let definition = try XCTUnwrap(h.plugin.actionDefinitions.first)
        let handle = try h.plugin.beginAction(
            ActionInvocation(
                reference: ActionReference(key: definition.key),
                source: .test,
                mode: .foreground
            ))
        let resultTask = Task { await handle.result() }
        await waitUntilUploaderStarts(uploader)
        h.plugin.deactivate(reason: .uninstalling)
        let actionResult = await resultTask.value
        let wasCancelled = await uploader.wasCancelled
        XCTAssertEqual(actionResult, .cancelled)
        XCTAssertTrue(wasCancelled)
        XCTAssertEqual(h.plugin.status, .idle)
    }

    func testSilentUploadUsesDatePathCopiesMarkdownAndSkipsModals() async throws {
        var components = DateComponents(year: 2026, month: 11, day: 14, hour: 12)
        components.timeZone = .current
        let fixedDate = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: components))
        let publicURL = try XCTUnwrap(
            URL(string: "http://api.minio.internal.linran.top/image/u-pic/2026/11/14/abc123_photo.png")
        )
        let uploader = R2UploaderMock(
            outcome: .success(
                R2UploadResult(objectKey: "u-pic/2026/11/14/abc123_photo.png", url: publicURL)
            )
        )
        let h = makeHarness(
            silentUpload: true,
            usesDatePath: true,
            objectPrefix: "u-pic",
            copyFormat: .markdown,
            uploader: uploader,
            now: { fixedDate }
        )

        _ = try await h.plugin.beginUpload(URL(fileURLWithPath: "/tmp/photo.png")).value

        let sentConfigs = await uploader.configurations
        let sentNames = await uploader.objectNames
        XCTAssertTrue(h.progressPresenter.requestedFileNames.isEmpty)
        XCTAssertTrue(h.progressPresenter.progressFileNames.isEmpty)
        XCTAssertTrue(h.progressPresenter.conflictingFileNames.isEmpty)
        XCTAssertEqual(sentConfigs.first?.objectPrefix, "u-pic/2026/11/14")
        XCTAssertEqual(sentNames.first??.hasSuffix("_photo.png"), true)
        XCTAssertEqual(h.clipboard.values, ["![](\(publicURL.absoluteString))"])
        XCTAssertTrue(h.notifier.notifications.isEmpty)
        XCTAssertEqual(h.store.uploadHistory.count, 1)
    }

    func testClipboardImageUploadCopiesURLAndPopulatesHistoryControl() async throws {
        let publicURL = try XCTUnwrap(URL(string: "https://cdn.example.com/u-pic/clip.png"))
        let uploader = R2UploaderMock(
            outcome: .success(R2UploadResult(objectKey: "u-pic/clip.png", url: publicURL))
        )
        let clipboardReader = R2ClipboardReaderMock(
            payload: .imageData(Data([0x89, 0x50, 0x4E, 0x47]), suggestedName: "clipboard.png")
        )
        let preprocessor = R2ImagePreprocessorMock()
        let h = makeHarness(
            silentUpload: true,
            usesDatePath: false,
            objectPrefix: "u-pic",
            copyFormat: .url,
            uploader: uploader,
            clipboardReader: clipboardReader,
            imagePreprocessor: preprocessor
        )

        h.plugin.handleShortcutAction(id: CloudflareR2Plugin.ShortcutID.uploadClipboard)
        await waitUntil { !h.clipboard.values.isEmpty }

        XCTAssertEqual(preprocessor.clipboardCalls, 1)
        XCTAssertEqual(h.clipboard.values, [publicURL.absoluteString])
        let entry = try XCTUnwrap(h.store.uploadHistory.first)
        h.plugin.handleAction(.setDisclosureExpanded(true))
        let controls = h.plugin.rowState.detail?.controls ?? []
        let historyControlID = "\(CloudflareR2Plugin.ControlID.copyHistoryPrefix)\(entry.id)"
        XCTAssertTrue(controls.contains { $0.id == historyControlID })

        h.plugin.handleAction(.invokeAction(controlID: historyControlID))
        XCTAssertEqual(h.clipboard.values, [publicURL.absoluteString, publicURL.absoluteString])
    }

    func testEmptyClipboardSetsFailedStatusWithoutPreprocessingOrUpload() {
        let clipboardReader = R2ClipboardReaderMock(payload: nil)
        let preprocessor = R2ImagePreprocessorMock()
        let h = makeHarness(
            silentUpload: true,
            clipboardReader: clipboardReader,
            imagePreprocessor: preprocessor
        )

        h.plugin.handleAction(.invokeAction(controlID: CloudflareR2Plugin.ControlID.uploadClipboard))

        if case .failed = h.plugin.status {
            XCTAssertEqual(preprocessor.clipboardCalls, 0)
            XCTAssertEqual(preprocessor.fileCalls, 0)
        } else {
            XCTFail("Expected failed status when clipboard has no uploadable content")
        }
    }

    private func makeHarness(
        configured: Bool = true, fileURL: URL? = nil,
        silentUpload: Bool = false, usesDatePath: Bool = false,
        endpointURL: String = "", region: String = "",
        objectPrefix: String = "", copyFormat: R2CopyFormat = .url,
        uploader: R2UploaderMock = R2UploaderMock(
            outcome: .success(R2UploadResult(objectKey: "file.txt", url: nil))),
        filePicker: (@MainActor @Sendable () -> URL?)? = nil, copyLinkOnNotification: Bool = true,
        clipboardReader: R2ClipboardReaderMock? = nil,
        imagePreprocessor: R2ImagePreprocessorMock = R2ImagePreprocessorMock(),
        now: (@Sendable () -> Date)? = nil,
        terminalStatusDuration: Duration? = nil, objectNameOverride: String? = nil,
        objectNames: [String] = [],
        objectChecker: R2ObjectCheckerMock = R2ObjectCheckerMock(results: [false]),
        conflictResolutions: [R2UploadConflictResolution] = [],
        mutateConfigurationOnConflict: Bool = false,
        resourceBundle: Bundle = .main
    ) -> Harness {
        let resolvedClipboardReader = clipboardReader ?? R2ClipboardReaderMock()
        let initialValues: [String: Any] = configured
            ? [
                "account-id": "account",
                "endpoint-url": endpointURL,
                "region": region,
                "bucket": "bucket",
                "access-key-id": "access",
                "object-prefix": objectPrefix,
                "copy-format": copyFormat.rawValue,
                "silent-upload": silentUpload,
                "uses-date-path": usesDatePath,
            ]
            : [:]
        let storage = R2MemoryStorage(values: initialValues)
        let secrets = R2SecretStoreMock(secret: configured ? "stored-secret" : nil)
        let localization = PluginLocalization(bundle: resourceBundle)
        let store = R2ConfigurationStore(
            storage: storage,
            secrets: secrets,
            localization: localization
        )
        let clipboard = R2ClipboardMock()
        let notifier = R2CompletionNotifierMock(copyLink: copyLinkOnNotification)
        let picker: @MainActor @Sendable () -> URL? = filePicker ?? { fileURL }
        let progressPresenter = R2ProgressPresenterMock(
            objectNameOverride: objectNameOverride, objectNames: objectNames,
            conflictResolutions: conflictResolutions,
            onConflict: mutateConfigurationOnConflict ? { store.bucket = "changed-bucket" } : nil)
        let plugin = CloudflareR2Plugin(
            context: PluginRuntimeContext(
                pluginID: "cloudflare-r2",
                resourceBundle: resourceBundle,
                storage: storage
            ),
            uploader: uploader, objectChecker: objectChecker, configurationStore: store,
            filePicker: picker, clipboard: clipboard, clipboardReader: resolvedClipboardReader,
            imagePreprocessor: imagePreprocessor, now: now,
            completionNotifier: notifier,
            progressPresenter: progressPresenter, terminalStatusDuration: terminalStatusDuration)
        return Harness(
            plugin: plugin, store: store, secrets: secrets, clipboard: clipboard, notifier: notifier,
            progressPresenter: progressPresenter)
    }

    private func waitUntil(_ predicate: @escaping @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if predicate() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTFail("Condition did not become true")
    }

    private func waitUntilUploaderStarts(_ uploader: R2UploaderMock) async {
        for _ in 0..<500 {
            if await uploader.isWaitingForCancellation { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTFail("Uploader did not start")
    }

}

private struct Harness {
    let plugin: CloudflareR2Plugin
    let store: R2ConfigurationStore
    let secrets: R2SecretStoreMock
    let clipboard: R2ClipboardMock
    let notifier: R2CompletionNotifierMock
    let progressPresenter: R2ProgressPresenterMock
}

private actor R2UploaderMock: R2Uploading {
    enum Outcome: Sendable {
        case success(R2UploadResult)
        case failure(R2UploadError)
        case failureURLCancelled
    }
    let outcome: Outcome
    let progressValues: [Double]
    private var continuation: CheckedContinuation<Void, Never>?
    private var suspended: Bool
    private(set) var wasCancelled = false
    private(set) var isWaitingForCancellation = false
    private(set) var objectNames: [String?] = []
    private(set) var configurations: [R2Configuration] = []
    private(set) var secrets: [String] = []
    init(outcome: Outcome, progressValues: [Double] = [], suspended: Bool = false) {
        self.outcome = outcome
        self.progressValues = progressValues
        self.suspended = suspended
    }
    func resume() {
        suspended = false
        continuation?.resume()
        continuation = nil
    }
    func upload(
        fileURL: URL, objectName: String?, configuration: R2Configuration, secretAccessKey: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> R2UploadResult {
        objectNames.append(objectName)
        configurations.append(configuration)
        secrets.append(secretAccessKey)
        progressValues.forEach(progress)
        if suspended {
            isWaitingForCancellation = true
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation = $0 }
            } onCancel: {
                Task { await self.recordCancellationAndResume() }
            }
        }
        try Task.checkCancellation()
        switch outcome {
        case .success(let result): return result
        case .failure(let error): throw error
        case .failureURLCancelled: throw URLError(.cancelled)
        }
    }
    private func recordCancellationAndResume() {
        wasCancelled = true
        isWaitingForCancellation = false
        suspended = false
        continuation?.resume()
        continuation = nil
    }
}

private actor R2ObjectCheckerMock: R2ObjectChecking {
    private var results: [Bool]
    private(set) var names: [String] = []
    private(set) var configurations: [R2Configuration] = []
    private(set) var secrets: [String] = []

    init(results: [Bool]) {
        self.results = results
    }

    func objectExists(
        objectName: String,
        configuration: R2Configuration,
        secretAccessKey: String
    ) async throws -> Bool {
        names.append(objectName)
        configurations.append(configuration)
        secrets.append(secretAccessKey)
        return results.isEmpty ? false : results.removeFirst()
    }
}

@MainActor
private final class R2ClipboardMock: R2ClipboardWriting {
    private(set) var values: [String] = []
    func copy(_ value: String) { values.append(value) }
}

@MainActor
private final class R2ClipboardReaderMock: R2ClipboardReading {
    var payload: R2ClipboardPayload?
    init(payload: R2ClipboardPayload? = nil) { self.payload = payload }
    func readPayload() -> R2ClipboardPayload? { payload }
}

private final class R2ImagePreprocessorMock: R2ImagePreprocessing, @unchecked Sendable {
    private let lock = NSLock()
    private var fileCount = 0
    private var clipboardCount = 0

    var fileCalls: Int { lock.withLock { fileCount } }
    var clipboardCalls: Int { lock.withLock { clipboardCount } }

    func preprocess(fileURL: URL, configuration: R2Configuration) throws -> R2PreprocessedUploadFile {
        lock.withLock { fileCount += 1 }
        return R2PreprocessedUploadFile(fileURL: fileURL, isTemporary: false, byteCount: 64)
    }

    func preprocessClipboardImage(
        data: Data,
        suggestedName: String,
        configuration: R2Configuration
    ) throws -> R2PreprocessedUploadFile {
        lock.withLock { clipboardCount += 1 }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension((suggestedName as NSString).pathExtension)
        try data.write(to: tempURL)
        return R2PreprocessedUploadFile(fileURL: tempURL, isTemporary: true, byteCount: data.count)
    }
}

@MainActor
private final class R2CompletionNotifierMock: R2UploadCompletionNotifying {
    struct Notification: Equatable {
        let fileName: String
        let result: R2UploadResult
    }
    let copyLink: Bool
    private(set) var notifications: [Notification] = []
    init(copyLink: Bool) { self.copyLink = copyLink }
    func notify(fileName: String, result: R2UploadResult) -> Bool {
        notifications.append(Notification(fileName: fileName, result: result))
        return copyLink
    }
}

@MainActor
private final class R2ProgressPresenterMock: R2UploadProgressPresenting {
    private let objectNameOverride: String?
    private var objectNames: [String]
    private var conflictResolutions: [R2UploadConflictResolution]
    private let onConflict: (() -> Void)?
    private(set) var requestedFileNames: [String] = []
    private(set) var progressFileNames: [String] = []
    private(set) var progressValues: [Double] = []
    private(set) var conflictingFileNames: [String] = []
    private(set) var dismissCount = 0
    private var cancellationHandler: (() -> Void)?

    init(
        objectNameOverride: String?,
        objectNames: [String] = [],
        conflictResolutions: [R2UploadConflictResolution] = [],
        onConflict: (() -> Void)? = nil
    ) {
        self.objectNameOverride = objectNameOverride
        self.objectNames = objectNames
        self.conflictResolutions = conflictResolutions
        self.onConflict = onConflict
    }

    func requestObjectName(fileName: String) async -> String? {
        requestedFileNames.append(fileName)
        if !objectNames.isEmpty {
            return objectNames.removeFirst()
        }
        return objectNameOverride ?? fileName
    }

    func requestConflictResolution(fileName: String) async -> R2UploadConflictResolution {
        conflictingFileNames.append(fileName)
        onConflict?()
        return conflictResolutions.isEmpty ? .overwrite : conflictResolutions.removeFirst()
    }

    func beginProgress(fileName: String, onCancel: @escaping @MainActor () -> Void) {
        progressFileNames.append(fileName)
        cancellationHandler = onCancel
    }

    func update(progress: Double) {
        progressValues.append(progress)
    }

    func dismiss() {
        dismissCount += 1
        cancellationHandler = nil
    }

    func cancel() {
        cancellationHandler?()
    }
}
