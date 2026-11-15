import AppKit
import Foundation
import MacToolsPluginKit
import OSLog
import SwiftUI
import UniformTypeIdentifiers

public final class CloudflareR2PluginFactory: NSObject, MacToolsPluginBundleFactory {
    public static func makeProvider(
        context: PluginRuntimeContext
    ) throws -> any PluginProvider {
        CloudflareR2PluginProvider(context: context)
    }
}

@MainActor
private struct CloudflareR2PluginProvider: PluginProvider {
    let context: PluginRuntimeContext

    func makePlugins() -> [any MacToolsPlugin] {
        [CloudflareR2Plugin(context: context)]
    }
}

@MainActor
final class CloudflareR2Plugin: ObservableObject, MacToolsPlugin, PluginSettingsPresenting, PluginActionProviding {
    var panelItems: [PluginPanelItem] {
        let state = rowState
        let descriptor = rowDescriptor
        return [
            .row(id: "control", initialPlacement: .featurePanel,
                 descriptor: descriptor, state: state,
                 action: { [weak self] in self?.handleAction($0) }),
            .iconWidget(
                id: "quick-control",
                title: localization.string("widget.title", defaultValue: "R2 上传"),
                systemImage: metadata.iconName,
                control: .button,
                state: state,
                menuActionBehavior: .dismissBeforeHandling,
                action: { [weak self] _ in self?.chooseAndUpload() }
            ),
        ]
    }

    enum ControlID {
        static let upload = "execute"
        static let uploadClipboard = "upload-clipboard"
        static let copyHistoryPrefix = "copy-history:"
    }

    enum ShortcutID {
        static let upload = "upload-file"
        static let uploadClipboard = "upload-clipboard"
    }

    enum ActionID {
        static let upload = "upload-file"
        static let uploadClipboard = "upload-clipboard"
    }

    var metadata: PluginMetadata {
        PluginMetadata(
            id: "cloudflare-r2",
            title: localization.string(
                "metadata.title",
                defaultValue: "Cloudflare R2 上传"
            ),
            iconName: "icloud.and.arrow.up.fill",
            iconTint: Color(nsColor: .systemOrange),
            order: 75,
            defaultDescription: localization.string(
                "metadata.description",
                defaultValue: "上传文件到 Cloudflare R2"
            )
        )
    }
    let rowDescriptor: PluginPanelRowDescriptor
    let configurationStore: R2ConfigurationStore
    @Published private(set) var status = R2UploadStatus.idle

    var onStateChange: (() -> Void)?
    var requestPermissionGuidance: ((String) -> Void)?
    var shortcutBindingResolver: ((String) -> ShortcutBinding?)?
    var requestSettingsPresentation: (() -> Void)?

    private let uploader: R2Uploading
    private let objectChecker: R2ObjectChecking
    private let filePicker: @MainActor @Sendable () -> URL?
    private let clipboard: any R2ClipboardWriting
    private let clipboardReader: any R2ClipboardReading
    private let imagePreprocessor: any R2ImagePreprocessing
    private let now: @Sendable () -> Date
    private let completionNotifier: any R2UploadCompletionNotifying
    private let progressPresenter: any R2UploadProgressPresenting
    private let localization: PluginLocalization
    private let logger: Logger
    private let terminalStatusDuration: Duration?
    private var isExpanded = false
    private var uploadTask: Task<R2UploadResult, Error>?
    private var statusResetTask: Task<Void, Never>?
    private var uploadGeneration: UInt64 = 0

