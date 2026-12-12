import Foundation

/// Tests the App's actual coordinator and poll path, not a second implementation of its wiring.
/// All OS effects are replaced: no real keys, permissions, input sources, capture or audio access.
@MainActor
private enum Effects {
    static var now: TimeInterval = 0
    static var accessibilityGranted = true
    static var weTypeEnabled = true
    static var keyEvents: [VoiceKeyEvent] = []
    static var returnCount = 0
    static var captures: Set<UInt64> = []

    static func reset() {
        now = 0
        accessibilityGranted = true
        weTypeEnabled = true
        keyEvents = []
        returnCount = 0
        captures = []
    }
}

@MainActor
final class WeTypeInputSourceCoordinator {
    var isSelected: Bool { Effects.weTypeEnabled }
    var isAvailable: Bool { Effects.weTypeEnabled }
    func selectWeType() -> Bool { Effects.weTypeEnabled }
}

@MainActor
enum VoiceKeyEmitter {
    static func post(_ event: VoiceKeyEvent) -> Bool {
        Effects.keyEvents.append(event)
        return true
    }
}

@MainActor
enum FixedKeyEmitter {
    enum Key { case enter }
    static func tap(_ key: Key) { Effects.returnCount += 1 }
}

@MainActor
final class RemoteAudioDemand {
    func begin(session: UInt64) -> Bool {
        Effects.captures.insert(session)
        return true
    }
    func end(session: UInt64) { Effects.captures.remove(session) }
    func seal(session: UInt64, endFrame: UInt64) {}
}

@MainActor
func srm_remote_audio_state(
    _ generation: UnsafeMutablePointer<UInt64>, _ write: UnsafeMutablePointer<UInt64>,
    _ read: UnsafeMutablePointer<UInt64>, _ active: UnsafeMutablePointer<UInt32>,
    _ consumers: UnsafeMutablePointer<UInt32>, _ epoch: UnsafeMutablePointer<UInt64>
) -> Int32 {
    generation.pointee = 1
    write.pointee = 9600
    read.pointee = 9600
    active.pointee = Effects.captures.isEmpty ? 0 : 1
    consumers.pointee = 1
    epoch.pointee = 1
    return 0
}

func srm_remote_audio_state_close() {}
func rmDebug(_ message: String) {}

@main
@MainActor
enum VoiceCoordinatorTests {
    private static var failures = 0

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    private static func makeCoordinator() -> VoiceCoordinator {
        VoiceCoordinator(clock: { Effects.now },
                         isAccessibilityGranted: { Effects.accessibilityGranted })
    }

    private static func edge(_ coordinator: VoiceCoordinator, _ down: Bool, at time: TimeInterval) {
        Effects.now = time
        coordinator.handleSiri(pressed: down)
    }

    private static func poll(_ coordinator: VoiceCoordinator, at time: TimeInterval) {
        Effects.now = time
        coordinator.poll()
    }

    private static func checkSingleTapSendsReturnImmediately() {
        Effects.reset()
        let coordinator = makeCoordinator()
        edge(coordinator, true, at: 0)
        poll(coordinator, at: 0.02)
        edge(coordinator, false, at: 0.05)
        expect(Effects.returnCount == 1, "short tap sends Return on release, without a delay")
        edge(coordinator, true, at: 0.1)
        edge(coordinator, false, at: 0.15)
        expect(Effects.returnCount == 2, "a second quick tap is just another Return")
        expect(Effects.keyEvents.isEmpty, "short taps never press Right Option")
        expect(Effects.captures.isEmpty, "short taps end capture")
        coordinator.shutdown()
    }

    private static func checkHoldPairsRightOption() {
        Effects.reset()
        let coordinator = makeCoordinator()
        edge(coordinator, true, at: 0)
        poll(coordinator, at: 0.3)
        poll(coordinator, at: 0.32)
        expect(Effects.keyEvents.map(\.key) == [.rightOption], "hold presses Right Option")
        edge(coordinator, false, at: 1)
        poll(coordinator, at: 1.1)
        expect(Effects.keyEvents.map(\.key) == [.rightOption, .rightOption], "one key pair")
        expect(Effects.keyEvents.map(\.isDown) == [true, false], "Right Option released")
        expect(Effects.keyEvents.last?.flags == 0, "release clears modifier flags")
        expect(Effects.returnCount == 0, "a hold never becomes Return")
        expect(Effects.captures.isEmpty, "hold finishes capture")
        coordinator.shutdown()
    }

    private static func checkHoldWhenWeTypeIsUnavailable() {
        Effects.reset()
        Effects.weTypeEnabled = false
        let coordinator = makeCoordinator()
        edge(coordinator, true, at: 0)
        poll(coordinator, at: 0.3)
        poll(coordinator, at: 0.32)
        edge(coordinator, false, at: 0.5)
        poll(coordinator, at: 0.6)
        expect(Effects.keyEvents.isEmpty, "unavailable WeType never receives Right Option")
        expect(Effects.returnCount == 0, "failed hold cannot become Return")
        expect(Effects.captures.isEmpty, "unavailable WeType stops capture")
        coordinator.shutdown()
    }

    private static func checkTapDuringDrainDefersReturnUntilIdle() {
        Effects.reset()
        let coordinator = makeCoordinator()
        edge(coordinator, true, at: 0)
        poll(coordinator, at: 0.3)
        poll(coordinator, at: 0.32)
        edge(coordinator, false, at: 1)
        edge(coordinator, true, at: 1.01)
        edge(coordinator, false, at: 1.05)
        expect(Effects.returnCount == 0, "Return waits while the previous sentence drains")
        poll(coordinator, at: 1.1)
        expect(Effects.returnCount == 1, "deferred Return is sent once idle")
        expect(Effects.keyEvents.map(\.isDown) == [true, false], "drain still releases once")
        expect(Effects.captures.isEmpty, "drain finishes capture")
        coordinator.shutdown()
    }

    private static func checkAbortCancelsTheHeldGesture() {
        for reason in ["permission", "disconnect", "sleep", "configuration"] {
            Effects.reset()
            let coordinator = makeCoordinator()
            edge(coordinator, true, at: 0)
            poll(coordinator, at: 0.02)
            if reason == "permission" {
                Effects.accessibilityGranted = false
                poll(coordinator, at: 0.06)
                Effects.accessibilityGranted = true
            } else { coordinator.abort(reason: reason) }
            edge(coordinator, false, at: 0.1)
            coordinator.shutdown()
            expect(Effects.returnCount == 0, "\(reason) discards the in-flight tap")
            expect(Effects.keyEvents.isEmpty, "abort cannot emit Right Option")
            expect(Effects.captures.isEmpty, "abort ends capture")
        }
    }

    static func main() {
        checkSingleTapSendsReturnImmediately()
        checkHoldPairsRightOption()
        checkHoldWhenWeTypeIsUnavailable()
        checkTapDuringDrainDefersReturnUntilIdle()
        checkAbortCancelsTheHeldGesture()
        guard failures == 0 else { exit(1) }
        print("✓ production VoiceCoordinator: tap, hold, unavailable WeType, drain and teardown")
    }
}
