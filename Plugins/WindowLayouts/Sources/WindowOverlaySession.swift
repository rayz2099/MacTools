import AppKit
import Carbon
import CoreGraphics
import MacToolsPluginKit
import OSLog
import SwiftUI

enum WindowOverlayCommand: Equatable, Sendable {
    case operation(WindowLayoutOperation)
    case traverseHalf(WindowOverlayHorizontalDirection)
    case dismiss
}

enum WindowOverlayKeyMap {
    private enum KeyCode {
        static let escape = UInt16(kVK_Escape)
        static let returnKey = UInt16(kVK_Return)
        static let space = UInt16(kVK_Space)
        static let tab = UInt16(kVK_Tab)
        static let grave = UInt16(kVK_ANSI_Grave)
        static let left = UInt16(kVK_LeftArrow)
        static let right = UInt16(kVK_RightArrow)
        static let down = UInt16(kVK_DownArrow)
        static let up = UInt16(kVK_UpArrow)
        static let h = UInt16(kVK_ANSI_H)
        static let j = UInt16(kVK_ANSI_J)
        static let k = UInt16(kVK_ANSI_K)
        static let l = UInt16(kVK_ANSI_L)
        static let one = UInt16(kVK_ANSI_1)
        static let two = UInt16(kVK_ANSI_2)
    }

    /// Resolves a key press during the modal overlay session into a layout or dismiss command.
    static func command(
        forKeyCode keyCode: UInt16,
        modifiers: ShortcutModifiers,
        overlayBinding: ShortcutBinding? = nil
    ) -> WindowOverlayCommand? {
        if let overlayBinding,
           overlayBinding.keyCode == keyCode,
           overlayBinding.modifiers == modifiers {
            return .dismiss
        }
        if keyCode == KeyCode.escape {
            return .dismiss
        }
        if modifiers.contains(.command) {
            return commandModifiedAction(forKeyCode: keyCode)
        }
        if modifiers == [.shift] {
            return keyCode == KeyCode.tab ? .operation(.moveToPreviousDisplay) : nil
        }
        guard modifiers.isEmpty else {
            return nil
        }
        return bareKeyAction(forKeyCode: keyCode)
    }

    private static func commandModifiedAction(forKeyCode keyCode: UInt16) -> WindowOverlayCommand? {
        switch keyCode {
        case KeyCode.left, KeyCode.h:
            .operation(.moveToLeftEdge)
        case KeyCode.right, KeyCode.l:
            .operation(.moveToRightEdge)
        case KeyCode.up, KeyCode.k:
            .operation(.moveToTopEdge)
        case KeyCode.down, KeyCode.j:
            .operation(.moveToBottomEdge)
        default:
            nil
        }
    }

    private static func bareKeyAction(forKeyCode keyCode: UInt16) -> WindowOverlayCommand? {
        switch keyCode {
        case KeyCode.returnKey:
            .operation(.center)
        case KeyCode.space:
            .operation(.maximize)
        case KeyCode.grave:
            .operation(.restorePreviousFrame)
        case KeyCode.tab:
            .operation(.moveToNextDisplay)
        case KeyCode.h:
            .traverseHalf(.left)
        case KeyCode.l:
            .traverseHalf(.right)
        case KeyCode.left:
            .operation(.leftHalf)
        case KeyCode.right:
            .operation(.rightHalf)
        case KeyCode.k, KeyCode.up:
            .operation(.topHalf)
        case KeyCode.j, KeyCode.down:
            .operation(.bottomHalf)
        case KeyCode.one:
            .operation(.firstTwoThirds)
        case KeyCode.two:
            .operation(.lastThird)
        default:
            nil
        }
    }

    static func shortcutModifiers(from flags: CGEventFlags) -> ShortcutModifiers {
        var mods: ShortcutModifiers = []
        if flags.contains(.maskCommand) {
            mods.insert(.command)
        }
        if flags.contains(.maskShift) {
            mods.insert(.shift)
        }
        if flags.contains(.maskAlternate) {
            mods.insert(.option)
        }
        if flags.contains(.maskControl) {
            mods.insert(.control)
        }
        return mods
    }
}

