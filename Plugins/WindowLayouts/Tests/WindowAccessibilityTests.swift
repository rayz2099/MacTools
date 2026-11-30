import AppKit
import CoreGraphics
import MacToolsPluginKit
import XCTest
@testable import MacTools
@testable import WindowLayoutsPlugin

final class WindowFrameWriteTransactionTests: XCTestCase {
    private enum TestError: Error {
        case rejectedPosition
    }

    func testRollsBackSizeAndPositionWhenFinalPositionWriteFails() {
        let original = CGRect(x: 10, y: 20, width: 300, height: 200)
        let target = CGRect(x: 100, y: 120, width: 800, height: 600)
        var position = original.origin
        var size = original.size
        var rejectsTargetPosition = true

        XCTAssertThrowsError(try WindowFrameWriteTransaction.apply(
            originalFrame: original,
            targetFrame: target,
            setPosition: { value in
                if value == target.origin && rejectsTargetPosition {
                    rejectsTargetPosition = false
                    throw TestError.rejectedPosition
                }
                position = value
            },
            setSize: {
                size = $0
                return .accepted
            },
            readFrame: { CGRect(origin: position, size: size) }
        ))

        XCTAssertEqual(position, original.origin)
        XCTAssertEqual(size, original.size)
    }

    func testExpandingWindowCanAcceptSizeAfterMovingToTargetOrigin() throws {
        let original = CGRect(x: 10, y: 20, width: 300, height: 200)
        let target = CGRect(x: 100, y: 120, width: 800, height: 600)
        var observed = original
        var writes: [String] = []

        try WindowFrameWriteTransaction.apply(
            originalFrame: original,
            targetFrame: target,
            setPosition: {
                writes.append("position")
                observed.origin = $0
            },
            setSize: {
                writes.append("size")
                if observed.origin == target.origin {
                    observed.size = $0
                }
                return .accepted
            },
            readFrame: { observed }
        )

        XCTAssertEqual(observed, target)
        XCTAssertEqual(writes, ["size", "position", "size", "position"])
    }

    func testCompletesLayoutWhenUnconfirmedSizeWritesTakeEffect() throws {
        let original = CGRect(x: 200, y: 300, width: 400, height: 300)
        let target = CGRect(x: 0, y: 0, width: 800, height: 900)
        var observed = original

        try WindowFrameWriteTransaction.apply(
            originalFrame: original,
            targetFrame: target,
            setPosition: { observed.origin = $0 },
            setSize: { size in
                // The old position can limit the first resize to the remaining screen height.
                observed.size = CGSize(width: size.width, height: min(size.height, 1_000 - observed.minY))
                return .unconfirmed
            },
            readFrame: { observed }
        )

        XCTAssertEqual(observed, target)
    }

    func testRollsBackLayoutWhenUnconfirmedSizeWritesHaveNoEffect() {
        let original = CGRect(x: 200, y: 300, width: 400, height: 300)
        let target = CGRect(x: 0, y: 0, width: 800, height: 900)
        var observed = original

        XCTAssertThrowsError(try WindowFrameWriteTransaction.apply(
            originalFrame: original,
            targetFrame: target,
            setPosition: { observed.origin = $0 },
            setSize: { _ in .unconfirmed },
            readFrame: { observed }
        )) { error in
            XCTAssertEqual(error as? WindowLayoutError, .windowCannotResize)
        }
        XCTAssertEqual(observed, original)
    }

    func testRetriesMoveOnlyPositionWhenFirstWriteHasNotSettled() throws {
        let original = CGPoint(x: 10, y: 20)
        let target = CGPoint(x: 700, y: 20)
        var observed = original
        var writeCount = 0

        try WindowFrameWriteTransaction.applyPosition(
            originalPosition: original,
            targetPosition: target,
            setPosition: {
                writeCount += 1
                if writeCount > 1 {
                    observed = $0
                }
            },
            readPosition: { observed }
        )

        XCTAssertEqual(observed, target)
        XCTAssertEqual(writeCount, 2)
    }
}