    init(
        context: PluginRuntimeContext = PluginRuntimeContext(pluginID: "cloudflare-r2"),
        uploader: R2Uploading = R2UploadService(),
        objectChecker: R2ObjectChecking = R2UploadService(),
        configurationStore: R2ConfigurationStore? = nil,
        filePicker: (@MainActor @Sendable () -> URL?)? = nil,
        clipboard: (any R2ClipboardWriting)? = nil,
        clipboardReader: (any R2ClipboardReading)? = nil,
        imagePreprocessor: (any R2ImagePreprocessing)? = nil,
        now: (@Sendable () -> Date)? = nil,
        completionNotifier: (any R2UploadCompletionNotifying)? = nil,
        progressPresenter: (any R2UploadProgressPresenting)? = nil,
        logger: Logger? = nil,
        terminalStatusDuration: Duration? = .seconds(5)
    ) {
        let localization = PluginLocalization(bundle: context.resourceBundle)
        self.localization = localization
        self.configurationStore = configurationStore
            ?? R2ConfigurationStore(storage: context.storage, localization: localization)
        self.uploader = uploader
        self.objectChecker = objectChecker
        self.filePicker = filePicker ?? { Self.chooseFile(localization: localization) }
        self.clipboard = clipboard ?? R2SystemClipboardWriter()
        self.clipboardReader = clipboardReader ?? R2SystemClipboardReader()
        self.imagePreprocessor = imagePreprocessor ?? R2ImagePreprocessor()
        self.now = now ?? Date.init
        self.completionNotifier = completionNotifier
            ?? R2SystemUploadCompletionNotifier(localization: localization)
        self.progressPresenter = progressPresenter
            ?? R2UploadProgressPresenter(localization: localization)
        self.logger = logger ?? Logger(
            subsystem: Bundle.main.bundleIdentifier ?? "cc.ggbond.mactools",
            category: "CloudflareR2Plugin"
        )
        self.terminalStatusDuration = terminalStatusDuration
        rowDescriptor = PluginPanelRowDescriptor(
            controlStyle: .disclosure,
            menuActionBehavior: .keepPresented
        )
    }

    var shortcutDefinitions: [PluginShortcutDefinition] {
        let groupTitle = localization.string(
            "shortcut.group.title",
            defaultValue: "上传"
        )
        let groupDescription = localization.string(
            "shortcut.group.description",
            defaultValue: "设置打开 R2 文件上传器的全局快捷键。"
        )
        return [
            PluginShortcutDefinition(
                id: ShortcutID.uploadClipboard,
                title: "上传剪贴板图片/文件",
                description: "直接上传剪贴板中的图片或文件并复制链接。",
                actionID: ShortcutID.uploadClipboard,
                scope: .global,
                defaultBinding: nil,
                isRequired: false,
                settingsGroupID: "upload",
                settingsGroupTitle: groupTitle,
                settingsGroupDescription: groupDescription
            ),
            PluginShortcutDefinition(
                id: ShortcutID.upload,
                title: localization.string(
                    "shortcut.upload.title",
                    defaultValue: "选择文件并上传"
                ),
                description: localization.string(
                    "shortcut.upload.description",
                    defaultValue: "打开文件选择器并上传到 Cloudflare R2。"
                ),
                actionID: ShortcutID.upload,
                scope: .global,
                defaultBinding: nil,
                isRequired: false,
                settingsGroupID: "upload",
                settingsGroupTitle: groupTitle,
                settingsGroupDescription: groupDescription
            ),
        ]
    }

    var actionDefinitions: [ActionDefinition] {
        let uploadAction = ActionDefinition(
            key: ActionKey(providerID: metadata.id, actionID: ActionID.upload),
            title: localization.string(
                "action.upload.title",
                defaultValue: "选择文件并上传到 R2"
            ),
            description: metadata.defaultDescription,
            keywords: [
                "R2",
                "S3",
                "Cloudflare",
                localization.string("action.upload.keyword", defaultValue: "上传"),
            ],
            systemImage: metadata.iconName,
            externalInvocationPolicy: .unavailable,
            capabilities: [.foregroundInteractive, .cancellable],
            concurrencyPolicy: .rejectWhileRunning,
            executionTimeoutSeconds: 3600
        )
        let clipboardAction = ActionDefinition(
            key: ActionKey(providerID: metadata.id, actionID: ActionID.uploadClipboard),
            title: "上传剪贴板图片/文件",
            description: "直接上传剪贴板中的图片或文件并复制公开链接。",
            keywords: ["R2", "S3", "图床", "剪贴板"],
            systemImage: "doc.on.clipboard",
            externalInvocationPolicy: .unavailable,
            capabilities: [.foregroundInteractive, .cancellable],
            concurrencyPolicy: .rejectWhileRunning,
            executionTimeoutSeconds: 3600
        )
        return [uploadAction, clipboardAction]
    }

    func actionAvailability(for reference: ActionReference) -> ActionAvailability {
        let validKeys = Set(actionDefinitions.map(\.key))
        guard validKeys.contains(reference.key) else {
            return .unavailable(PluginKitLocalization.actionUnavailable)
        }
        return isConfigured
            ? .available
            : .unavailable(localization.string(
                "error.configuration.incomplete",
                defaultValue: "请先完成 R2 配置。"
            ))
    }

