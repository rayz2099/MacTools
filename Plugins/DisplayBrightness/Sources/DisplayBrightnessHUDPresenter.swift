import AppKit
import CoreGraphics
import SwiftUI

/// Presents a transient non-activating brightness OSD pill for shortcut adjustments.
@MainActor
protocol DisplayBrightnessHUDPresenting: AnyObject {
    func show(brightness: Double, displayID: CGDirectDisplayID, displayName: String?)
    func dismissAll()
}

/// Manages floating non-activating OSD panels anchored at the bottom-center of adjusted displays.
@MainActor
final class DisplayBrightnessHUDPresenter: DisplayBrightnessHUDPresenting {
    private struct HUDEntry {
        let panel: DisplayBrightnessHUDPanel
        let visualEffectView: NSVisualEffectView
        let hostingView: NSHostingView<DisplayBrightnessHUDView>
        var generation: UInt64
        var hideTask: Task<Void, Never>?
    }

    private let hideDelay: TimeInterval
    private let screenProvider: (CGDirectDisplayID) -> NSScreen?
    private var entries: [CGDirectDisplayID: HUDEntry] = [:]

    init(
        hideDelay: TimeInterval = 1.2,
        screenProvider: ((CGDirectDisplayID) -> NSScreen?)? = nil
    ) {
        self.hideDelay = hideDelay
        self.screenProvider = screenProvider ?? Self.defaultScreenProvider
    }

    func show(brightness: Double, displayID: CGDirectDisplayID, displayName: String?) {
        guard let screen = screenProvider(displayID) else {
            return
        }

        let clampedBrightness = min(max(brightness, 0), 1)
        let showDisplayName = NSScreen.screens.count > 1 && displayName?.isEmpty == false
        let hudView = DisplayBrightnessHUDView(
            brightness: clampedBrightness,
            displayName: showDisplayName ? displayName : nil
        )

        var entry = entries[displayID] ?? makeEntry(rootView: hudView)
        entry.hideTask?.cancel()
        entry.generation &+= 1
        entry.hostingView.rootView = hudView

        let size = Self.panelSize(showsDisplayName: showDisplayName)
        let frame = Self.panelFrame(panelSize: size, visibleFrame: screen.visibleFrame)
        entry.visualEffectView.frame = CGRect(origin: .zero, size: size)
        entry.hostingView.frame = CGRect(origin: .zero, size: size)

        let panel = entry.panel
        panel.alphaValue = 1
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()

        let currentGeneration = entry.generation
        let delaySeconds = hideDelay
        entry.hideTask = Task { @MainActor [weak self] in
            let nanoseconds = UInt64(max(0, delaySeconds) * 1_000_000_000)
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            self?.fadeOut(displayID: displayID, generation: currentGeneration)
        }

        entries[displayID] = entry
    }

    func dismissAll() {
        for entry in entries.values {
            entry.hideTask?.cancel()
            entry.panel.orderOut(nil)
        }
        entries.removeAll()
    }

    static func panelSize(showsDisplayName: Bool) -> CGSize {
        let height: CGFloat = showsDisplayName ? 54 : 42
        return CGSize(width: 224, height: height)
    }

    static func panelFrame(panelSize: CGSize, visibleFrame: CGRect) -> CGRect {
        let originX = visibleFrame.midX - panelSize.width / 2
        let originY = visibleFrame.minY + 56
        return CGRect(origin: CGPoint(x: originX, y: originY), size: panelSize)
    }

    private func fadeOut(displayID: CGDirectDisplayID, generation: UInt64) {
        guard let entry = entries[displayID], entry.generation == generation else {
            return
        }

        let panel = entry.panel
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      let current = self.entries[displayID],
                      current.generation == generation else {
                    return
                }
                current.panel.orderOut(nil)
                self.entries.removeValue(forKey: displayID)
            }
        }
    }

    private func makeEntry(rootView: DisplayBrightnessHUDView) -> HUDEntry {
        let initialSize = Self.panelSize(showsDisplayName: rootView.displayName != nil)
        let panel = DisplayBrightnessHUDPanel(
            contentRect: CGRect(origin: .zero, size: initialSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.identifier = NSUserInterfaceItemIdentifier("DisplayBrightnessHUDPanel")
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .transient,
            .ignoresCycle,
        ]

        let visualEffectView = NSVisualEffectView(frame: CGRect(origin: .zero, size: initialSize))
        visualEffectView.material = .hudWindow
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.state = .active
        visualEffectView.wantsLayer = true
        visualEffectView.layer?.cornerRadius = 18
        visualEffectView.layer?.masksToBounds = true

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = CGRect(origin: .zero, size: initialSize)
        visualEffectView.addSubview(hostingView)
        panel.contentView = visualEffectView

        return HUDEntry(
            panel: panel,
            visualEffectView: visualEffectView,
            hostingView: hostingView,
            generation: 0,
            hideTask: nil
        )
    }

    private static func defaultScreenProvider(displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { screen in
            DisplayBrightnessPlugin.displayID(for: screen) == displayID
        }
    }
}

/// Keeps the brightness OSD passive so active apps retain keyboard focus during shortcut holds.
private final class DisplayBrightnessHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct DisplayBrightnessHUDView: View {
    let brightness: Double
    let displayName: String?

    private var percent: Int {
        Int((brightness * 100).rounded())
    }

    private var iconName: String {
        brightness <= 0.35 ? "sun.min.fill" : "sun.max.fill"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let displayName {
                Text(displayName)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 16)

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.18))
                        Capsule()
                            .fill(Color.primary)
                            .frame(width: max(4, proxy.size.width * brightness))
                    }
                }
                .frame(height: 5)

                Text("\(percent)%")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, alignment: .trailing)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        )
    }
}
