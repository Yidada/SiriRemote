import XCTest
@testable import SiriRemoteCore

/// Exercises the production lifecycle, shortcut controller and key latch, with OS effects replaced.
final class VoicePipelineTests: XCTestCase {
    @MainActor
    private final class Pipeline {
        var now: TimeInterval = 0
        var voice = VoiceSession()
        var gesture = SiriButtonGestureMachine()
        var mediaSuppression = MediaKeySuppressionPolicy<String>()
        var keys: [Bool] = []
        var triggerKeys: [VoiceTriggerKey] = []
        var returnCount = 0
        var volumeCount = 0
        var sourceSelections = 0
        var captureStarts = 0
        var capture = false
        lazy var keyLatch = VoiceKeyLatch { [unowned self] edge in
            keys.append(edge.isDown)
            triggerKeys.append(edge.key)
            return true
        }
        lazy var shortcut = VoiceShortcutController(
            setShortcut: { [unowned self] shortcut, down in
                down ? keyLatch.press(shortcut) : keyLatch.release()
            },
            onStarted: { [unowned self] id, success in
                apply(voice.recognitionStarted(session: id, at: now, success: success))
            },
            onStopFailure: { XCTFail("Unexpected stop failure") }
        )

        func press(_ time: TimeInterval) { now = time; handle(gesture.press(at: time)) }
        func release(_ time: TimeInterval) {
            now = time
            handle(gesture.release(at: time, holdThreshold: SiriButtonGestureMachine.holdThreshold))
        }
        @discardableResult
        func systemVolume(_ key: String, down: Bool = true, duplicateHID: Bool = false) -> Bool {
            let suppressed = mediaSuppression.shouldSuppress(
                key, isDown: down, isRepeat: false, isDuplicateRemotePress: { duplicateHID }
            )
            if down, !suppressed { volumeCount += 1 }
            return suppressed
        }
        func handle(_ commands: [SiriButtonGestureMachine.Command]) {
            for command in commands {
                switch command {
                case .beginVoice: apply(voice.press(at: now))
                case .endVoice: apply(voice.release(at: now))
                case .sendReturn: returnCount += 1
                }
            }
        }
        func poll(_ time: TimeInterval, write: UInt64 = 9600, read: UInt64 = 0) {
            now = time
            shortcut.poll(at: time)
            apply(voice.poll(.init(available: true, generation: 10, write: write,
                                   read: read, active: true, consumers: 1), at: time))
        }

        func apply(_ commands: [VoiceSession.Command]) {
            for command in commands {
                switch command {
                case .beginCapture:
                    capture = true
                    captureStarts += 1
                case .endCapture(let id):
                    shortcut.end(session: id, at: now)
                    capture = false
                case .prepareDestination(let id):
                    sourceSelections += 1
                    apply(voice.destinationPrepared(session: id, at: now,
                                                    success: true, settleDelay: 0))
                case .startRecognition(let id):
                    shortcut.start(session: id, at: now)
                case .stopRecognition(let id):
                    shortcut.end(session: id, at: now)
                case .seal, .failure: break
                }
            }
        }
    }

    @MainActor func testShortPressSendsReturnImmediatelyWithoutRecognizer() async {
        for duration in [0.05, 0.1, 0.2, 0.299] {
            let p = Pipeline()
            p.press(0)
            p.poll(duration)
            p.release(duration)
            XCTAssertEqual(p.returnCount, 1)
            p.poll(2)
            XCTAssertEqual(p.keys, [])
            XCTAssertEqual(p.sourceSelections, 0)
            XCTAssertFalse(p.capture)
            XCTAssertFalse(p.shortcut.isBusy)
        }
    }

    @MainActor func testTwoQuickTapsSendTwoReturns() async {
        let p = Pipeline()
        p.press(0)
        p.release(0.05)
        p.press(0.1)
        p.release(0.2)
        XCTAssertEqual(p.returnCount, 2)
        XCTAssertTrue(p.keys.isEmpty)
        XCTAssertFalse(p.capture)
    }

