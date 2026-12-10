import Foundation

/// Where a take goes when recording stops.
enum AfterRecordingDestination: String, CaseIterable {
    case editor
    case library

    var title: String {
        switch self {
        case .editor: "Editor"
        case .library: "Library"
        }
    }

    var help: String {
        switch self {
        case .editor: "Stop opens the new recording in the editor, ready to cut."
        case .library: "Stop shows the new recording in your library."
        }
    }
}

struct AfterRecordingPreference {
    static let key = "recording.afterStop.destination"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var destination: AfterRecordingDestination {
        defaults.string(forKey: Self.key).flatMap(AfterRecordingDestination.init(rawValue:)) ?? .editor
    }
}
