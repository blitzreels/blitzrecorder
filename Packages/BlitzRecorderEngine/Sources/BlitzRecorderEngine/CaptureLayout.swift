import Foundation

public enum RecordingState: Equatable, Sendable {
    case idle
    case starting
    case recording
    case paused
    case finishing

    public var allowsWindowClose: Bool {
        self == .idle
    }

    /// A take that quitting would cut short. A take being saved is not one: quitting waits for the save.
    public var endsOnQuit: Bool {
        self == .starting || self == .recording || self == .paused
    }
}

public enum CaptureLayout: String, CaseIterable, Codable, Hashable, Sendable {
    case vertical = "Shorts 9:16"
    case horizontal = "YouTube 16:9"
    case square = "Square 1:1"

    public var aspectRatio: Double {
        switch self {
        case .vertical:
            return 9.0 / 16.0
        case .horizontal:
            return 16.0 / 9.0
        case .square:
            return 1.0
        }
    }
}

public enum CaptureSource: String, CaseIterable, Codable, Hashable, Sendable {
    case screen = "Screen"
    case camera = "Camera"
    case systemAudio = "System Audio"
    case microphone = "Microphone"
}

public enum SceneLayerKind: String, CaseIterable, Codable, Hashable, Sendable {
    case screen = "Screen"
    case camera = "Camera"
    /// A second camera shown next to the first, in two-camera layouts only. Never saved in `layerOrder`:
    /// it always sits right above `.camera`, so builds without it still read every saved layout.
    case secondCamera = "Second Camera"

    /// The kinds a saved `layerOrder` lists.
    public static let persistedOrderKinds: [SceneLayerKind] = [.screen, .camera]

    public var isCamera: Bool { self != .screen }
}

public struct VideoSafeZoneMargins: Equatable, Sendable {
    public let top: Double
    public let bottom: Double
    public let left: Double
    public let right: Double

    public init(topPixels: Double, bottomPixels: Double, leftPixels: Double, rightPixels: Double) {
        top = topPixels / 1920.0
        bottom = bottomPixels / 1920.0
        left = leftPixels / 1080.0
        right = rightPixels / 1080.0
    }
}

public enum SocialVideoSafeZone: String, CaseIterable, Codable, Sendable {
    case none = "none"
    case tiktok = "tiktok"
    case instagramReels = "instagramReels"
    case facebookReels = "facebookReels"
    case youtubeShorts = "youtubeShorts"
    case crossPost = "crossPost"

    public var displayName: String {
        switch self {
        case .none: return "None"
        case .tiktok: return "TikTok"
        case .instagramReels: return "Instagram Reels"
        case .facebookReels: return "Facebook Reels"
        case .youtubeShorts: return "YouTube Shorts"
        case .crossPost: return "Cross-post"
        }
    }

    public var subtitle: String {
        switch self {
        case .none: return "No safe-area overlay"
        case .tiktok: return "Side actions, bottom CTA"
        case .instagramReels: return "Right rail, caption space"
        case .facebookReels: return "Reels action column"
        case .youtubeShorts: return "Bottom CTA, right rail"
        case .crossPost: return "Strictest of all platforms"
        }
    }

    public var margins: VideoSafeZoneMargins? {
        switch self {
        case .none:
            return nil
        case .tiktok:
            return VideoSafeZoneMargins(topPixels: 200, bottomPixels: 370, leftPixels: 60, rightPixels: 180)
        case .instagramReels:
            return VideoSafeZoneMargins(topPixels: 220, bottomPixels: 340, leftPixels: 60, rightPixels: 120)
        case .facebookReels:
            return VideoSafeZoneMargins(topPixels: 180, bottomPixels: 340, leftPixels: 60, rightPixels: 160)
        case .youtubeShorts:
            return VideoSafeZoneMargins(topPixels: 180, bottomPixels: 390, leftPixels: 60, rightPixels: 120)
        case .crossPost:
            return VideoSafeZoneMargins(topPixels: 220, bottomPixels: 390, leftPixels: 60, rightPixels: 180)
        }
    }
}