    func beginAction(_ invocation: ActionInvocation) throws -> ActionExecutionHandle {
        let availability = actionAvailability(for: invocation.reference)
        guard availability.isAvailable else {
            return ActionExecutionHandle {
                .failed(message: availability.reason ?? PluginKitLocalization.actionUnavailable)
            }
        }

        let actionID = invocation.reference.key.actionID
        return ActionExecutionHandle(operation: { [weak self] in
            guard let self, !Task.isCancelled else { return .cancelled }
            let task: Task<R2UploadResult, Error>
            if actionID == ActionID.uploadClipboard {
                guard let payload = self.clipboardReader.readPayload() else {
                    return .failed(message: R2UploadError.clipboardEmpty.message(localization: self.localization))
                }
                task = self.beginClipboardPayloadUpload(payload)
            } else {
                guard let fileURL = self.filePicker() else { return .cancelled }
                guard !Task.isCancelled else { return .cancelled }
                task = self.beginUpload(fileURL)
            }
            do {
                _ = try await task.value
                return .succeeded()
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .failed(message: localizedMessage(for: error))
            }
        }, cancel: { [weak self] in
            self?.cancelUpload()
        })
    }

    var rowState: PluginPanelRowState {
        PluginPanelRowState(
            subtitle: status.subtitle(localization: localization),
            isOn: status.isUploading,
            isEnabled: true,
            isAvailable: true,
            detail: isExpanded ? buildDetail() : nil,
            errorMessage: status.errorMessage
        )
    }

    private func buildDetail() -> PluginPanelDetail {
        var controls: [PluginPanelControl] = [
            PluginPanelControl(
                id: ControlID.uploadClipboard,
                kind: .actionRow,
                options: [],
                selectedOptionID: nil,
                dateValue: nil,
                minimumDate: nil,
                displayedComponents: nil,
                datePickerStyle: nil,
                sectionTitle: nil,
                actionTitle: "上传剪贴板图片/文件",
                actionIconSystemName: "doc.on.clipboard",
                actionBehavior: .dismissBeforeHandling,
                isEnabled: !status.isUploading
            ),
            PluginPanelControl(
                id: ControlID.upload,
                kind: .actionRow,
                options: [],
                selectedOptionID: nil,
                dateValue: nil,
                minimumDate: nil,
                displayedComponents: nil,
                datePickerStyle: nil,
                sectionTitle: nil,
                actionTitle: "选择文件并上传…",
                actionIconSystemName: "folder",
                actionBehavior: .dismissBeforeHandling,
                isEnabled: !status.isUploading
            ),
        ]

        let recentEntries = Array(configurationStore.uploadHistory.prefix(5))
        for (index, entry) in recentEntries.enumerated() {
            let control = PluginPanelControl(
                id: "\(ControlID.copyHistoryPrefix)\(entry.id)",
                kind: .actionRow,
                options: [],
                selectedOptionID: nil,
                dateValue: nil,
                minimumDate: nil,
                displayedComponents: nil,
                datePickerStyle: nil,
                sectionTitle: index == 0 ? "最近上传" : nil,
                actionTitle: entry.displayName,
                actionIconSystemName: "doc.on.doc",
                actionBehavior: .keepPresented,
                showsLeadingDivider: index == 0,
                isEnabled: entry.publicURL != nil
            )
            controls.append(control)
        }
        return PluginPanelDetail(controls: controls)
    }

    var settingsPage: PluginSettingsPage? {
        .workspace(description: metadata.defaultDescription, scrolling: .host) { [weak self] context in
            if let self {
                R2SettingsView(
                    plugin: self,
                    settingsContext: context,
                    localization: localization
                )
            } else {
                EmptyView()
            }
        }
    }

    func deactivate(reason: PluginDeactivationReason) {
        cancelUpload()
    }

    func handleShortcutAction(id: String) {
        switch id {
        case ShortcutID.upload:
            chooseAndUpload()
        case ShortcutID.uploadClipboard:
            uploadClipboard()
        default:
            return
        }
    }

