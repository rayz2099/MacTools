import AppKit
import ApplicationServices
import Carbon
import Foundation
import SwiftUI
import MacToolsPluginKit

public final class WindowLayoutsPluginFactory: NSObject, MacToolsPluginBundleFactory {
    public static func makeProvider(context: PluginRuntimeContext) throws -> any PluginProvider {
        WindowLayoutsPluginProvider(context: context)
    }
}

@MainActor
private struct WindowLayoutsPluginProvider: PluginProvider {
    let context: PluginRuntimeContext

    func makePlugins() -> [any MacToolsPlugin] {
        [WindowLayoutsPlugin(context: context)]
    }
}

@MainActor
final class WindowLayoutsPlugin: MacToolsPlugin, AccessibilityPermissionRefreshing, DisplayTopologyRefreshing,
    PluginActionProviding, PluginActionPermissionProviding,
    PluginActionExposureProviding, PluginActionExecutionRevisionProviding,
    PluginActionSafetyStateChangeProviding,
    PluginActionShortcutSettingsProviding, PluginRetiredActionShortcutProviding,
    PluginActionShortcutPresetApplying, PluginActionShortcutReplacementTransactionApplying,
    PluginActionShortcutAssignmentChangeHandling, ObservableObject,
    PluginFocusedWindowTargetConsuming, PluginInputGestureClaimProviding,
    PluginInputGestureConflictConsuming, PluginPortablePreferencesProviding,
    PluginPortablePreferencesRestorationReporting, PluginPersistentPreferencesChangeSignaling,
    PluginPortablePreferencesActionReferencesProviding, PluginActionReferenceBackupProviding
{
    private enum PermissionID { static let accessibility = "accessibility" }
    enum ShortcutID { static let toggleOverlay = "toggle-overlay" }
    enum OverlayShortcutGroup { static let id = "overlay" }
    static let defaultOverlayShortcutBinding = ShortcutBinding(
        keyCode: UInt16(kVK_ANSI_M),
        modifiers: [.shift, .command]
    )
    enum SettingsID {
        static let gap = "gap"
        static let cyclesHalves = "cycles-halves"
        static let respectsStageManager = "respects-stage-manager"
        static let showsCommandFeedback = "shows-command-feedback"
        static let centeredGuidesEnabled = "centered-guides.enabled"
        static let modifierDragEnabled = "modifier-drag.enabled"
        static let modifierDragShowsIndicator = "modifier-drag.shows-indicator"
        static let reset = "reset"
        static let addCustom = "add-custom"
    }

    enum RetiredActionID {
        static let nextDesktop = "move-to-next-desktop"
        static let previousDesktop = "move-to-previous-desktop"
        static let all: Set<String> = [nextDesktop, previousDesktop]
    }

    private struct ActionDescriptor {
        let operation: WindowLayoutOperation
        let title: String
        let description: String
        let systemImage: String
    }

    var metadata: PluginMetadata {
        PluginMetadata(
            id: "window-layouts",
            title: localization.string("metadata.title", defaultValue: "窗口布局"),
            iconName: "rectangle.3.group",
            iconTint: Color(nsColor: .systemTeal),
            order: 65,
            defaultDescription: localization.string(
                "metadata.description",
                defaultValue: "排列聚焦窗口并创建自定义布局"
            )
        )
    }
    var onStateChange: (() -> Void)?
    var onActionSafetyStateChange: (() -> Void)?
    private let persistentPreferencesChanges = PluginPersistentPreferencesChangeEmitter()
    var onPersistentPreferencesChange: (() -> Void)? {
        get { persistentPreferencesChanges.onChange }
        set { persistentPreferencesChanges.onChange = newValue }
    }
    private var isActive = false
    var requestPermissionGuidance: ((String) -> Void)?
    var shortcutBindingResolver: ((String) -> ShortcutBinding?)?
    var previewActionShortcutPreset: ((
        Set<String>,
        [String: ShortcutBinding]
    ) -> PluginActionShortcutPresetPreview)?
    var applyActionShortcutPreset: ((Set<String>, [String: ShortcutBinding]) -> String?)?
    var currentActionShortcutBindings: ((Set<String>) -> [String: [ShortcutBinding]])?
    var performActionShortcutReplacementTransaction: ((
        Set<String>,
        [String: ShortcutBinding],
        () -> String?
    ) -> String?)?
    @Published private(set) var actionShortcutAssignmentRevision: UInt64 = 0
    @Published private(set) var customCommandSettingsRevision: UInt64 = 0
    @Published private(set) var customCommandDeletionError: String?
    var focusedWindowTargetProvider: (() -> PluginFocusedWindowTarget?)? {
        didSet {
            applicationTarget.targetProvider = focusedWindowTargetProvider
        }
    }

    let localization: PluginLocalization
    let store: WindowLayoutsStore
    private let executor: WindowLayoutExecuting
    private let overlaySessionController: WindowOverlaySessionController
    private let applicationTarget: WindowLayoutsApplicationTarget
    private let accessibilityTrusted: @MainActor @Sendable () -> Bool
    private let requestAccessibilityTrust: @MainActor @Sendable (Bool) -> Bool
    private let makeModifierDragSession: @MainActor () -> any WindowModifierDragSessionManaging
    private var isAccessibilityGranted: Bool
    private var modifierDragSession: (any WindowModifierDragSessionManaging)?
    var modifierDragError: String?
    var modifierDragMonitorStartFailed = false
    private var externalGestureConflicts: [PluginInputGestureConflict] = []

    var actionExecutionRevision: UInt64 { store.revision }

    func actionShortcutAssignmentsDidChange() {
        actionShortcutAssignmentRevision &+= 1
    }

    init(
        context: PluginRuntimeContext = PluginRuntimeContext(pluginID: "window-layouts"),
        executor: WindowLayoutExecuting? = nil,
        makeModifierDragSession: (@MainActor () -> any WindowModifierDragSessionManaging)? = nil,
        accessibilityTrusted: @escaping @MainActor @Sendable () -> Bool = AXIsProcessTrusted,
        requestAccessibilityTrust: @escaping @MainActor @Sendable (Bool) -> Bool = WindowLayoutsAccessibilityCheck.requestTrust
    ) {
        let localization = PluginLocalization(bundle: context.resourceBundle)
        self.localization = localization
        let store = WindowLayoutsStore(storage: context.storage)
        self.store = store
        self.accessibilityTrusted = accessibilityTrusted
        self.requestAccessibilityTrust = requestAccessibilityTrust
        self.makeModifierDragSession = makeModifierDragSession ?? {
            WindowModifierDragSession(
                hudPresenter: WindowModifierDragHUDController(
                    movePointerTitleProvider: {
                        localization.string(
                            "settings.modifierDrag.hud.movePointer",
                            defaultValue: "Move the pointer to reposition the window"
                        )
                    },
                    movingWindowTitleProvider: {
                        localization.string(
                            "settings.modifierDrag.hud.movingWindow",
                            defaultValue: "Moving window — release the keys to finish"
                        )
                    }
                ),
                localizedErrorMessage: { error in
                    switch error {
                    case .noWindowUnderPointer:
                        return localization.string(
                            "error.noWindowUnderPointer",
                            defaultValue: "No movable window under pointer"
                        )
                    case .windowCannotMove:
                        return localization.string(
                            "error.windowCannotMove",
                            defaultValue: "Window cannot move"
                        )
                    case .accessibilityRequired:
                        return localization.string(
                            "error.accessibilityRequired",
                            defaultValue: "Accessibility required"
                        )
                    default:
                        return localization.string(
                            "error.frameWriteFailed",
                            defaultValue: "Unable to move window"
                        )
                    }
                }
            )
        }
        self.isAccessibilityGranted = accessibilityTrusted()
        let applicationTarget = WindowLayoutsApplicationTarget()
        self.applicationTarget = applicationTarget
        if let executor {
            self.executor = executor
        } else {
            let accessibilityWorker = WindowAccessibilityWorker()
            let frameAdapter = AccessibilityWindowFrameAdapter(worker: accessibilityWorker)
            self.executor = WindowLayoutService(
                focusedWindowResolver: SystemFocusedWindowResolver(
                    accessibilityTrusted: accessibilityTrusted,
                    frontmostTarget: { applicationTarget.target() },
                    worker: accessibilityWorker
                ),
                frameReader: frameAdapter,
                frameWriter: frameAdapter,
                fullScreenWriter: frameAdapter
            )
        }
        self.overlaySessionController = WindowOverlaySessionController(executor: self.executor)
        var lastPortableSnapshot = store.portableBackup()
        self.store.onMutation = { [weak self] in
            let snapshot = store.portableBackup()
            let portableChanged = snapshot != lastPortableSnapshot
            lastPortableSnapshot = snapshot
            self?.customCommandSettingsRevision &+= 1
            self?.onStateChange?()
            if portableChanged { self?.persistentPreferencesChanges.didPersist() }
        }
        self.store.onSafetyPolicyMutation = { [weak self] in
            self?.onActionSafetyStateChange?()
        }
    }

    var activeInputGestureClaims: [PluginInputGestureClaim] {
        guard store.modifierDragEnabled,
              isAccessibilityGranted,
              !modifierDragMonitorStartFailed
        else { return [] }
        return [modifierDragClaim]
    }

    func makePortablePreferencesBackup() -> Data? { store.portableBackup() }

    func restorePortablePreferences(from data: Data) {
        _ = restorePortablePreferencesReportingResult(from: data)
    }

    func restorePortablePreferencesReportingResult(from data: Data) -> Bool {
        guard store.restorePortableBackup(data) else { return false }
        isAccessibilityGranted = accessibilityTrusted()
        if isActive { applyModifierDragConfiguration() }
        return true
    }

    func actionReferences(inPortablePreferences data: Data) -> [ActionReference]? {
        store.customActionIDs(inPortableBackup: data)?.map {
            ActionReference(key: ActionKey(providerID: metadata.id, actionID: $0))
        }
    }

    func backupDisposition(for reference: ActionReference) -> PluginActionReferenceBackupDisposition {
        guard reference.key.providerID == metadata.id, reference.parameters.entries.isEmpty else { return .excluded }
        if WindowLayoutOperation(rawValue: reference.key.actionID) != nil { return .selfContained }
        let prefix = "custom."
        if reference.key.actionID.hasPrefix(prefix),
           let id = UUID(uuidString: String(reference.key.actionID.dropFirst(prefix.count))),
           reference.key.actionID == prefix + id.uuidString.lowercased() {
            return .requiresPluginPreferences
        }
        return .excluded
    }

    var permissionRequirements: [PluginPermissionRequirement] {
        [
            PluginPermissionRequirement(
                id: PermissionID.accessibility,
                kind: .accessibility,
                title: localizedKey("permission.accessibility.title", "辅助功能"),
                description: localizedKey(
                    "permission.accessibility.description",
                    "用于读取并调整应用窗口的位置、大小和全屏状态。"
                )
            )
        ]
    }

    var settingsPage: PluginSettingsPage? {
        .form(description: metadata.defaultDescription, sections: settingsSections)
    }

    var shortcutDefinitions: [PluginShortcutDefinition] {
        [
            PluginShortcutDefinition(
                id: ShortcutID.toggleOverlay,
                title: localizedKey("shortcut.toggleOverlay.title", "呼出窗口布局面板"),
                description: localizedKey(
                    "shortcut.toggleOverlay.description",
                    "在当前聚焦窗口居中显示单键布局浮层（再次按下或按 Esc 关闭）。"
                ),
                actionID: ShortcutID.toggleOverlay,
                scope: .global,
                defaultBinding: Self.defaultOverlayShortcutBinding,
                isRequired: false,
                settingsGroupID: OverlayShortcutGroup.id,
                settingsControlTitle: localizedKey("shortcut.toggleOverlay.controlTitle", "布局面板快捷键"),
                settingsControlSystemImage: "keyboard"
            )
        ]
    }

    var actionShortcutSettingsConfiguration: PluginActionShortcutSettingsConfiguration {
        PluginActionShortcutSettingsConfiguration(
            title: localizedKey("settings.shortcuts.title", "窗口布局快捷键"),
            description: localizedKey(
                "settings.shortcuts.description",
                "使用预设后，可单独修改任意全局快捷键。"
            ),
            actionIDs: Set(WindowLayoutOperation.allCases.map(\.rawValue) + store.customCommands.map(\.actionID))
        )
    }

    var retiredActionShortcutIDs: Set<String> { RetiredActionID.all }

    var actionDefinitions: [ActionDefinition] {
        let builtIns = actionDescriptors.map { descriptor in
            actionDefinition(
                actionID: descriptor.operation.rawValue,
                title: localizedKey(
                    "action.\(descriptor.operation.rawValue).title",
                    descriptor.title
                ),
                description: localizedKey(
                    "action.\(descriptor.operation.rawValue).description",
                    descriptor.description
                ),
                systemImage: descriptor.systemImage,
                externalInvocationPolicy: .allowed
            )
        }
        let custom = store.customCommands.map { command in
            actionDefinition(
                actionID: command.actionID,
                title: command.name,
                description: localizedKey(
                    "action.custom.description",
                    "应用自定义窗口大小和固定位置。"
                ),
                systemImage: "macwindow.on.rectangle",
                externalInvocationPolicy: command.allowExternalInvocation ? .allowed : .unavailable
            )
        }
        return builtIns + custom
    }

    func permissionRequirementIDs(for actionKey: ActionKey) -> [String] {
        guard actionKey.providerID == metadata.id,
              WindowLayoutOperation(rawValue: actionKey.actionID) != nil
                || store.customCommand(actionID: actionKey.actionID) != nil
        else { return [] }
        return [PermissionID.accessibility]
    }

    func exposurePolicy(
        for reference: ActionReference,
        on surface: ActionExposureSurface
    ) -> ActionExposurePolicy {
        .automatic
    }

    func actionAvailability(for reference: ActionReference) -> ActionAvailability {
        guard reference.key.providerID == metadata.id else {
            return .unavailable(PluginKitLocalization.actionUnavailable)
        }
        isAccessibilityGranted = accessibilityTrusted()
        guard isAccessibilityGranted else {
            return .unavailable(localizedMessage(for: .accessibilityRequired))
        }
        let actionID = reference.key.actionID
        if WindowLayoutOperation(rawValue: actionID) != nil
            || store.customCommand(actionID: actionID) != nil {
            return .available
        }
        return .unavailable(PluginKitLocalization.actionUnavailable)
    }

    func beginAction(_ invocation: ActionInvocation) throws -> ActionExecutionHandle {
        let actionID = invocation.reference.key.actionID
        guard invocation.reference.key.providerID == metadata.id else {
            return ActionExecutionHandle { .failed(message: PluginKitLocalization.actionInvalidParameters) }
        }
        let options = executionOptions
        let successMessage = successFeedbackMessage(
            actionID: actionID,
            source: invocation.source
        )
        if let operation = WindowLayoutOperation(rawValue: actionID) {
            return ActionExecutionHandle { [weak self] in
                guard let self else { return .failed(message: PluginKitLocalization.actionUnavailable) }
                guard self.accessibilityTrusted() else {
                    return .failed(message: self.localizedMessage(for: .accessibilityRequired))
                }
                return self.actionResult(
                    await self.executor.execute(operation, options: options),
                    successMessage: successMessage
                )
            }
        }
        guard let command = store.customCommand(actionID: actionID) else {
            return ActionExecutionHandle { .failed(message: PluginKitLocalization.actionUnavailable) }
        }
        return ActionExecutionHandle { [weak self] in
            guard let self else { return .failed(message: PluginKitLocalization.actionUnavailable) }
            guard self.accessibilityTrusted() else {
                return .failed(message: self.localizedMessage(for: .accessibilityRequired))
            }
            return self.actionResult(
                await self.executor.execute(command, options: options),
                successMessage: successMessage
            )
        }
    }

    func handleShortcutAction(id: String) {
        if id == ShortcutID.toggleOverlay {
            toggleOverlaySession()
            return
        }
        let options = executionOptions
        let operation = WindowLayoutOperation(rawValue: id)
        let command = store.customCommand(actionID: id)
        Task { @MainActor [weak self] in
            guard let self, self.accessibilityTrusted() else { return }
            if let operation {
                _ = await self.executor.execute(operation, options: options)
            } else if let command {
                _ = await self.executor.execute(command, options: options)
            }
        }
    }

    private func toggleOverlaySession() {
        isAccessibilityGranted = accessibilityTrusted()
        if !isAccessibilityGranted {
            isAccessibilityGranted = requestAccessibilityTrust(true)
            guard isAccessibilityGranted else {
                overlaySessionController.dismiss()
                requestPermissionGuidance?(PermissionID.accessibility)
                onStateChange?()
                return
            }
        }
        let options = executionOptions
        let overlayBinding = shortcutBindingResolver?(ShortcutID.toggleOverlay)
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.overlaySessionController.toggle(
                options: options,
                overlayBinding: overlayBinding
            )
        }
    }

    func activate(context: PluginRuntimeContext) {
        isActive = true
        refreshAccessibilityPermission()
        applyModifierDragConfiguration()
    }

    func deactivate(reason: PluginDeactivationReason) {
        isActive = false
        stopModifierDragSession()
        overlaySessionController.dismiss()
    }

    func refresh() {
        refreshAccessibilityPermission()
        applyModifierDragConfiguration()
    }

    func refreshDisplayTopology() {
        modifierDragSession?.cancelCenteredGuides()
        overlaySessionController.dismiss()
    }

    func refreshAccessibilityPermission() {
        let previous = isAccessibilityGranted
        isAccessibilityGranted = accessibilityTrusted()
        if previous != isAccessibilityGranted {
            if isAccessibilityGranted {
                modifierDragError = nil
                modifierDragMonitorStartFailed = false
            } else {
                overlaySessionController.dismiss()
                if store.modifierDragEnabled {
                    modifierDragError = localizedMessage(for: .accessibilityRequired)
                }
            }
            applyModifierDragConfiguration()
            onStateChange?()
        }
    }

    func permissionState(for permissionID: String) -> PluginPermissionState {
        guard permissionID == PermissionID.accessibility else {
            return PluginPermissionState(isGranted: true, footnote: nil)
        }
        return PluginPermissionState(
            isGranted: isAccessibilityGranted,
            footnote: isAccessibilityGranted
                ? nil
                : localizedKey(
                    "permission.accessibility.footnote",
                    "在系统设置 → 隐私与安全性 → 辅助功能中允许 MacTools。"
                )
        )
    }

    func handlePermissionAction(id: String) {
        guard id == PermissionID.accessibility else { return }
        isAccessibilityGranted = isAccessibilityGranted
            ? accessibilityTrusted()
            : requestAccessibilityTrust(true)
        onStateChange?()
    }

    func handleSettingsAction(_ action: PluginSettingsAction) {
        switch action {
        case let .setNumber(controlID, value, phase):
            guard phase == .committed else { return }
            if controlID == SettingsID.gap {
                store.setGap(value)
            } else {
                updateCustomNumber(controlID: controlID, value: value)
            }
        case let .setBoolean(controlID, value):
            if controlID == SettingsID.cyclesHalves {
                store.setCyclesHalves(value)
            } else if controlID == SettingsID.respectsStageManager {
                store.setRespectsStageManager(value)
                applyModifierDragConfiguration()
            } else if controlID == SettingsID.showsCommandFeedback {
                store.setShowsCommandFeedback(value)
            } else if controlID == SettingsID.centeredGuidesEnabled {
                store.setCenteredGuidesEnabled(value)
                refreshAccessibilityPermission()
                applyModifierDragConfiguration()
                if value && !isAccessibilityGranted { requestPermissionGuidance?(PermissionID.accessibility) }
            } else if controlID == SettingsID.modifierDragEnabled {
                setModifierDragEnabled(value)
            } else if controlID == SettingsID.modifierDragShowsIndicator {
                setShowsModifierDragIndicator(value)
            } else {
                updateBoolean(controlID: controlID, value: value)
            }
        case let .setSelection(controlID, optionID):
            updateCustomSelection(controlID: controlID, optionID: optionID)
        case let .setText(controlID, value, phase):
            guard phase == .committed else { return }
            updateText(controlID: controlID, value: value)
        case let .invoke(controlID):
            handleInvoke(controlID)
        }
    }

    private var executionOptions: WindowLayoutExecutionOptions {
        WindowLayoutExecutionOptions(
            gap: store.gap,
            cyclesHalves: store.cyclesHalves,
            respectsStageManager: store.respectsStageManager
        )
    }

    private func actionResult(
        _ result: Result<Void, WindowLayoutError>,
        successMessage: String?
    ) -> ActionExecutionResult {
        switch result {
        case .success: .succeeded(message: successMessage)
        case .failure(.executionCancelled): .cancelled
        case let .failure(error): .failed(message: localizedMessage(for: error))
        }
    }

    private func successFeedbackMessage(
        actionID: String,
        source: ActionExecutionSource
    ) -> String? {
        guard store.showsCommandFeedback,
              source == .globalShortcut || source == .trackpadGesture
        else {
            return nil
        }
        return actionDefinitions.first(where: { $0.key.actionID == actionID })?.title
    }

    private func actionDefinition(
        actionID: String,
        title: String,
        description: String,
        systemImage: String,
        externalInvocationPolicy: ActionExternalInvocationPolicy
    ) -> ActionDefinition {
        ActionDefinition(
            key: ActionKey(providerID: metadata.id, actionID: actionID),
            title: title,
            description: description,
            keywords: [metadata.title, title, "window", "layout", "tile"],
            systemImage: systemImage,
            risk: .safe,
            externalInvocationPolicy: externalInvocationPolicy,
            capabilities: [.background, .foregroundInteractive, .cancellable],
            concurrencyPolicy: .serialize,
            executionTimeoutSeconds: 15
        )
    }

    private var settingsSections: [PluginSettingsSection] {
        var sections = [
            overlayShortcutSection,
            generalSettingsSection,
            modifierDragSettingsSection,
            shortcutPresetSection,
            customCommandOverviewSection,
        ]
        sections.append(contentsOf: store.customCommands.map(customCommandSection))
        return sections
    }

    private var modifierDragSettingsSection: PluginSettingsSection {
        PluginSettingsSection(
            id: "modifier-drag",
            title: localizedKey("settings.modifierDrag.sectionTitle", "修饰键拖移"),
            systemImage: "cursorarrow.motionlines",
            footer: modifierDragFooter
        ) { [weak self] _ in
            if let self {
                WindowModifierDragSettingsView(plugin: self)
            }
        }
    }

    var isModifierDragEnabled: Bool { store.modifierDragEnabled }
    var modifierDragModifiers: ShortcutModifiers { store.modifierDragModifiers }
    var showsModifierDragIndicator: Bool { store.modifierDragShowsIndicator }

    func setShowsModifierDragIndicator(_ enabled: Bool) {
        store.setModifierDragShowsIndicator(enabled)
        applyModifierDragConfiguration()
    }

    func setModifierDragModifiers(_ modifiers: ShortcutModifiers) {
        modifierDragError = nil
        modifierDragMonitorStartFailed = false
        store.setModifierDragModifiers(modifiers)
        applyModifierDragConfiguration()
    }

    func inputGestureConflictsDidChange(_ conflicts: [PluginInputGestureConflict]) {
        let previousConflict = modifierDragConflict
        externalGestureConflicts = conflicts
        guard previousConflict != modifierDragConflict else { return }
        applyModifierDragConfiguration()
    }

    func setModifierDragEnabled(_ enabled: Bool) {
        modifierDragError = nil
        modifierDragMonitorStartFailed = false
        guard enabled else {
            store.setModifierDragEnabled(false)
            applyModifierDragConfiguration()
            return
        }

        isAccessibilityGranted = accessibilityTrusted()
        if !isAccessibilityGranted {
            isAccessibilityGranted = requestAccessibilityTrust(true)
        }
        guard isAccessibilityGranted else {
            modifierDragError = localizedMessage(for: .accessibilityRequired)
            requestPermissionGuidance?(PermissionID.accessibility)
            onStateChange?()
            return
        }
        store.setModifierDragEnabled(true)
        applyModifierDragConfiguration()
    }

    func applyModifierDragConfiguration() {
        guard store.centeredGuidesEnabled || (store.modifierDragEnabled && modifierDragConflict == nil),
              isAccessibilityGranted
        else {
            stopModifierDragSession()
            return
        }

        let session: any WindowModifierDragSessionManaging
        if let modifierDragSession {
            session = modifierDragSession
        } else {
            let newSession = makeModifierDragSession()
            newSession.onFailure = { [weak self] error in
                guard let self else { return }
                self.modifierDragError = self.localizedMessage(for: error)
                self.onStateChange?()
            }
            newSession.onSuccess = { [weak self] in
                guard let self, self.modifierDragError != nil else { return }
                self.modifierDragError = nil
                self.onStateChange?()
            }
            modifierDragSession = newSession
            session = newSession
        }
        session.configure(
            modifiers: store.modifierDragModifiers,
            showsIndicator: store.modifierDragShowsIndicator
        )
        session.configureFeatures(
            modifierDragEnabled: store.modifierDragEnabled && modifierDragConflict == nil,
            centeredGuidesEnabled: store.centeredGuidesEnabled,
            respectsStageManager: store.respectsStageManager
        )
        switch session.start() {
        case .success:
            modifierDragMonitorStartFailed = false
        case let .failure(error):
            session.stop()
            modifierDragSession = nil
            modifierDragMonitorStartFailed = true
            modifierDragError = localizedMessage(for: error)
            onStateChange?()
        }
    }

    private func stopModifierDragSession() {
        modifierDragSession?.stop()
        modifierDragSession = nil
    }

    private var modifierDragClaim: PluginInputGestureClaim {
        PluginInputGestureClaim(
            id: "pointer.move.modifiers.\(store.modifierDragModifiers.rawValue)",
            title: localizedKey("settings.modifierDrag.sectionTitle", "修饰键拖移")
                + " \(store.modifierDragModifiers.symbolString)"
        )
    }

    private var modifierDragConflict: PluginInputGestureConflict? {
        externalGestureConflicts.first(where: { $0.claim.id == modifierDragClaim.id })
    }

    private var centeredGuidesDescription: String {
        if store.centeredGuidesEnabled, modifierDragMonitorStartFailed {
            return localizedKey("settings.centeredGuides.unavailable", "无法启用窗口居中参考线，请检查辅助功能权限后重试。")
        }
        return localizedKey(
            "settings.centeredGuides.description",
            "拖移其他应用的窗口时显示参考线，靠近中心松开即可居中。需要辅助功能权限。"
        )
    }

    private var modifierDragFooter: String? {
        if store.modifierDragEnabled {
            if let conflict = modifierDragConflict {
                return localization.format(
                    "settings.modifierDrag.conflictFormat",
                    defaultValue: "该组合正由“%@”使用。修饰键拖移已暂停。",
                    conflict.ownerPluginTitle
                )
            }
            if let modifierDragError { return modifierDragError }
        }
        if store.modifierDragModifiers.rawValue.nonzeroBitCount == 1 {
            return localizedKey(
                "settings.modifierDrag.singleWarning",
                "单个修饰键容易误触，建议使用两个或更多修饰键。"
            )
        }
        return localizedKey(
            "settings.modifierDrag.footer",
            "仅按住所选组合键并移动指针，即可拖移指针下方最上层窗口；无需点击。"
        )
    }

    private var generalSettingsSection: PluginSettingsSection {
        PluginSettingsSection(
            id: "behavior",
            title: localizedKey("settings.behavior.title", "布局行为"),
            systemImage: "rectangle.3.group",
            rows: [
                PluginSettingsRow(
                    id: SettingsID.gap,
                    title: localizedKey("settings.gap.title", "窗口间距"),
                    description: localizedKey(
                        "settings.gap.description",
                        "同时应用于屏幕边缘和相邻平铺窗口。"
                    ),
                    systemImage: "rectangle.inset.filled",
                    control: .slider(
                        value: store.gap,
                        range: WindowLayoutsStore.gapRange,
                        step: 1,
                        valueFormat: PluginSettingsSliderValueFormat(suffix: " pt")
                    )
                ),
                PluginSettingsRow(
                    id: SettingsID.cyclesHalves,
                    title: localizedKey("settings.cycles.title", "循环半屏尺寸"),
                    description: localizedKey(
                        "settings.cycles.description",
                        "重复执行任一半屏命令时，在二分之一、三分之二和三分之一之间循环。"
                    ),
                    control: .toggle(isOn: store.cyclesHalves)
                ),
                PluginSettingsRow(
                    id: SettingsID.respectsStageManager,
                    title: localizedKey("settings.stageManager.title", "避让台前调度"),
                    description: localizedKey(
                        "settings.stageManager.description",
                        "台前调度缩略图可见时，不把窗口放到缩略图下方。"
                    ),
                    control: .toggle(isOn: store.respectsStageManager)
                ),
                PluginSettingsRow(
                    id: SettingsID.centeredGuidesEnabled,
                    title: localizedKey("settings.centeredGuides.title", "窗口居中参考线"),
                    description: centeredGuidesDescription,
                    control: .toggle(isOn: store.centeredGuidesEnabled)
                ),
                PluginSettingsRow(
                    id: SettingsID.showsCommandFeedback,
                    title: localizedKey("settings.feedback.title", "显示命令反馈"),
                    description: localizedKey(
                        "settings.feedback.description",
                        "使用全局快捷键或触控板手势时，短暂显示成功提示；失败始终显示。"
                    ),
                    control: .toggle(isOn: store.showsCommandFeedback)
                ),
                PluginSettingsRow(
                    id: SettingsID.reset,
                    title: localizedKey("settings.reset.title", "恢复默认设置"),
                    description: localizedKey(
                        "settings.reset.description",
                        "不会删除自定义命令。"
                    ),
                    control: .action(
                        title: localizedKey("settings.reset.button", "恢复"),
                        role: .normal
                    )
                )
            ]
        )
    }

    func publishCustomCommandDeletionError(_ error: String?) {
        guard customCommandDeletionError != error else { return }
        customCommandDeletionError = error
        customCommandSettingsRevision &+= 1
        onStateChange?()
    }

    private func localizedMessage(for error: WindowLayoutError) -> String {
        switch error {
        case .executionCancelled: localizedKey("error.executionCancelled", "窗口布局操作已取消。")
        case .executionQueueFull: localizedKey("error.executionQueueFull", "等待中的窗口布局操作过多。")
        case .accessibilityRequired: localizedKey("error.accessibilityRequired", "窗口布局需要辅助功能权限。")
        case .noFocusedWindow: localizedKey("error.noFocusedWindow", "没有可用的聚焦窗口。")
        case .noWindowUnderPointer: localizedKey(
            "error.noWindowUnderPointer",
            "指针下方没有可移动的窗口。"
        )
        case .windowUnavailable: localizedKey("error.windowUnavailable", "当前窗口已不可用。")
        case .windowCannotMove: localizedKey("error.windowCannotMove", "此窗口无法移动。")
        case .windowCannotResize: localizedKey("error.windowCannotResize", "此窗口无法调整大小。")
        case .windowCannotResizeFurther: localizedKey("error.windowCannotResizeFurther", "窗口无法进一步调整大小。")
        case .windowSizeConstrained: localizedKey(
            "error.windowSizeConstrained",
            "此应用限制了窗口可调整到的大小。"
        )
        case .fullScreenUnsupported: localizedKey("error.fullScreenUnsupported", "此窗口不支持切换全屏。")
        case .customCommandUnavailable: localizedKey("error.customCommandUnavailable", "找不到自定义窗口命令。")
        case .noDisplay: localizedKey("error.noDisplay", "找不到此窗口所在的显示器。")
        case .noOtherDisplay: localizedKey("error.noOtherDisplay", "没有其他可用显示器。")
        case .noPreviousFrame: localizedKey("error.noPreviousFrame", "此窗口没有可恢复的上一个位置。")
        case .frameReadFailed: localizedKey("error.frameReadFailed", "无法读取当前窗口的位置和大小。")
        case .frameWriteFailed: localizedKey("error.frameWriteFailed", "无法调整当前窗口。")
        }
    }

    private func localizedMessage(for error: WindowModifierDragMonitorStartError) -> String {
        switch error {
        case .eventTapUnavailable, .runLoopSourceUnavailable, .eventLoopUnavailable:
            localizedKey(
                "error.modifierDragMonitorUnavailable",
                "无法启动全局指针监控。请关闭后重新开启修饰键拖移。"
            )
        }
    }

    func localizedKey(_ key: String, _ fallback: String) -> String {
        localization.string(key, defaultValue: fallback)
    }

    func anchorTitle(_ anchor: WindowLayoutAnchor) -> String {
        switch anchor {
        case .topLeft: localizedKey("settings.anchor.topLeft", "左上")
        case .top: localizedKey("settings.anchor.top", "上方")
        case .topRight: localizedKey("settings.anchor.topRight", "右上")
        case .left: localizedKey("settings.anchor.left", "左侧")
        case .center: localizedKey("settings.anchor.center", "居中")
        case .right: localizedKey("settings.anchor.right", "右侧")
        case .bottomLeft: localizedKey("settings.anchor.bottomLeft", "左下")
        case .bottom: localizedKey("settings.anchor.bottom", "下方")
        case .bottomRight: localizedKey("settings.anchor.bottomRight", "右下")
        }
    }

    private var actionDescriptors: [ActionDescriptor] {
        [
            descriptor(.toggleFullScreen, "切换全屏", "切换当前窗口的 macOS 全屏状态。", "arrow.up.left.and.arrow.down.right"),
            descriptor(.leftHalf, "左半屏", "将当前窗口放到左半屏。", "rectangle.lefthalf.inset.filled"),
            descriptor(.rightHalf, "右半屏", "将当前窗口放到右半屏。", "rectangle.righthalf.inset.filled"),
            descriptor(.topHalf, "上半屏", "将当前窗口放到上半屏。", "rectangle.tophalf.inset.filled"),
            descriptor(.bottomHalf, "下半屏", "将当前窗口放到下半屏。", "rectangle.bottomhalf.inset.filled"),
            descriptor(.topLeftQuarter, "左上四分之一", "将当前窗口放到左上角。", "rectangle.split.2x2"),
            descriptor(.topRightQuarter, "右上四分之一", "将当前窗口放到右上角。", "rectangle.split.2x2"),
            descriptor(.bottomLeftQuarter, "左下四分之一", "将当前窗口放到左下角。", "rectangle.split.2x2"),
            descriptor(.bottomRightQuarter, "右下四分之一", "将当前窗口放到右下角。", "rectangle.split.2x2"),
            descriptor(.maximize, "最大化窗口", "填充显示器可用区域。", "rectangle.inset.filled"),
            descriptor(.maximizeHeight, "最大化高度", "保持宽度并填满可用高度。", "arrow.up.and.down"),
            descriptor(.maximizeWidth, "最大化宽度", "保持高度并填满可用宽度。", "arrow.left.and.right"),
            descriptor(.center, "居中窗口", "保持大小并将窗口居中。", "macwindow"),
            descriptor(.reasonableSize, "合理大小", "将窗口设为屏幕的 60%，最大 1025 × 900，并居中。", "rectangle.center.inset.filled"),
            descriptor(.moveToTopEdge, "移到顶部", "保持大小并移到屏幕顶部。", "arrow.up.to.line"),
            descriptor(.moveToBottomEdge, "移到底部", "保持大小并移到屏幕底部。", "arrow.down.to.line"),
            descriptor(.moveToLeftEdge, "移到左侧", "保持大小并移到屏幕左侧。", "arrow.left.to.line"),
            descriptor(.moveToRightEdge, "移到右侧", "保持大小并移到屏幕右侧。", "arrow.right.to.line"),
            descriptor(.firstThird, "左侧三分之一", "填充左侧三分之一。", "rectangle.leadingthird.inset.filled"),
            descriptor(.firstTwoThirds, "左侧三分之二", "填充左侧三分之二。", "rectangle.leadinghalf.inset.filled"),
            descriptor(.centerThird, "中间三分之一", "填充中间三分之一。", "rectangle.center.inset.filled"),
            descriptor(.lastTwoThirds, "右侧三分之二", "填充右侧三分之二。", "rectangle.trailinghalf.inset.filled"),
            descriptor(.lastThird, "右侧三分之一", "填充右侧三分之一。", "rectangle.trailingthird.inset.filled"),
            descriptor(.firstFourth, "第一个四分之一", "填充最左侧四分之一。", "rectangle.split.3x1"),
            descriptor(.secondFourth, "第二个四分之一", "填充第二个四分之一。", "rectangle.split.3x1"),
            descriptor(.thirdFourth, "第三个四分之一", "填充第三个四分之一。", "rectangle.split.3x1"),
            descriptor(.lastFourth, "最后一个四分之一", "填充最右侧四分之一。", "rectangle.split.3x1"),
            descriptor(.topLeftSixth, "左上六分之一", "填充左上六分之一。", "rectangle.split.3x3"),
            descriptor(.topCenterSixth, "中上六分之一", "填充中上六分之一。", "rectangle.split.3x3"),
            descriptor(.topRightSixth, "右上六分之一", "填充右上六分之一。", "rectangle.split.3x3"),
            descriptor(.bottomLeftSixth, "左下六分之一", "填充左下六分之一。", "rectangle.split.3x3"),
            descriptor(.bottomCenterSixth, "中下六分之一", "填充中下六分之一。", "rectangle.split.3x3"),
            descriptor(.bottomRightSixth, "右下六分之一", "填充右下六分之一。", "rectangle.split.3x3"),
            descriptor(.increaseWidth, "增加窗口宽度", "将当前窗口宽度增加 50 点。", "arrow.left.and.line.vertical.and.arrow.right"),
            descriptor(.decreaseWidth, "减少窗口宽度", "将当前窗口宽度减少 50 点。", "arrow.right.and.line.vertical.and.arrow.left"),
            descriptor(.increaseHeight, "增加窗口高度", "将当前窗口高度增加 50 点。", "arrow.up.and.line.horizontal.and.arrow.down"),
            descriptor(.decreaseHeight, "减少窗口高度", "将当前窗口高度减少 50 点。", "arrow.down.and.line.horizontal.and.arrow.up"),
            descriptor(.moveToNextDisplay, "移到下一台显示器", "保留相对位置和大小并移到下一台显示器。", "arrow.right.square"),
            descriptor(.moveToPreviousDisplay, "移到上一台显示器", "保留相对位置和大小并移到上一台显示器。", "arrow.left.square"),
            descriptor(.restorePreviousFrame, "恢复上一个窗口位置", "恢复最近一次保存的位置和大小。", "arrow.uturn.backward.square")
        ]
    }

    private func descriptor(
        _ operation: WindowLayoutOperation,
        _ title: String,
        _ description: String,
        _ systemImage: String
    ) -> ActionDescriptor {
        ActionDescriptor(operation: operation, title: title, description: description, systemImage: systemImage)
    }
}

@MainActor
private final class WindowLayoutsApplicationTarget {
    var targetProvider: (() -> PluginFocusedWindowTarget?)?

    func target() -> PluginFocusedWindowTarget? {
        if let target = targetProvider?(),
           !target.application.isTerminated,
           (target.application.processIdentifier != ProcessInfo.processInfo.processIdentifier
            || target.preferredWindowNumber != nil) {
            return target
        }
        guard let application = NSWorkspace.shared.frontmostApplication,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !application.isTerminated
        else {
            return nil
        }
        return PluginFocusedWindowTarget(application: application)
    }
}

@MainActor
private enum WindowLayoutsAccessibilityCheck {
    private static let trustedCheckOptionPromptKey = "AXTrustedCheckOptionPrompt"

    static func requestTrust(prompt: Bool) -> Bool {
        guard prompt else { return AXIsProcessTrusted() }
        return AXIsProcessTrustedWithOptions(
            [trustedCheckOptionPromptKey: true] as CFDictionary
        )
    }
}
