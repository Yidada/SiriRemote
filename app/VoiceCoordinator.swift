import AppKit
import ApplicationServices
import Foundation

@MainActor
final class VoiceCoordinator {
    private let clock: () -> TimeInterval
    private let isAccessibilityGranted: () -> Bool
    private let inputSource = WeTypeInputSourceCoordinator()
    private let triggerKey = VoiceKeyLatch(post: VoiceKeyEmitter.post)
    private let demand = RemoteAudioDemand()
    private lazy var shortcut = VoiceShortcutController(
        setShortcut: { [weak self] shortcut, down in
            guard let self else { return false }
            if down {
                guard self.isAccessibilityGranted() else { return false }
                return self.triggerKey.press(shortcut)
            }
            return self.triggerKey.release()
        },
        onStarted: { [weak self] session, success in
            guard let self else { return }
            self.apply(self.voice.recognitionStarted(
                session: session, at: self.clock(), success: success
            ))
        },
        onStopFailure: { rmDebug("🎙 voice shortcut stop failed; check Accessibility and the voice app") }
    )
    private var gesture = SiriButtonGestureMachine()
    private var voice = VoiceSession()
    private var pollTimer: Timer?
    private var deferredReturn = false

    init(clock: @escaping () -> TimeInterval = CACurrentMediaTime,
         isAccessibilityGranted: @escaping () -> Bool = AXIsProcessTrusted) {
        self.clock = clock
        self.isAccessibilityGranted = isAccessibilityGranted
    }

    func handleSiri(pressed: Bool) {
        let now = clock()
        let commands = pressed ? gesture.press(at: now)
            : gesture.release(at: now, holdThreshold: SiriButtonGestureMachine.holdThreshold)
        applyGesture(commands, at: now)
        rmDebug("🎙 Siri \(pressed ? "down" : "up") phase=\(voice.phase)")
    }

    private func applyGesture(_ commands: [SiriButtonGestureMachine.Command], at now: TimeInterval) {
        for command in commands {
            switch command {
            case .beginVoice: apply(voice.press(at: now))
            case .endVoice: apply(voice.release(at: now))
            case .sendReturn:
                if voice.phase == .draining || shortcut.isBusy { deferredReturn = true }
                else { FixedKeyEmitter.tap(.enter) }
            }
        }
    }

    private func apply(_ commands: [VoiceSession.Command]) {
        for command in commands {
            switch command {
            case .beginCapture(let session):
                if !demand.begin(session: session) {
                    apply(voice.abort(reason: "无法启动遥控器语音采集服务"))
                }
            case .endCapture(let session):
                // Also releases a held shortcut when prepare/permission/capture fails.
                shortcut.end(session: session, at: clock())
                demand.end(session: session)
            case .seal(let session, let frame):
                demand.seal(session: session, endFrame: frame)
            case .prepareDestination(let session):
                let switching = !inputSource.isSelected
                let ready = inputSource.isAvailable && inputSource.selectWeType()
                apply(voice.destinationPrepared(
                    session: session, at: clock(), success: ready,
                    settleDelay: switching ? 0.25 : 0
                ))
            case .startRecognition(let session):
                guard inputSource.isSelected else {
                    apply(voice.recognitionStarted(
                        session: session, at: clock(), success: false
                    ))
                    continue
                }
                shortcut.start(session: session, at: clock())
                rmDebug("🎙 wetype start session=\(session)")
            case .stopRecognition(let session):
                shortcut.end(session: session, at: clock())
            case .failure(let reason):
                rmDebug("🎙 \(reason)")
            }
        }
        updatePolling()
    }

    private func updatePolling() {
        if voice.phase == .idle && !shortcut.isBusy {
            pollTimer?.invalidate()
            pollTimer = nil
            if deferredReturn {
                deferredReturn = false
                FixedKeyEmitter.tap(.enter)
            }
        } else if pollTimer == nil {
            let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.poll() }
            }
            pollTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    // The same tick is used by the live timer and deterministic adapter regressions.
    func poll() {
        // Finish any pending key-up even if capture has already stopped. Never let a timer from
        // the previous session release the following session's modifier.
        shortcut.poll(at: clock())
        guard isAccessibilityGranted() else { abort(reason: "辅助功能权限已关闭"); return }
        var generation: UInt64 = 0, write: UInt64 = 0, read: UInt64 = 0, epoch: UInt64 = 0
        var active: UInt32 = 0, consumers: UInt32 = 0
        let available = srm_remote_audio_state(
            &generation, &write, &read, &active, &consumers, &epoch
        ) == 0
        apply(voice.poll(.init(available: available, generation: generation,
                               write: write, read: read, active: active != 0,
                               consumers: consumers), at: clock()))
    }

    func abort(reason: String) {
        _ = gesture.cancelAll()
        deferredReturn = false
        abortRecording(reason: reason)
    }

    private func abortRecording(reason: String) {
        apply(voice.abort(reason: reason))
        shortcut.cancelAll(at: clock())
        updatePolling()
    }

    func shutdown() {
        abort(reason: "应用正在退出")
        shortcut.shutdown()
        triggerKey.release()
        pollTimer?.invalidate()
        pollTimer = nil
        srm_remote_audio_state_close()
    }
}