private enum WindowOverlayShortcutFormatter {
    static func badge(for binding: ShortcutBinding?) -> String {
        guard let binding else {
            return "Esc"
        }
        return ShortcutFormatter.displayString(for: binding)
    }
}

private struct WindowOverlayHint: Identifiable {
    let keys: String
    let label: String

    var id: String { keys + "-" + label }
}

private struct WindowOverlayKeycap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(.primary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
            )
    }
}

private struct WindowOverlayView: View {
    let windowTitle: String
    let dismissBadge: String
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private static let hints: [WindowOverlayHint] = [
        WindowOverlayHint(keys: "← →", label: "左 / 右半屏"),
        WindowOverlayHint(keys: "H L", label: "跨屏左 / 右半屏"),
        WindowOverlayHint(keys: "K J", label: "上 / 下半屏"),
        WindowOverlayHint(keys: "1 2", label: "左 2/3 · 右 1/3"),
        WindowOverlayHint(keys: "⌘HJKL", label: "贴靠屏幕边缘"),
        WindowOverlayHint(keys: "Space", label: "最大化"),
        WindowOverlayHint(keys: "Return", label: "居中"),
        WindowOverlayHint(keys: "`", label: "恢复原尺寸"),
        WindowOverlayHint(keys: "Tab", label: "下一屏 (⇧ 上一屏)"),
        WindowOverlayHint(keys: "Esc", label: "退出面板"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.3.group")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("窗口布局")
                        .font(.system(size: 12, weight: .semibold))
                    if !windowTitle.isEmpty {
                        Text(windowTitle)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 8)
                WindowOverlayKeycap(text: dismissBadge)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Self.hints) { hint in
                    HStack(spacing: 8) {
                        WindowOverlayKeycap(text: hint.keys)
                        Spacer(minLength: 4)
                        Text(hint.label)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 272)
        .background(backgroundStyle)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
    }

    private var backgroundStyle: AnyShapeStyle {
        if reduceTransparency {
            return AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
        }
        return AnyShapeStyle(.ultraThinMaterial)
    }
}

private final class OverlayFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class WindowOverlayPanelController {
    private let panel: OverlayFloatingPanel

    init() {
        let contentRect = NSRect(x: 0, y: 0, width: 272, height: 280)
        let style: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]
        let createdPanel = OverlayFloatingPanel(
            contentRect: contentRect,
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        createdPanel.level = .popUpMenu
        createdPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        createdPanel.isFloatingPanel = true
        createdPanel.hidesOnDeactivate = false
        createdPanel.ignoresMouseEvents = true
        createdPanel.isOpaque = false
        createdPanel.backgroundColor = .clear
        createdPanel.hasShadow = true
        self.panel = createdPanel
    }

    func show(on target: WindowOverlayTargetSnapshot, overlayBinding: ShortcutBinding?) {
        let badge = WindowOverlayShortcutFormatter.badge(for: overlayBinding)
        let rootView = WindowOverlayView(windowTitle: target.title, dismissBadge: badge)
        let hostingView = NSHostingView(rootView: rootView)
        let size = hostingView.fittingSize
        panel.contentView = hostingView
        panel.setContentSize(size)

        let targetFrame = placedPanelFrame(for: target.frame, panelSize: size)
        panel.setFrame(targetFrame, display: true)
        panel.orderFrontRegardless()
    }

    func dismiss() {
        panel.orderOut(nil)
    }

