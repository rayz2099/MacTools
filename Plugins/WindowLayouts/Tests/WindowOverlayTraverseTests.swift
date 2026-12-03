import CoreGraphics
import XCTest
@testable import WindowLayoutsPlugin

@MainActor
final class WindowOverlayTraverseTests: XCTestCase {
    func testTraverseHalfStepsAcrossAdjacentDisplaysWithoutWrapping() async {
        let leftScreen = WindowScreen(
            id: "left",
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 24, width: 1440, height: 876)
        )
        let rightScreen = WindowScreen(
            id: "right",
            frame: CGRect(x: 1440, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 1440, y: 24, width: 1440, height: 876)
        )
        let window = AccessibilityWindowHandle(
            identity: WindowIdentity(processIdentifier: 42, token: "overlay-window"),
            canMove: true,
            canResize: true
        )
        let startFrame = CGRect(x: 300, y: 150, width: 600, height: 400)
        let adapter = OverlayTraverseFrameAdapter(window: window, frame: startFrame)
        let service = WindowLayoutService(
            focusedWindowResolver: OverlayTraverseWindowResolver(window: window),
            frameReader: adapter,
            frameWriter: adapter,
            screenProvider: OverlayTraverseScreenProvider(screens: [leftScreen, rightScreen]),
            waitForFrameSettlement: { _ in }
        )
        let opts = WindowLayoutExecutionOptions()

        let r1 = await service.executeOverlayTraverseHalf(.right, options: opts)
        assertSucceeded(r1)
        XCTAssertEqual(adapter.frame, CGRect(x: 720, y: 24, width: 720, height: 876))

        let r2 = await service.executeOverlayTraverseHalf(.right, options: opts)
        assertSucceeded(r2)
        XCTAssertEqual(adapter.frame, CGRect(x: 1440, y: 24, width: 720, height: 876))

        let r3 = await service.executeOverlayTraverseHalf(.right, options: opts)
        assertSucceeded(r3)
        XCTAssertEqual(adapter.frame, CGRect(x: 2160, y: 24, width: 720, height: 876))

        // Repeating right at the outer right edge stays on the rightmost half without wrapping.
        let r4 = await service.executeOverlayTraverseHalf(.right, options: opts)
        assertSucceeded(r4)
        XCTAssertEqual(adapter.frame, CGRect(x: 2160, y: 24, width: 720, height: 876))

        let l1 = await service.executeOverlayTraverseHalf(.left, options: opts)
        assertSucceeded(l1)
        XCTAssertEqual(adapter.frame, CGRect(x: 1440, y: 24, width: 720, height: 876))

        let l2 = await service.executeOverlayTraverseHalf(.left, options: opts)
        assertSucceeded(l2)
        XCTAssertEqual(adapter.frame, CGRect(x: 720, y: 24, width: 720, height: 876))

        let l3 = await service.executeOverlayTraverseHalf(.left, options: opts)
        assertSucceeded(l3)
        XCTAssertEqual(adapter.frame, CGRect(x: 0, y: 24, width: 720, height: 876))