    @MainActor func testWeTypeSelectsSourceOnceAndHoldsRightOptionUntilDrained() async {
        let p = Pipeline()
        p.press(0)
        p.poll(0.3)
        p.poll(0.32)
        p.poll(0.4, write: 12000)
        XCTAssertEqual(p.sourceSelections, 1)
        XCTAssertEqual(p.keys, [true])
        XCTAssertEqual(p.voice.phase, .active)
        p.release(1)
        XCTAssertEqual(p.returnCount, 0)
        p.poll(1.1, write: 12000, read: 12000)
        XCTAssertEqual(p.keys, [true, false])
        XCTAssertEqual(p.triggerKeys, [.rightOption, .rightOption])
        XCTAssertNil(p.keyLatch.heldShortcut)
        XCTAssertFalse(p.capture)
        XCTAssertFalse(p.shortcut.isBusy)
    }

    @MainActor func testWeTypeAbortReleasesOnlyRightOption() async {
        for reason in ["disconnect", "sleep", "configuration", "permission", "capture failure"] {
            let p = Pipeline()
            p.press(0)
            p.poll(0.3)
            p.poll(0.32)
            p.now = 0.4
            p.apply(p.voice.abort(reason: reason))
            p.shortcut.cancelAll(at: p.now)
            p.shortcut.shutdown()
            p.poll(1)
            XCTAssertEqual(p.keys, [true, false])
            XCTAssertEqual(p.triggerKeys, [.rightOption, .rightOption])
            XCTAssertNil(p.keyLatch.heldShortcut)
            XCTAssertFalse(p.capture)
        }
    }

    @MainActor func testAbortBeforeHoldThresholdNeverPressesRightOption() async {
        for reason in ["disconnect", "sleep", "configuration", "permission", "capture failure"] {
            let p = Pipeline()
            p.press(0)
            p.poll(0.1)
            p.now = 0.2
            _ = p.gesture.cancelAll()
            p.apply(p.voice.abort(reason: reason))
            p.shortcut.cancelAll(at: p.now)
            p.poll(1)
            XCTAssertTrue(p.keys.isEmpty)
            XCTAssertEqual(p.returnCount, 0)
            XCTAssertEqual(p.voice.phase, .idle)
            XCTAssertFalse(p.capture)
        }
    }

    @MainActor func testHoldDuringDrainStartsAFollowingSessionAfterTheTail() async {
        let p = Pipeline()
        p.press(0)
        p.poll(0.3)
        p.poll(0.32)
        XCTAssertEqual(p.keys, [true])
        p.release(1)
        XCTAssertEqual(p.voice.phase, .draining)
        p.press(1.01)
        XCTAssertEqual(p.keys, [true])
        XCTAssertEqual(p.captureStarts, 1)
        // The old range finishes first, releasing Right Command, then the next capture begins.
        p.poll(1.02, read: 9600)
        XCTAssertEqual(p.keys, [true, false])
        XCTAssertEqual(p.captureStarts, 2)
        XCTAssertTrue(p.capture)
        p.poll(1.31)
        p.poll(1.33)
        XCTAssertEqual(p.keys, [true, false, true])
        p.release(2)
        p.poll(2.1, read: 9600)
        XCTAssertEqual(p.keys, [true, false, true, false])
        XCTAssertEqual(p.returnCount, 0)
        XCTAssertFalse(p.capture)
        XCTAssertFalse(p.shortcut.isBusy)
    }

    @MainActor func testVolumeKeepsItsNormalFunctionDuringSiriHold() async {
        let p = Pipeline()
        XCTAssertFalse(p.systemVolume("up"))
        XCTAssertFalse(p.systemVolume("up", down: false))
        p.press(0)
        p.poll(0.3)
        p.poll(0.32)
        XCTAssertFalse(p.systemVolume("down"))
        XCTAssertFalse(p.systemVolume("down", down: false))
        XCTAssertEqual(p.volumeCount, 2)
        XCTAssertEqual(p.voice.phase, .active)
    }
}