    func handleAction(_ action: PluginPanelAction) {
        switch action {
        case let .setDisclosureExpanded(expanded):
            isExpanded = expanded
            notifyStateChange()
        case let .invokeAction(id):
            if id == ControlID.upload {
                chooseAndUpload()
            } else if id == ControlID.uploadClipboard {
                uploadClipboard()
            } else if id.hasPrefix(ControlID.copyHistoryPrefix) {
                let entryID = String(id.dropFirst(ControlID.copyHistoryPrefix.count))
                copyHistoryEntry(id: entryID)
            }
        case .setSwitch, .setSelection, .setNavigationSelection, .clearNavigationSelection, .setSlider, .setDate:
            return
        }
    }

    func chooseAndUpload() {
        guard ensureConfiguredForManualAction() else { return }
        guard let fileURL = filePicker() else { return }
        let task = beginUpload(fileURL)
        Task {
            _ = try? await task.value
        }
    }

    func uploadClipboard() {
        guard ensureConfiguredForManualAction() else { return }
        guard let payload = clipboardReader.readPayload() else {
            presentImmediateFailure(R2UploadError.clipboardEmpty)
            return
        }
        let task = beginClipboardPayloadUpload(payload)
        Task {
            _ = try? await task.value
        }
    }

    func uploadDroppedFileURLs(_ urls: [URL]) {
        guard ensureConfiguredForManualAction() else { return }
        guard let fileURL = urls.first(where: { url in
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            return values?.isRegularFile == true
        }) else {
            presentImmediateFailure(R2UploadError.invalidFile)
            return
        }
        let task = beginUpload(fileURL)
        Task {
            _ = try? await task.value
        }
    }

    func uploadImageData(_ data: Data, suggestedName: String = "dropped.png") {
        guard ensureConfiguredForManualAction() else { return }
        let task = beginClipboardPayloadUpload(.imageData(data, suggestedName: suggestedName))
        Task {
            _ = try? await task.value
        }
    }

    func copyHistoryEntry(id: String) {
        guard let entry = configurationStore.uploadHistory.first(where: { $0.id == id }),
              let text = entry.copyText(for: configurationStore.configuration.copyFormat) else {
            return
        }
        clipboard.copy(text)
    }

    private func ensureConfiguredForManualAction() -> Bool {
        guard isConfigured else {
            status = .failed(localization.string(
                "error.configuration.openSettings",
                defaultValue: "请先在设置中完成 R2 配置。"
            ))
            notifyStateChange()
            scheduleStatusReset(generation: uploadGeneration)
            requestSettingsPresentation?()
            return false
        }
        return true
    }

    private func presentImmediateFailure(_ error: Error) {
        status = .failed(localizedMessage(for: error))
        notifyStateChange()
        scheduleStatusReset(generation: uploadGeneration)
    }

    @discardableResult
    func beginUpload(_ fileURL: URL) -> Task<R2UploadResult, Error> {
        startUploadTask(initialName: fileURL.lastPathComponent) { [weak self] generation in
            guard let self else { throw CancellationError() }
            let configuration = self.configurationStore.configuration
            let prepared = try self.imagePreprocessor.preprocess(
                fileURL: fileURL,
                configuration: configuration
            )
            defer { prepared.cleanupIfTemporary() }
            return try await self.prepareAndUpload(
                prepared,
                configuration: configuration,
                generation: generation
            )
        }
    }

    @discardableResult
    func beginClipboardPayloadUpload(_ payload: R2ClipboardPayload) -> Task<R2UploadResult, Error> {
        switch payload {
        case let .fileURL(url):
            return beginUpload(url)
        case let .imageData(data, suggestedName):
            return startUploadTask(initialName: suggestedName) { [weak self] generation in
                guard let self else { throw CancellationError() }
                let configuration = self.configurationStore.configuration
                let prepared = try self.imagePreprocessor.preprocessClipboardImage(
                    data: data,
                    suggestedName: suggestedName,
                    configuration: configuration
                )
                defer { prepared.cleanupIfTemporary() }
                return try await self.prepareAndUpload(
                    prepared,
                    configuration: configuration,
                    generation: generation
                )
            }
        }
    }

    private func startUploadTask(
        initialName: String,
        operation: @escaping @MainActor (UInt64) async throws -> R2UploadResult
    ) -> Task<R2UploadResult, Error> {
        cancelActiveUpload(updateStatus: false)
        uploadGeneration &+= 1
        let generation = uploadGeneration
        status = .preparing(initialName)
        notifyStateChange()
        let task = Task { [weak self] () throws -> R2UploadResult in
            guard let self else { throw CancellationError() }
            do {
                return try await operation(generation)
            } catch {
                self.handlePreparationError(error, generation: generation)
                throw error
            }
        }
        uploadTask = task
        return task
    }

