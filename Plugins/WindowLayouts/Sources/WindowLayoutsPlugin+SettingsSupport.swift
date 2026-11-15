import Carbon
import Foundation
import MacToolsPluginKit
import SwiftUI

extension WindowLayoutsPlugin {
    /// Exposes the modal overlay toggle binding at the top of WindowLayouts settings so it stays
    /// decoupled from bulk action-shortcut presets.
    var overlayShortcutSection: PluginSettingsSection {
        PluginSettingsSection.shortcutGroup(
            OverlayShortcutGroup.id,
            title: localizedKey("settings.overlay.sectionTitle", "快速布局面板"),
            systemImage: "command",
            footer: localizedKey(
                "settings.overlay.description",
                "按下快捷键在聚焦窗口居中呼出单键布局浮层，随后按单键执行半屏、跨屏、贴边或居中。"
            )
        )
    }

    var shortcutPresetSection: PluginSettingsSection {
        PluginSettingsSection(
            id: "shortcut-presets",
            title: localizedKey("settings.preset.sectionTitle", "快捷键预设"),
            systemImage: "keyboard"
        ) { [weak self] _ in
            if let self {
                WindowShortcutPresetSettingsView(plugin: self)
            }
        }
    }

    var customCommandOverviewSection: PluginSettingsSection {
        PluginSettingsSection(
            id: "custom-commands",
            title: localizedKey("settings.custom.title", "自定义布局"),
            systemImage: "macwindow.on.rectangle",
            footer: customCommandDeletionError ?? localizedKey(
                "settings.custom.description",
                "可组合相对或固定大小、九点定位和偏移，并作为快捷键或 Run Link 使用。"
            ),
            rows: [
                PluginSettingsRow(
                    id: SettingsID.addCustom,
                    title: localizedKey("settings.custom.add.title", "创建自定义布局"),
                    control: .action(
                        title: localizedKey("settings.custom.add.button", "创建"),
                        role: .normal
                    )
                )
            ]
        )
    }

    func customCommandSection(_ command: WindowCustomCommand) -> PluginSettingsSection {
        let prefix = "custom.\(command.id.uuidString.lowercased())"
        return PluginSettingsSection(
            id: prefix,
            title: command.name,
            systemImage: "macwindow",
            presentation: .edgeToEdge
        ) { [weak self] _ in
            if let self {
                WindowCustomCommandSettingsView(plugin: self, command: command)
            }
        }
        .headerAccessory { [weak self] _ in
            if let self {
                WindowCustomCommandHeaderActions(
                    commandID: command.id,
                    duplicateTitle: localizedKey(
                        "settings.custom.duplicate",
                        "复制命令"
                    ),
                    deleteTitle: localizedKey(
                        "settings.custom.delete",
                        "删除命令"
                    ),
                    onDuplicate: { self.duplicateCustomCommand(command.id) },
                    onDelete: { self.deleteCustomCommand(command.id) }
                )
            }
        }
    }

    func customCommand(id: UUID) -> WindowCustomCommand? {
        store.customCommand(id: id)
    }

