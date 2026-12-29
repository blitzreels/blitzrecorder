import Foundation

/// The question asked when Record is pressed while the microphone is muted.
struct MutedMicrophoneStart: Equatable {
    let recordsMacAudio: Bool

    let title = "Your microphone is muted"

    var message: String {
        recordsMacAudio
            ? "Your voice won't be recorded. This recording will only have the sound from your apps."
            : "Your voice won't be recorded. This recording will have no sound at all."
    }

    var recordAnywayTitle: String {
        recordsMacAudio ? "Record without my voice" : "Record without sound"
    }
}

/// "Don't ask again until I unmute": forgotten as soon as the microphone is back on.
struct MutedMicrophonePreference {
    static let key = "recording.mutedMicrophone.skipsQuestion"

    let defaults: UserDefaults

    var skipsQuestion: Bool { defaults.bool(forKey: Self.key) }

    func setSkipsQuestion(_ skips: Bool) {
        guard skips != skipsQuestion else { return }
        defaults.set(skips, forKey: Self.key)
    }
}
