import Foundation
import Observation

enum RecordingControlsMode: String, CaseIterable, Identifiable {
    case large, discreet, hidden

    var id: String { rawValue }

    var title: String {
        switch self {
        case .large: "Large"
        case .discreet: "Discreet"
        case .hidden: "Hidden"
        }
    }

    var help: String {
        switch self {
        case .large: "The timer, screen, mic and live notes float over your screen."
        case .discreet: "A compact timer with Pause and Stop. Expand it for inputs and live notes."
        case .hidden: "Nothing floats over your screen. The timer stays in the menu bar."
        }
    }
}

/// How the recording controls show during a take. One choice for the whole app: Settings, the menu bar, a
/// right-click on the controls and the shortcut all change it, and the next take starts the same way.
@MainActor
@Observable
final class RecordingControls {
    static let shared = RecordingControls()
    static let shortcutLabel = "⌃⌥H"
    static let defaultMode = RecordingControlsMode.discreet
    static let modeKey = "recordingControls.mode"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var lastShownMode: RecordingControlsMode

    var mode: RecordingControlsMode {
        didSet {
            defaults.set(mode.rawValue, forKey: Self.modeKey)
            if mode != .hidden { lastShownMode = mode }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.string(forKey: Self.modeKey).flatMap(RecordingControlsMode.init) ?? Self.defaultMode
        mode = stored
        lastShownMode = stored == .hidden ? .discreet : stored
    }

    func toggleHidden() {
        mode = mode == .hidden ? lastShownMode : .hidden
    }
}