    @discardableResult
    func updateCustomCommand(_ command: WindowCustomCommand) -> Bool {
        var normalized = command
        if normalized.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            normalized.name = localizedKey(
                "settings.custom.defaultName",
                "自定义布局"
            )
        }
        return store.updateCustomCommand(normalized)
    }

    var customCommandPreviewGap: CGFloat { CGFloat(store.gap) }

    func duplicateCustomCommand(_ id: UUID) {
        _ = store.duplicateCustomCommand(
            id: id,
            copySuffix: localizedKey("settings.custom.copySuffix", "副本")
        )
    }

    @discardableResult
    func deleteCustomCommand(_ id: UUID) -> Bool {
        guard let command = store.customCommand(id: id) else { return false }

        guard let performActionShortcutReplacementTransaction else {
            publishCustomCommandDeletionError(localizedKey(
                "settings.custom.delete.shortcutUnavailable",
                "删除前无法读取此布局的快捷键。"
            ))
            return false
        }

        let error = performActionShortcutReplacementTransaction(
            [command.actionID],
            [:]
        ) {
            guard self.store.removeCustomCommand(id: id) else {
                return self.localizedKey(
                    "settings.custom.delete.failed",
                    "无法删除自定义布局；其快捷键已恢复。"
                )
            }
            return nil
        }
        guard error == nil else {
            publishCustomCommandDeletionError(error)
            return false
        }

        publishCustomCommandDeletionError(nil)
        return true
    }

    func customCommandShortcutBinding(for id: UUID) -> ShortcutBinding? {
        guard let command = store.customCommand(id: id) else { return nil }
        if let binding = currentActionShortcutBindings?([command.actionID])[command.actionID]?.first {
            return binding
        }
        guard let preview = previewActionShortcutPreset?([command.actionID], [:]) else {
            return nil
        }
        return preview.items.first(where: { $0.actionID == command.actionID })?
            .currentBinding
    }

    func shortcutPresetCurrentBindings(for actionID: String) -> [ShortcutBinding] {
        if let bindings = currentActionShortcutBindings?([actionID])[actionID] {
            return bindings
        }
        guard let preview = previewActionShortcutPreset?([actionID], [:]),
              let currentBinding = preview.items.first(where: { $0.actionID == actionID })?
                .currentBinding else { return [] }
        return [currentBinding]
    }

    func recordCustomCommandShortcut(
        _ binding: ShortcutBinding,
        for id: UUID
    ) -> PluginShortcutRecordingResult {
        guard let command = store.customCommand(id: id),
              let applyActionShortcutPreset
        else {
            return .rejected(localizedKey(
                "settings.preset.unavailable",
                "当前无法应用快捷键预设。"
            ))
        }
        return .from(errorMessage: applyActionShortcutPreset(
            [command.actionID],
            [command.actionID: binding]
        ))
    }

    func clearCustomCommandShortcut(for id: UUID) -> PluginShortcutRecordingResult {
        guard let command = store.customCommand(id: id),
              let applyActionShortcutPreset
        else {
            return .rejected(localizedKey(
                "settings.preset.unavailable",
                "当前无法应用快捷键预设。"
            ))
        }
        return .from(errorMessage: applyActionShortcutPreset([command.actionID], [:]))
    }

    func updateCustomNumber(controlID: String, value: Double) {
        guard let (id, field) = parsedEntityControl(controlID, prefix: "custom"),
              var command = store.customCommand(id: id)
        else { return }
        switch field {
        case "width-value": command.width = dimensionValue(command.width, value: value)
        case "height-value": command.height = dimensionValue(command.height, value: value)
        case "offset-x": command.offsetX = value
        case "offset-y": command.offsetY = value
        default: return
        }
        _ = store.updateCustomCommand(command)
    }

    func updateBoolean(controlID: String, value: Bool) {
        if let (id, field) = parsedEntityControl(controlID, prefix: "custom"),
           field == "external", var command = store.customCommand(id: id) {
            command.allowExternalInvocation = value
            _ = store.updateCustomCommand(command)
        }
    }

    func updateCustomSelection(controlID: String, optionID: String) {
        guard let (id, field) = parsedEntityControl(controlID, prefix: "custom"),
              var command = store.customCommand(id: id)
        else { return }
        switch field {
        case "width-mode": command.width = dimensionForMode(optionID, existing: command.width)
        case "height-mode": command.height = dimensionForMode(optionID, existing: command.height)
        case "anchor":
            guard let anchor = WindowLayoutAnchor(rawValue: optionID) else { return }
            command.anchor = anchor
        default: return
        }
        _ = store.updateCustomCommand(command)
    }

    func updateText(controlID: String, value: String) {
        if let (id, field) = parsedEntityControl(controlID, prefix: "custom"),
           field == "name", var command = store.customCommand(id: id) {
            command.name = value
            _ = store.updateCustomCommand(command)
        }
    }

    func handleInvoke(_ controlID: String) {
        switch controlID {
        case SettingsID.reset:
            modifierDragError = nil
            modifierDragMonitorStartFailed = false
            store.reset()
            applyModifierDragConfiguration()
        case SettingsID.addCustom:
            _ = store.addCustomCommand(
                name: localizedKey("settings.custom.defaultName", "自定义布局")
            )
        default:
            if let (id, field) = parsedEntityControl(controlID, prefix: "custom") {
                if field == "duplicate" {
                    _ = store.duplicateCustomCommand(
                        id: id,
                        copySuffix: localizedKey("settings.custom.copySuffix", "副本")
                    )
                }
                if field == "delete" { _ = deleteCustomCommand(id) }
            }
        }
    }

    private func parsedEntityControl(_ controlID: String, prefix: String) -> (UUID, String)? {
        guard controlID.hasPrefix("\(prefix)."), let parts = splitControlID(controlID),
              let id = UUID(uuidString: parts.id) else { return nil }
        return (id, parts.field)
    }

    private func splitControlID(_ controlID: String) -> (id: String, field: String)? {
        let parts = controlID.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        return (String(parts[1]), String(parts[2]))
    }

    private func dimensionForMode(
        _ mode: String,
        existing: WindowLayoutDimension
    ) -> WindowLayoutDimension {
        switch mode {
        case "current": .current
        case "points":
            if case let .points(value) = existing { .points(value) } else { .points(800) }
        default:
            if case let .fraction(value) = existing { .fraction(value) } else { .fraction(0.6) }
        }
    }

    private func dimensionValue(
        _ dimension: WindowLayoutDimension,
        value: Double
    ) -> WindowLayoutDimension {
        switch dimension {
        case .points: .points(value)
        case .fraction: .fraction(value / 100)
        case .current: .current
        }
    }

    @discardableResult
    func applyShortcutPreset(_ preset: WindowShortcutPreset) -> String? {
        applyShortcutPreset(
            preset,
            bindingsByActionID: shortcutPresetBindings(for: preset)
        )
    }

    @discardableResult
    func applyShortcutPreset(
        _ preset: WindowShortcutPreset,
        bindingsByActionID: [String: ShortcutBinding]
    ) -> String? {
        guard let applyActionShortcutPreset else {
            return localizedKey(
                "settings.preset.unavailable",
                "当前无法应用快捷键预设。"
            )
        }
        if let error = applyActionShortcutPreset(
            shortcutPresetActionIDs,
            bindingsByActionID
        ) {
            return error
        }
        store.setShortcutPreset(preset)
        return nil
    }

    func shortcutPresetPreview(
        for preset: WindowShortcutPreset
    ) -> PluginActionShortcutPresetPreview? {
        shortcutPresetPreview(
            bindingsByActionID: shortcutPresetBindings(for: preset)
        )
    }

    func shortcutPresetPreview(
        bindingsByActionID: [String: ShortcutBinding]
    ) -> PluginActionShortcutPresetPreview? {
        previewActionShortcutPreset?(
            shortcutPresetActionIDs,
            bindingsByActionID
        )
    }

    var currentShortcutPreset: WindowShortcutPreset? {
        WindowShortcutPreset.allCases.first { preset in
            guard let preview = shortcutPresetPreview(for: preset) else { return false }
            return preview.errorMessage == nil && !preview.hasChanges
        }
    }

    var currentShortcutPresetTitle: String {
        currentShortcutPreset.map(shortcutPresetTitle) ?? localizedKey(
            "settings.preset.custom",
            "自定义"
        )
    }

    var initialShortcutPreset: WindowShortcutPreset {
        currentShortcutPreset ?? store.shortcutPreset
    }

    func shortcutPresetTitle(_ preset: WindowShortcutPreset) -> String {
        switch preset {
        case .none:
            localizedKey("settings.preset.none", "无")
        case .controlOption:
            localizedKey("settings.preset.controlOption", "Control–Option (⌃⌥)")
        case .optionCommand:
            localizedKey("settings.preset.optionCommand", "Option–Command (⌥⌘)")
        case .controlOptionCommand:
            localizedKey(
                "settings.preset.controlOptionCommand",
                "Control–Option–Command (⌃⌥⌘)"
            )
        }
    }

    func shortcutPresetActionTitle(_ actionID: String) -> String {
        switch actionID {
        case RetiredActionID.nextDesktop:
            return localizedKey(
                "settings.preset.retiredNextDesktop",
                "已移除：移到下一个桌面"
            )
        case RetiredActionID.previousDesktop:
            return localizedKey(
                "settings.preset.retiredPreviousDesktop",
                "已移除：移到上一个桌面"
            )
        default:
            return actionDefinitions.first(where: {
                $0.key.actionID == actionID
            })?.title ?? actionID
        }
    }

    func shortcutBindingTitle(_ binding: ShortcutBinding?) -> String {
        guard let binding else {
            return localizedKey("settings.preset.unassigned", "未分配")
        }
        return ShortcutFormatter.displayString(for: binding)
    }

    func orderedShortcutPresetPreviewItems(
        _ preview: PluginActionShortcutPresetPreview
    ) -> [PluginActionShortcutPresetPreviewItem] {
        let itemsByActionID = Dictionary(
            uniqueKeysWithValues: preview.items.map { ($0.actionID, $0) }
        )
        let standardItems = shortcutPresetActionIDOrder.compactMap {
            itemsByActionID[$0]
        }
        let retiredItems = preview.items
            .filter { RetiredActionID.all.contains($0.actionID) && $0.changesBinding }
            .sorted { $0.actionID < $1.actionID }
        return standardItems + retiredItems
    }

    private var shortcutPresetActionIDOrder: [String] {
        [
            WindowLayoutOperation.leftHalf.rawValue,
            WindowLayoutOperation.rightHalf.rawValue,
            WindowLayoutOperation.topHalf.rawValue,
            WindowLayoutOperation.bottomHalf.rawValue,
            WindowLayoutOperation.maximize.rawValue,
            WindowLayoutOperation.center.rawValue,
        ]
    }

    private var shortcutPresetActionIDs: Set<String> {
        Set(shortcutPresetActionIDOrder).union(RetiredActionID.all)
    }

    func shortcutPresetBindings(
        for preset: WindowShortcutPreset
    ) -> [String: ShortcutBinding] {
        guard preset != .none else { return [:] }
        let modifiers: ShortcutModifiers
        let maximizeKeyCode: UInt16
        switch preset {
        case .none:
            return [:]
        case .controlOption:
            modifiers = [.control, .option]
            maximizeKeyCode = UInt16(kVK_Return)
        case .optionCommand:
            modifiers = [.option, .command]
            maximizeKeyCode = UInt16(kVK_ANSI_F)
        case .controlOptionCommand:
            modifiers = [.control, .option, .command]
            maximizeKeyCode = UInt16(kVK_Return)
        }
        return [
            WindowLayoutOperation.leftHalf.rawValue:
                ShortcutBinding(keyCode: UInt16(kVK_LeftArrow), modifiers: modifiers),
            WindowLayoutOperation.rightHalf.rawValue:
                ShortcutBinding(keyCode: UInt16(kVK_RightArrow), modifiers: modifiers),
            WindowLayoutOperation.topHalf.rawValue:
                ShortcutBinding(keyCode: UInt16(kVK_UpArrow), modifiers: modifiers),
            WindowLayoutOperation.bottomHalf.rawValue:
                ShortcutBinding(keyCode: UInt16(kVK_DownArrow), modifiers: modifiers),
            WindowLayoutOperation.maximize.rawValue:
                ShortcutBinding(keyCode: maximizeKeyCode, modifiers: modifiers),
            WindowLayoutOperation.center.rawValue:
                ShortcutBinding(keyCode: UInt16(kVK_ANSI_C), modifiers: modifiers),
        ]
    }
}
