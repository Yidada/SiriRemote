import Carbon
import CoreGraphics
import IOKit.hidsystem
import XCTest
@testable import SiriRemoteCore

final class VoiceKeyLatchTests: XCTestCase {
    private struct Edge: Equatable {
        let key: VoiceTriggerKey
        let down: Bool
        init(_ key: VoiceTriggerKey, _ down: Bool) { self.key = key; self.down = down }
    }

    func testWeTypeKeyCodeAndFlagsMatchMacOSHeaders() {
        XCTAssertEqual(VoiceShortcut.weType.keys, [.rightOption])
        let key = VoiceTriggerKey.rightOption
        XCTAssertEqual(key.keyCode, UInt16(kVK_RightOption))
        XCTAssertEqual(key.downFlagsRawValue,
                       CGEventFlags.maskAlternate.rawValue | UInt64(NX_DEVICERALTKEYMASK))
        XCTAssertEqual(key.downFlagsRawValue & CGEventFlags.maskSecondaryFn.rawValue, 0)
        // Right Command drove the retired Doubao hold-to-talk path; WeType must never emit it.
        XCTAssertNotEqual(key.keyCode, UInt16(kVK_RightCommand))
        XCTAssertEqual(key.downFlagsRawValue & CGEventFlags.maskCommand.rawValue, 0)
    }

    @MainActor func testDuplicatePressAndReleaseAreIdempotent() async {
        var edges: [Edge] = []
        let latch = VoiceKeyLatch { edge in edges.append(Edge(edge.key, edge.isDown)); return true }
        XCTAssertTrue(latch.press(.weType))
        XCTAssertTrue(latch.press(.weType))
        XCTAssertEqual(latch.heldShortcut, .weType)
        XCTAssertTrue(latch.release())
        XCTAssertTrue(latch.release())
        XCTAssertEqual(edges, [Edge(.rightOption, true), Edge(.rightOption, false)])
        XCTAssertNil(latch.heldShortcut)
        XCTAssertTrue(latch.heldKeys.isEmpty)
    }

    @MainActor func testReleaseClearsModifierFlags() async {
        var events: [VoiceKeyEvent] = []
        let latch = VoiceKeyLatch { events.append($0); return true }
        XCTAssertTrue(latch.press(.weType))
        XCTAssertTrue(latch.release())
        let flags = VoiceTriggerKey.rightOption.downFlagsRawValue
        XCTAssertEqual(events, [
            .init(key: .rightOption, isDown: true, flags: flags),
            .init(key: .rightOption, isDown: false, flags: 0)
        ])
    }

    @MainActor func testFailedDownNeverOwnsARelease() async {
        var edges: [Edge] = []
        let latch = VoiceKeyLatch { edge in edges.append(Edge(edge.key, edge.isDown)); return false }
        XCTAssertFalse(latch.press(.weType))
        XCTAssertTrue(latch.release())
        XCTAssertEqual(edges, [Edge(.rightOption, true)])
        XCTAssertNil(latch.heldShortcut)
    }

    @MainActor func testFailedUpClearsInternalOwnership() async {
        var edges: [Edge] = []
        let latch = VoiceKeyLatch { edge in edges.append(Edge(edge.key, edge.isDown)); return edge.isDown }
        XCTAssertTrue(latch.press(.weType))
        XCTAssertFalse(latch.release())
        XCTAssertTrue(latch.release())
        XCTAssertEqual(edges, [Edge(.rightOption, true), Edge(.rightOption, false)])
        XCTAssertNil(latch.heldShortcut)
    }

    @MainActor func testCancelAndShutdownReleaseTheHeldKey() async {
        var edges: [Edge] = []
        let latch = VoiceKeyLatch { edge in edges.append(Edge(edge.key, edge.isDown)); return true }
        let shortcut = VoiceShortcutController(
            setShortcut: { shortcut, down in down ? latch.press(shortcut) : latch.release() },
            onStarted: { _, success in XCTAssertTrue(success) },
            onStopFailure: { XCTFail("Unexpected stop failure") }
        )
        shortcut.start(session: 1, at: 0)
        shortcut.cancelAll(at: 1)
        shortcut.start(session: 2, at: 2)
        shortcut.shutdown()
        shortcut.shutdown()
        XCTAssertEqual(edges, [Edge(.rightOption, true), Edge(.rightOption, false),
                               Edge(.rightOption, true), Edge(.rightOption, false)])
        XCTAssertNil(latch.heldShortcut)
        XCTAssertFalse(shortcut.isBusy)
    }
}
