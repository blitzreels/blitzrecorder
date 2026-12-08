import SwiftUI

extension CaptureLayout {
    var ratioTitle: String {
        switch self {
        case .vertical: "9:16"
        case .horizontal: "16:9"
        case .square: "1:1"
        }
    }

    var formatName: String {
        switch self {
        case .vertical: "Vertical"
        case .horizontal: "Landscape"
        case .square: "Square"
        }
    }

    /// Where people post this format, so the choice is about the destination, not a ratio.
    var formatUse: String {
        switch self {
        case .vertical: "Shorts, Reels, TikTok"
        case .horizontal: "YouTube, demos, courses"
        case .square: "feed posts"
        }
    }
}

/// Which side panels show. The View menu toggles them and the layouts read them.
enum StudioPanels {
    static let appSidebarHiddenKey = "appSidebarHidden"
    static let sourcesHiddenKey = "recorder.sourcesHidden"
    static let inspectorHiddenKey = "recorder.inspectorHidden"

    static func toggle(key: String) {
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: key), forKey: key)
    }
}