    private func placedPanelFrame(for cgWindowFrame: CGRect, panelSize: CGSize) -> CGRect {
        let screens = NSScreen.screens
        let appKitRect: CGRect
        if let anchorY = WindowCoordinateSpace.anchorMaximumY(in: screens) {
            appKitRect = WindowCoordinateSpace.appKitRect(cgWindowFrame, anchorMaximumY: anchorY)
        } else {
            appKitRect = cgWindowFrame
        }

        let originX = appKitRect.midX - panelSize.width / 2
        let originY = appKitRect.midY - panelSize.height / 2
        var desired = CGRect(origin: CGPoint(x: originX, y: originY), size: panelSize)

        let centerPt = CGPoint(x: appKitRect.midX, y: appKitRect.midY)
        let targetScreen = screens.first { $0.frame.contains(centerPt) } ?? NSScreen.main ?? screens.first
        if let targetScreen {
            let safeRect = targetScreen.visibleFrame.insetBy(dx: 8, dy: 8)
            if safeRect.width >= desired.width {
                let minX = safeRect.minX
                let maxX = safeRect.maxX - desired.width
                desired.origin.x = min(max(desired.origin.x, minX), maxX)
            }
            if safeRect.height >= desired.height {
                let minY = safeRect.minY
                let maxY = safeRect.maxY - desired.height
                desired.origin.y = min(max(desired.origin.y, minY), maxY)
            }
        }
        return desired
    }
}

/// Captures single-keystrokes on a dedicated run loop while the modal overlay is visible.
private final class WindowOverlaySessionTap: @unchecked Sendable {
    private final class CallbackBox: @unchecked Sendable {
        let onKeyDown: @Sendable (UInt16, ShortcutModifiers) -> Void
        var machPort: CFMachPort?

        init(onKeyDown: @escaping @Sendable (UInt16, ShortcutModifiers) -> Void) {
            self.onKeyDown = onKeyDown
        }
    }

    private let lock = NSLock()
    private var runLoop: CFRunLoop?
    private var machPort: CFMachPort?
    private var workerThread: Thread?

    func start(onKeyDown: @escaping @Sendable (UInt16, ShortcutModifiers) -> Void) -> Bool {
        stop()

        let box = CallbackBox(onKeyDown: onKeyDown)
        let boxPtr = Unmanaged.passRetained(box).toOpaque()
        let eventMask = CGEventMask(1 << CGEventType.keyDown.rawValue)

        let createdTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: { _, type, event, userInfo in
                guard let userInfo else {
                    return Unmanaged.passUnretained(event)
                }
                let cbBox = Unmanaged<CallbackBox>.fromOpaque(userInfo).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let port = cbBox.machPort {
                        CGEvent.tapEnable(tap: port, enable: true)
                    }
                    return Unmanaged.passUnretained(event)
                }
                guard type == .keyDown else {
                    return Unmanaged.passUnretained(event)
                }
                let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat)
                if isRepeat != 0 {
                    // Swallow repeats so held modal keys do not leak into or overshoot in the active app.
                    return nil
                }
                let rawKeyCode = event.getIntegerValueField(.keyboardEventKeycode)
                let keyCode = UInt16(clamping: rawKeyCode)
                let mods = WindowOverlayKeyMap.shortcutModifiers(from: event.flags)
                cbBox.onKeyDown(keyCode, mods)
                return nil
            },
            userInfo: boxPtr
        )

        guard let createdTap else {
            Unmanaged<CallbackBox>.fromOpaque(boxPtr).release()
            return false
        }

        box.machPort = createdTap
        let readySem = DispatchSemaphore(value: 0)

        let thread = Thread { [weak self] in
            if let currentLoop = CFRunLoopGetCurrent(),
               let port = box.machPort,
               let tapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) {
                CFRunLoopAddSource(currentLoop, tapSource, .commonModes)
                CGEvent.tapEnable(tap: port, enable: true)
                self?.assignRunLoop(currentLoop, machPort: port)
                readySem.signal()
                CFRunLoopRun()
                // Balance passRetained only after the run loop exits and no callback can run again.
                CFMachPortInvalidate(port)
            } else {
                readySem.signal()
            }
            Unmanaged.passUnretained(box).release()
        }
        thread.name = "com.mactools.window-layouts.overlay-tap"
        thread.qualityOfService = QualityOfService.userInteractive

        lock.lock()
        self.workerThread = thread
        self.machPort = createdTap
        lock.unlock()

        thread.start()
        readySem.wait()
        return true
    }

    func stop() {
        lock.lock()
        let activeLoop = runLoop
        let activePort = machPort
        runLoop = nil
        machPort = nil
        workerThread = nil
        lock.unlock()

        if let activePort {
            CGEvent.tapEnable(tap: activePort, enable: false)
            CFMachPortInvalidate(activePort)
        }
        if let activeLoop {
            CFRunLoopStop(activeLoop)
        }
    }

    private func assignRunLoop(_ loop: CFRunLoop, machPort: CFMachPort) {
        lock.lock()
        self.runLoop = loop
        self.machPort = machPort
        lock.unlock()
    }
}