    func cancelUpload() {
        cancelActiveUpload(updateStatus: true)
    }

    private var isConfigured: Bool {
        configurationStore.configuration.isComplete
            && configurationStore.hasStoredSecret
    }

    private func prepareAndUpload(
        _ prepared: R2PreprocessedUploadFile,
        configuration: R2Configuration,
        generation: UInt64
    ) async throws -> R2UploadResult {
        let secret = try configurationStore.loadSecret()
        let effectiveConfiguration = configuration.effectiveConfiguration(at: now())

        if configuration.silentUpload {
            let objectName = R2UploadNameGenerator.silentFileName(
                for: prepared.fileURL.lastPathComponent
            )
            try Task.checkCancellation()
            guard generation == uploadGeneration else { throw CancellationError() }
            status = .uploading(objectName, progress: 0)
            notifyStateChange()
            let progressRelay = makeProgressRelay(objectName: objectName, generation: generation)
            return try await performUpload(
                prepared.fileURL,
                byteCount: prepared.byteCount,
                objectName: objectName,
                configuration: effectiveConfiguration,
                copyFormat: configuration.copyFormat,
                silent: true,
                secretAccessKey: secret,
                generation: generation,
                progressRelay: progressRelay
            )
        }

        var proposedName = prepared.fileURL.lastPathComponent
        while true {
            guard let objectName = await progressPresenter.requestObjectName(
                fileName: proposedName
            ) else {
                if generation == uploadGeneration {
                    uploadTask = nil
                    status = .idle
                    notifyStateChange()
                }
                throw CancellationError()
            }
            try Task.checkCancellation()
            guard generation == uploadGeneration else { throw CancellationError() }

            let exists = try await objectChecker.objectExists(
                objectName: objectName,
                configuration: effectiveConfiguration,
                secretAccessKey: secret
            )
            try Task.checkCancellation()
            guard generation == uploadGeneration else { throw CancellationError() }
            if exists {
                let resolution = await progressPresenter.requestConflictResolution(
                    fileName: objectName
                )
                try Task.checkCancellation()
                guard generation == uploadGeneration else { throw CancellationError() }
                if resolution == .rename {
                    proposedName = R2UploadNameGenerator.randomFileName(
                        preservingExtensionOf: objectName
                    )
                    continue
                }
                if resolution == .cancelled {
                    throw CancellationError()
                }
            }

            progressPresenter.beginProgress(fileName: objectName) { [weak self] in
                self?.cancelUpload()
            }
            status = .uploading(objectName, progress: 0)
            notifyStateChange()
            let progressRelay = makeProgressRelay(objectName: objectName, generation: generation)
            return try await performUpload(
                prepared.fileURL,
                byteCount: prepared.byteCount,
                objectName: objectName,
                configuration: effectiveConfiguration,
                copyFormat: configuration.copyFormat,
                silent: false,
                secretAccessKey: secret,
                generation: generation,
                progressRelay: progressRelay
            )
        }
    }

    private func makeProgressRelay(objectName: String, generation: UInt64) -> R2ProgressRelay {
        R2ProgressRelay { [weak self] progress in
            Task { @MainActor in
                self?.updateProgress(
                    progress,
                    fileName: objectName,
                    generation: generation
                )
            }
        }
    }

