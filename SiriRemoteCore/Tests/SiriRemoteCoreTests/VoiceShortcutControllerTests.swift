import XCTest
@testable import SiriRemoteCore

final class VoiceShortcutControllerTests: XCTestCase {
    @MainActor
    private final class Harness {
        var keys: [Bool] = []
        var started: [UInt64] = []
        var failed: [UInt64] = []
        var stopFailures = 0
        var allowDown = true
        var allowUp = true
        lazy var shortcut = VoiceShortcutController(
            setShortcut: { [unowned self] _, down in
                keys.append(down)
                return down ? allowDown : allowUp
            },
            onStarted: { [unowned self] id, success in
                if success { started.append(id) } else { failed.append(id) }
            },
            onStopFailure: { [unowned self] in stopFailures += 1 }
        )
    }

    @MainActor func testWeTypeRetainsOneHeldDownUpPair() async {
        let h = Harness()
        h.shortcut.start(session: 1, at: 0)
        h.shortcut.start(session: 1, at: 0.1)
        h.shortcut.poll(at: 10)
        XCTAssertEqual(h.keys, [true])
        XCTAssertEqual(h.started, [1])
        XCTAssertTrue(h.shortcut.isBusy)
        h.shortcut.end(session: 1, at: 10)
        h.shortcut.end(session: 1, at: 10.1)
        XCTAssertEqual(h.keys, [true, false])
        XCTAssertFalse(h.shortcut.isBusy)
    }

    @MainActor func testOverlappingStartIsRejectedWithoutTouchingTheHeldKey() async {
        let h = Harness()
        h.shortcut.start(session: 1, at: 0)
        h.shortcut.start(session: 2, at: 0.2)
        XCTAssertEqual(h.keys, [true])
        XCTAssertEqual(h.started, [1])
        XCTAssertEqual(h.failed, [2])
    }

    @MainActor func testStaleEndCannotReleaseANewerSession() async {
        let h = Harness()
        h.shortcut.start(session: 1, at: 0)
        h.shortcut.end(session: 1, at: 1)
        h.shortcut.start(session: 2, at: 1.01)
        h.shortcut.end(session: 1, at: 1.2)
        XCTAssertEqual(h.keys, [true, false, true])
        XCTAssertTrue(h.shortcut.isBusy)
        h.shortcut.end(session: 2, at: 3)
        XCTAssertEqual(h.keys, [true, false, true, false])
        XCTAssertEqual(h.started, [1, 2])
    }

    @MainActor func testFailedDownNeverSchedulesAnUp() async {
        let h = Harness()
        h.allowDown = false
        h.shortcut.start(session: 1, at: 0)
        h.shortcut.cancelAll(at: 1)
        h.shortcut.shutdown()
        XCTAssertEqual(h.keys, [true])
        XCTAssertEqual(h.failed, [1])
        XCTAssertFalse(h.shortcut.isBusy)
    }

    @MainActor func testFailedUpReportsOnceAndClearsInternalLatch() async {
        let h = Harness()
        h.shortcut.start(session: 1, at: 0)
        h.allowUp = false
        h.shortcut.end(session: 1, at: 1)
        XCTAssertEqual(h.stopFailures, 1)
        XCTAssertFalse(h.shortcut.isBusy)
        h.shortcut.shutdown()
        XCTAssertEqual(h.keys, [true, false])
        h.allowUp = true
        h.shortcut.start(session: 2, at: 2)
        XCTAssertEqual(h.started, [1, 2])
    }

    @MainActor func testShutdownReleasesOnlyAHeldKey() async {
        for held in [false, true] {
            let h = Harness()
            if held { h.shortcut.start(session: 1, at: 0) }
            h.shortcut.shutdown()
            h.shortcut.shutdown()
            XCTAssertEqual(h.keys, held ? [true, false] : [])
            XCTAssertFalse(h.shortcut.isBusy)
        }
    }

    @MainActor func testReentrantEndAtStartAcknowledgementReleasesOnce() async {
        var keys: [Bool] = []
        var shortcut: VoiceShortcutController!
        shortcut = VoiceShortcutController(
            setShortcut: { _, down in keys.append(down); return true },
            onStarted: { id, _ in shortcut.end(session: id, at: 0) },
            onStopFailure: { XCTFail("Unexpected stop failure") }
        )
        shortcut.start(session: 1, at: 0)
        shortcut.end(session: 1, at: 0.01)
        XCTAssertEqual(keys, [true, false])
        XCTAssertFalse(shortcut.isBusy)
    }
}
