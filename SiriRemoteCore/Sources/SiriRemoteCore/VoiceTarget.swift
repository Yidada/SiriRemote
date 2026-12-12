import Foundation

/// The recognizer shortcut, distinct from the individual physical keys used to emit it.
/// WeType's push-to-talk mode is the only voice tool: hold Right Option while the user speaks.
public enum VoiceShortcut: Equatable, Sendable {
    case weType

    public var keys: [VoiceTriggerKey] { [.rightOption] }
}

/// macOS virtual key codes and event flags, kept independent of event posting for safe tests.
public enum VoiceTriggerKey: Equatable, Sendable {
    case rightOption

    public var keyCode: UInt16 { 0x3D } // kVK_RightOption

    public var downFlagsRawValue: UInt64 { 0x00080040 } // maskAlternate | NX_DEVICEROPTKEYMASK
}