    private func performUpload(
        _ fileURL: URL,
        byteCount: Int,
        objectName: String,
        configuration: R2Configuration,
        copyFormat: R2CopyFormat,
        silent: Bool,
        secretAccessKey: String,
        generation: UInt64,
        progressRelay: R2ProgressRelay
    ) async throws -> R2UploadResult {
        do {
            let result = try await uploader.upload(
                fileURL: fileURL,
                objectName: objectName,
                configuration: configuration,
                secretAccessKey: secretAccessKey,
                progress: progressRelay.report
            )
            try Task.checkCancellation()
            guard generation == uploadGeneration else {
                throw CancellationError()
            }

            uploadTask = nil
            progressPresenter.dismiss()
            configurationStore.recordUpload(result: result, byteCount: byteCount, uploadedAt: now())
            status = .succeeded(result)
            notifyStateChange()

            if silent {
                if let url = result.url {
                    clipboard.copy(copyFormat.formatted(url: url))
                }
            } else {
                let shouldCopyLink = completionNotifier.notify(
                    fileName: objectName,
                    result: result
                )
                if shouldCopyLink, let url = result.url {
                    clipboard.copy(copyFormat.formatted(url: url))
                }
            }

            scheduleStatusReset(generation: generation)
            logger.info(
                "R2 upload succeeded for object \(result.objectKey, privacy: .public)"
            )
            return result
        } catch {
            if generation != uploadGeneration
                || Task.isCancelled
                || Self.isCancellation(error)
            {
                if generation == uploadGeneration {
                    uploadTask = nil
                    progressPresenter.dismiss()
                    status = .idle
                    notifyStateChange()
                }
                throw CancellationError()
            }
            uploadTask = nil
            progressPresenter.dismiss()
            status = .failed(localizedMessage(for: error))
            notifyStateChange()
            scheduleStatusReset(generation: generation)
            logger.error(
                "R2 upload failed: \(error.localizedDescription, privacy: .private)"
            )
            throw error
        }
    }

    private func handlePreparationError(_ error: Error, generation: UInt64) {
        guard generation == uploadGeneration,
              case .preparing = status else { return }
        uploadTask = nil
        progressPresenter.dismiss()
        if Task.isCancelled || Self.isCancellation(error) {
            status = .idle
        } else {
            status = .failed(localizedMessage(for: error))
            scheduleStatusReset(generation: generation)
            logger.error(
                "R2 object check failed: \(error.localizedDescription, privacy: .private)"
            )
        }
        notifyStateChange()
    }

    private func cancelActiveUpload(updateStatus: Bool) {
        uploadGeneration &+= 1
        uploadTask?.cancel()
        uploadTask = nil
        progressPresenter.dismiss()
        statusResetTask?.cancel()
        statusResetTask = nil
        if updateStatus, status != .idle {
            status = .idle
            notifyStateChange()
            logger.info("R2 upload cancelled")
        }
    }

    private func updateProgress(
        _ progress: Double,
        fileName: String,
        generation: UInt64
    ) {
        guard generation == uploadGeneration, status.isUploading else { return }
        let clamped = min(1, max(0, progress))
        progressPresenter.update(progress: clamped)
        status = .uploading(fileName, progress: clamped)
        notifyStateChange()
    }

    private func scheduleStatusReset(generation: UInt64) {
        statusResetTask?.cancel()
        guard let terminalStatusDuration else { return }
        statusResetTask = Task { [weak self] in
            do {
                try await Task.sleep(for: terminalStatusDuration)
            } catch {
                return
            }
            guard let self,
                  generation == self.uploadGeneration,
                  !self.status.isUploading else {
                return
            }
            self.status = .idle
            self.statusResetTask = nil
            self.notifyStateChange()
        }
    }

    private func notifyStateChange() {
        onStateChange?()
    }

    private func localizedMessage(for error: Error) -> String {
        if let uploadError = error as? R2UploadError {
            return uploadError.message(localization: localization)
        }
        if let secretError = error as? R2SecretStoreError {
            return secretError.message(localization: localization)
        }
        return error.localizedDescription
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private static func chooseFile(localization: PluginLocalization) -> URL? {
        let panel = NSOpenPanel()
        panel.title = localization.string(
            "filePicker.title",
            defaultValue: "选择要上传到 R2 的文件"
        )
        panel.allowedContentTypes = [.data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        PluginPresentationSafety.prepareForWindowOrdering()
        return panel.runModal() == .OK ? panel.url : nil
    }
}

extension CloudflareR2Plugin: PluginPortablePreferencesProviding, PluginPortablePreferencesRestorationReporting,
    PluginPersistentPreferencesChangeSignaling {
    var onPersistentPreferencesChange: (() -> Void)? {
        get { configurationStore.onPersistentPreferencesChange }
        set { configurationStore.onPersistentPreferencesChange = newValue }
    }
    func makePortablePreferencesBackup() -> Data? { configurationStore.portableBackup() }
    func restorePortablePreferences(from data: Data) { _ = restorePortablePreferencesReportingResult(from: data) }
    func restorePortablePreferencesReportingResult(from data: Data) -> Bool {
        guard configurationStore.restorePortableBackup(data) else { return false }
        onStateChange?()
        return true
    }
}