        let l4 = await service.executeOverlayTraverseHalf(.left, options: opts)
        assertSucceeded(l4)
        XCTAssertEqual(adapter.frame, CGRect(x: 0, y: 24, width: 720, height: 876))
    }

    func testTraverseRightAcrossDisplaysWhenWindowEnforcesMinimumWidth() async {
        let leftScreen = WindowScreen(
            id: "left",
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 33, width: 1512, height: 949)
        )
        let rightScreen = WindowScreen(
            id: "right",
            frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1440)
        )
        let window = AccessibilityWindowHandle(
            identity: WindowIdentity(processIdentifier: 42, token: "mail-window"),
            canMove: true,
            canResize: true
        )
        let startFrame = CGRect(x: 0, y: 33, width: 1512, height: 949)
        let adapter = OverlayTraverseFrameAdapter(window: window, frame: startFrame, minimumWidth: 862)
        let service = WindowLayoutService(
            focusedWindowResolver: OverlayTraverseWindowResolver(window: window),
            frameReader: adapter,
            frameWriter: adapter,
            screenProvider: OverlayTraverseScreenProvider(screens: [leftScreen, rightScreen]),
            waitForFrameSettlement: { _ in }
        )
        let opts = WindowLayoutExecutionOptions()

        let r1 = await service.executeOverlayTraverseHalf(.right, options: opts)
        assertFailure(r1, equals: .windowSizeConstrained)
        XCTAssertEqual(adapter.frame, CGRect(x: 756, y: 33, width: 862, height: 949))

        let r2 = await service.executeOverlayTraverseHalf(.right, options: opts)
        assertSucceeded(r2)
        XCTAssertEqual(adapter.frame, CGRect(x: 1512, y: 0, width: 1280, height: 1440))
    }

    func testTraverseLeftAcrossDisplaysWhenWindowEnforcesMinimumWidth() async {
        let leftScreen = WindowScreen(
            id: "left",
            frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440)
        )
        let rightScreen = WindowScreen(
            id: "right",
            frame: CGRect(x: 2560, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 2560, y: 33, width: 1512, height: 949)
        )
        let window = AccessibilityWindowHandle(
            identity: WindowIdentity(processIdentifier: 42, token: "mail-window-left"),
            canMove: true,
            canResize: true
        )
        let startFrame = CGRect(x: 2560, y: 33, width: 1512, height: 949)
        let adapter = OverlayTraverseFrameAdapter(window: window, frame: startFrame, minimumWidth: 862)
        let service = WindowLayoutService(
            focusedWindowResolver: OverlayTraverseWindowResolver(window: window),
            frameReader: adapter,
            frameWriter: adapter,
            screenProvider: OverlayTraverseScreenProvider(screens: [leftScreen, rightScreen]),
            waitForFrameSettlement: { _ in }
        )
        let opts = WindowLayoutExecutionOptions()

        let l1 = await service.executeOverlayTraverseHalf(.left, options: opts)
        assertFailure(l1, equals: .windowSizeConstrained)
        XCTAssertEqual(adapter.frame, CGRect(x: 2560, y: 33, width: 862, height: 949))

        let l2 = await service.executeOverlayTraverseHalf(.left, options: opts)
        assertSucceeded(l2)
        XCTAssertEqual(adapter.frame, CGRect(x: 1280, y: 0, width: 1280, height: 1440))
    }

    func testTraverseRightFromOverhangingRightHalfWithoutPriorState() async {
        let leftScreen = WindowScreen(
            id: "left",
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 33, width: 1512, height: 949)
        )
        let rightScreen = WindowScreen(
            id: "right",
            frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1440)
        )
        let window = AccessibilityWindowHandle(
            identity: WindowIdentity(processIdentifier: 42, token: "mail-window-stateless"),
            canMove: true,
            canResize: true
        )
        let clampedRightHalfFrame = CGRect(x: 756, y: 33, width: 862, height: 949)
        let adapter = OverlayTraverseFrameAdapter(
            window: window,
            frame: clampedRightHalfFrame,
            minimumWidth: 862
        )
        let service = WindowLayoutService(
            focusedWindowResolver: OverlayTraverseWindowResolver(window: window),
            frameReader: adapter,
            frameWriter: adapter,
            screenProvider: OverlayTraverseScreenProvider(screens: [leftScreen, rightScreen]),
            waitForFrameSettlement: { _ in }
        )

        let result = await service.executeOverlayTraverseHalf(.right, options: WindowLayoutExecutionOptions())
        assertSucceeded(result)
        XCTAssertEqual(adapter.frame, CGRect(x: 1512, y: 0, width: 1280, height: 1440))
    }

    private func assertSucceeded(
        _ result: Result<Void, WindowLayoutError>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if case let .failure(error) = result {
            XCTFail("Expected success, got \(error)", file: file, line: line)
        }
    }

    private func assertFailure(
        _ result: Result<Void, WindowLayoutError>,
        equals expected: WindowLayoutError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        switch result {
        case .success:
            XCTFail("Expected failure \(expected), got success", file: file, line: line)
        case let .failure(error):
            XCTAssertEqual(error, expected, file: file, line: line)
        }
    }
}

@MainActor
private struct OverlayTraverseWindowResolver: FocusedWindowResolving {
    let window: AccessibilityWindowHandle

    func resolveFocusedWindow() async throws -> AccessibilityWindowHandle {
        window
    }
}

@MainActor
private final class OverlayTraverseFrameAdapter: WindowFrameReading, WindowFrameWriting {
    let window: AccessibilityWindowHandle
    var frame: CGRect
    let minimumWidth: CGFloat

    init(window: AccessibilityWindowHandle, frame: CGRect, minimumWidth: CGFloat = 0) {
        self.window = window
        self.frame = frame
        self.minimumWidth = minimumWidth
    }

    func frame(of window: AccessibilityWindowHandle) async throws -> CGRect {
        frame
    }

    func isValid(_ window: AccessibilityWindowHandle) async -> Bool {
        true
    }

    func setFrame(_ frame: CGRect, of window: AccessibilityWindowHandle, resize: Bool) async throws {
        var nextFrame = frame
        if resize, minimumWidth > 0 {
            nextFrame.size.width = max(nextFrame.width, minimumWidth)
        }
        self.frame = nextFrame
    }
}

@MainActor
private struct OverlayTraverseScreenProvider: WindowScreenProviding {
    let screens: [WindowScreen]

    func currentScreens() -> [WindowScreen] {
        screens
    }
}
