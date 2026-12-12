import Foundation

/// Owns WeType's held Right Option for exactly one voice session at a time. The key goes down when
/// recognition starts and comes up when that same session ends; a stale session can never release a
/// newer session's modifier.
@MainActor
public final class VoiceShortcutController {
    public enum Phase: Equatable { case idle, held }
    public private(set) var phase: Phase = .idle
    public var isBusy: Bool { phase != .idle }

    private let setShortcut: (VoiceShortcut, Bool) -> Bool
    private let onStarted: (UInt64, Bool) -> Void
    private let onStopFailure: () -> Void
    private var currentSession: UInt64?

    public init(setShortcut: @escaping (VoiceShortcut, Bool) -> Bool,
                onStarted: @escaping (UInt64, Bool) -> Void,
                onStopFailure: @escaping () -> Void) {
        self.setShortcut = setShortcut
        self.onStarted = onStarted
        self.onStopFailure = onStopFailure
    }

    public func start(session: UInt64, at now: TimeInterval) {
        guard currentSession != session else { return }
        // Never let an overlapping start take over a modifier another session still holds.
        guard phase == .idle else {
            onStarted(session, false)
            return
        }
        guard setShortcut(.weType, true) else {
            onStarted(session, false)
            return
        }
        currentSession = session
        phase = .held
        onStarted(session, true)
    }

    public func end(session: UInt64, at now: TimeInterval) {
        guard currentSession == session, phase == .held else { return }
        release()
    }

    /// Retained for the App's shared poll tick; a held shortcut has no timed edges.
    public func poll(at now: TimeInterval) {}

    public func cancelAll(at now: TimeInterval) {
        if let currentSession { end(session: currentSession, at: now) }
    }

    /// Termination cannot depend on another run-loop tick: release synchronously.
    public func shutdown() {
        guard phase == .held else { return }
        release()
    }

    private func release() {
        let success = setShortcut(.weType, false)
        currentSession = nil
        phase = .idle
        if !success { onStopFailure() }
    }
}