/// Coordinates the non-activating overlay HUD and keyboard capture session for the focused window.
@MainActor
final class WindowOverlaySessionController {
    private static let logger = Logger(subsystem: "com.mactools.window-layouts", category: "overlay-session")

    private let executor: WindowLayoutExecuting
    private let panelController = WindowOverlayPanelController()
    private let sessionTap = WindowOverlaySessionTap()
    private var isActive = false
    private var currentOptions = WindowLayoutExecutionOptions()
    private var currentOverlayBinding: ShortcutBinding?
    private var executionTask: Task<Void, Never>?

    init(executor: WindowLayoutExecuting) {
        self.executor = executor
    }

    var isPresented: Bool { isActive }

    func updateShortcutBinding(_ binding: ShortcutBinding?) {
        currentOverlayBinding = binding
    }

    func toggle(options: WindowLayoutExecutionOptions, overlayBinding: ShortcutBinding?) async {
        currentOptions = options
        currentOverlayBinding = overlayBinding
        if isActive {
            dismiss()
            return
        }
        await present()
    }

    func dismiss() {
        guard isActive else { return }
        isActive = false
        executionTask?.cancel()
        executionTask = nil
        sessionTap.stop()
        panelController.dismiss()
    }

    private func present() async {
        let snapshotResult = await executor.focusedWindowSnapshot()
        guard case .success(let snapshot) = snapshotResult else {
            return
        }

        let started = sessionTap.start { [weak self] keyCode, mods in
            Task { @MainActor [weak self] in
                self?.handleCapturedKey(keyCode: keyCode, modifiers: mods)
            }
        }
        guard started else {
            Self.logger.error("Failed to create overlay CGEventTap; check Accessibility permission.")
            return
        }

        isActive = true
        panelController.show(on: snapshot, overlayBinding: currentOverlayBinding)
    }

    private func handleCapturedKey(keyCode: UInt16, modifiers: ShortcutModifiers) {
        guard isActive else { return }
        let cmd = WindowOverlayKeyMap.command(
            forKeyCode: keyCode,
            modifiers: modifiers,
            overlayBinding: currentOverlayBinding
        )
        guard let cmd else { return }
        applyCommand(cmd)
    }

    private func applyCommand(_ command: WindowOverlayCommand) {
        switch command {
        case .dismiss:
            dismiss()
        case .operation(let op):
            runLayoutStep { [executor, currentOptions] in
                await executor.execute(op, options: currentOptions)
            }
        case .traverseHalf(let dir):
            runLayoutStep { [executor, currentOptions] in
                await executor.executeOverlayTraverseHalf(dir, options: currentOptions)
            }
        }
    }

    private func runLayoutStep(_ work: @escaping @MainActor () async -> Result<Void, WindowLayoutError>) {
        executionTask?.cancel()
        executionTask = Task { @MainActor [weak self] in
            let result = await work()
            guard let self, self.isActive, !Task.isCancelled else { return }
            if case .failure(let error) = result, error == .noFocusedWindow {
                self.dismiss()
                return
            }
            let refreshResult = await self.executor.focusedWindowSnapshot()
            guard self.isActive, !Task.isCancelled else { return }
            if case .success(let snapshot) = refreshResult {
                self.panelController.show(on: snapshot, overlayBinding: self.currentOverlayBinding)
            }
        }
    }
}
