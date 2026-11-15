import CoreGraphics
import Foundation
import MacToolsPluginKit

extension DisplayBrightnessPlugin: PluginVoiceQueryProviding, PluginVoiceParameterizedActionProviding, PluginActionExposureProviding {
    func exposurePolicy(for reference: ActionReference, on surface: ActionExposureSurface) -> ActionExposurePolicy {
        // Shortcut increments use cursor/user-configured targets. Voice always resolves its explicit display first.
        if surface.rawValue == "voice-control", Self.shortcutDirection(for: reference.key.actionID) != nil {
            return .excluded
        }
        return .automatic
    }

    var voiceParameterizedActionIDs: Set<String> {
        [Constants.setBrightnessActionID]
    }

    var voiceQueries: [PluginVoiceQuery] {
        [
            .init(
                id: "display-state",
                title: metadata.title,
                description: "Discover connected displays with fresh brightness observations, target generation and control method. Read again after a write to verify it."
            )
        ]
    }

    var voiceSetBrightnessDefinition: ActionDefinition {
        let actionKey = ActionKey(providerID: metadata.id, actionID: Constants.setBrightnessActionID)
        let title = localization.string("action.set.title", defaultValue: "设置显示器亮度")
        let description = localization.string("action.set.description", defaultValue: "将指定显示器调节到目标百分比")
        let displayIDParam = ActionParameterDefinition(id: "display-id", title: "display-id", kind: .string, portability: .localOnly)
        let generationParam = ActionParameterDefinition(id: "generation", title: "generation", kind: .string, portability: .localOnly)
        let percentParam = ActionParameterDefinition(id: "percent", title: "percent", kind: .double)
        return .init(
            key: actionKey,
            title: title,
            description: description,
            keywords: ["brightness", "display", "percent"],
            systemImage: "sun.max",
            parameters: [displayIDParam, generationParam, percentParam],
            capabilities: [.foregroundInteractive, .background, .cancellable]
        )
    }

    func voiceBrightnessWriteResult(
        display: DisplayInfo,
        generation: String,
        requestedPercent: Double
    ) async -> ActionExecutionResult {
        @MainActor func targetStillMatches() -> Bool {
            let matchesGeneration = generation == brightnessGeneration
            let matchesCachedDisplay = voiceTargetDisplays[display.id] == display
            let matchesSnapshot = controller.snapshot().displays.contains { $0.display == display }
            return matchesGeneration && matchesCachedDisplay && matchesSnapshot
        }

        guard targetStillMatches() else {
            return .failed(message: PluginKitLocalization.actionUnavailable)
        }

        var observation = await controller.observeBrightness(for: display.id)
        for delay in [150, 300] {
            guard !Task.isCancelled else { return .cancelled }
            if observation?.backend == .gamma || observation?.backend == .shade {
                break
            }
            if let observation,
               observation.isHardwareReadback,
               let value = observation.value,
               abs(value * 100 - requestedPercent) <= 1 {
                break
            }
            do {
                try await Task.sleep(for: .milliseconds(delay))
            } catch {
                return .cancelled
            }
            guard targetStillMatches() else {
                return .failed(message: PluginKitLocalization.actionUnavailable)
            }
            observation = await controller.observeBrightness(for: display.id)
        }

        guard targetStillMatches() else {
            return .failed(message: PluginKitLocalization.actionUnavailable)
        }
        guard !Task.isCancelled else { return .cancelled }

        if let observation, observation.isHardwareReadback, let value = observation.value {
            if abs(value * 100 - requestedPercent) <= 1 {
                let verifiedMessage = localization.format("voice.verified", defaultValue: "亮度已验证：%.0f%%", value * 100)
                return .succeeded(message: verifiedMessage)
            }
            let mismatchMessage = localization.format("voice.mismatch", defaultValue: "请求 %.0f%%，硬件读回 %.0f%%。", requestedPercent, value * 100)
            return .failed(message: mismatchMessage)
        }

        let software = observation?.backend == .gamma || observation?.backend == .shade
        let message = software
            ? localization.string("voice.software", defaultValue: "已调整软件调光，未验证硬件亮度。")
            : localization.string("voice.unverified", defaultValue: "亮度设置已发送，但未能验证硬件读数。")
        return .succeeded(message: message)
    }

    func voiceBrightnessTarget(_ reference: ActionReference) -> (DisplayInfo, Double)? {
        guard case let .string(generation)? = reference.parameters["generation"],
              generation == brightnessGeneration,
              case let .string(id)? = reference.parameters["display-id"],
              let rawID = UInt32(id),
              String(rawID) == id,
              case let .double(percent)? = reference.parameters["percent"],
              percent.isFinite,
              (0 ... 100).contains(percent),
              let display = controller.snapshot().displays.first(where: { $0.id == rawID })?.display,
              voiceTargetDisplays[rawID] == display else {
            return nil
        }

        if let concrete = controller as? DisplayBrightnessController,
           !concrete.isDisplayConnected(display) {
            return nil
        }
        return (display, percent)
    }

    func readVoiceQuery(id: String) async throws -> String {
        guard id == "display-state" else {
            throw VoiceBrightnessError.unavailable
        }

        let generation = brightnessGeneration
        let displays = controller.snapshot().displays
        var values: [VoiceBrightnessDisplay] = []

        for entry in displays {
            try Task.checkCancellation()
            let observation = await controller.observeBrightness(for: entry.id)
            let isHardwareVerified = observation?.isHardwareReadback == true
            let displayValue = VoiceBrightnessDisplay(
                displayID: String(entry.id),
                name: entry.display.name,
                isBuiltIn: entry.display.isBuiltin,
                isMain: entry.display.isMain,
                observedPercent: observation?.value.map { $0 * 100 },
                controlMethod: observation?.backend.rawValue,
                pending: observation?.isPendingWrite ?? false,
                hardwareVerified: isHardwareVerified
            )
            values.append(displayValue)
        }

        let currentDisplays = controller.snapshot().displays.map(\.display)
        let originalDisplays = displays.map(\.display)
        guard generation == brightnessGeneration, currentDisplays == originalDisplays else {
            throw VoiceBrightnessError.unavailable
        }

        voiceTargetDisplays = Dictionary(uniqueKeysWithValues: displays.map { ($0.id, $0.display) })
        let state = VoiceBrightnessState(generation: generation, displays: values)
        let encoded = try JSONEncoder().encode(state)
        return String(decoding: encoded, as: UTF8.self)
    }
}

private enum VoiceBrightnessError: Error {
    case unavailable
}

private struct VoiceBrightnessState: Encodable {
    let generation: String
    let displays: [VoiceBrightnessDisplay]
}

private struct VoiceBrightnessDisplay: Encodable {
    let displayID: String
    let name: String
    let isBuiltIn: Bool
    let isMain: Bool
    let observedPercent: Double?
    let controlMethod: String?
    let pending: Bool
    let hardwareVerified: Bool
}
