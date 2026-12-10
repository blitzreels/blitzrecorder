import BlitzRecorderDomain
import Foundation

public enum ScenePreset: String, CaseIterable, Codable, Sendable {
    case stackedHalves = "Stacked"
    case screenTop50 = "Screen 50%"
    case screenTop70 = "Screen 70%"
    case screenFocus = "Screen Focus"
    case cameraInset = "Camera Inset"
    case cameraFocus = "Camera Focus"
    case webcamLeft = "Webcam Left"
    case cameraRight = "Camera Right"
    case equalSplit = "Equal Split"
    case screenInset = "Screen Inset"
    case screenFullscreen = "Screen Fullscreen"
    case webcamFullscreen = "Webcam Fullscreen"
    /// Camera 1 and Camera 2 side by side; offered once a second camera is added.
    case twoCameras = "Two Cameras"
    /// The screen with Camera 1 and Camera 2 next to it; offered once a second camera is added.
    case twoCamerasScreen = "Two Cameras + Screen"
    /// A message on the scene's background, no screen or camera: a pause during a recording or a LIVE.
    case pause = "Be right back"

    /// Presets that need a camera angle, and the scene names that need no "Camera N" numbering.
    public static let twoCameraPresets: [ScenePreset] = [.twoCameras, .twoCamerasScreen]

    public var needsSecondCamera: Bool { Self.twoCameraPresets.contains(self) }

    /// Presets older builds cannot decode, saved under a key they skip.
    public var needsNewerBuild: Bool { needsSecondCamera || self == .pause }

    public static var allCases: [ScenePreset] {
        [
            .screenTop50,
            .cameraInset,
            .webcamLeft,
            .cameraRight,
            .equalSplit,
            .screenFullscreen,
            .webcamFullscreen
        ]
    }

    public var detail: String {
        switch self {
        case .stackedHalves: return "Screen top"
        case .screenTop50: return "Screen 50%"
        case .screenTop70: return "Legacy split"
        case .screenFocus: return "Screen crop"
        case .cameraInset: return "Camera inset"
        case .cameraFocus: return "Speaker main"
        case .webcamLeft: return "Side by side"
        case .cameraRight: return "Camera right"
        case .equalSplit: return "Equal split"
        case .screenInset: return "Screen inset"
        case .screenFullscreen: return "Screen 100%"
        case .webcamFullscreen: return "Camera 100%"
        case .twoCameras: return "Two cameras"
        case .twoCamerasScreen: return "Screen + two cameras"
        case .pause: return "Pause screen"
        }
    }
}

public extension ScenePreset {
    static func defaultPreset(for layout: CaptureLayout) -> ScenePreset {
        switch layout {
        case .vertical:
            return .screenTop50
        case .horizontal, .square:
            return .webcamLeft
        }
    }

    var supportedLayouts: Set<CaptureLayout> {
        switch self {
        case .stackedHalves, .screenTop50, .screenTop70:
            return [.vertical]
        case .cameraInset, .screenInset, .screenFocus,
             .screenFullscreen, .webcamFullscreen, .twoCameras, .twoCamerasScreen, .pause:
            return [.vertical, .horizontal, .square]
        case .webcamLeft, .cameraRight, .equalSplit:
            return [.horizontal, .square]
        case .cameraFocus:
            return []
        }
    }

    func supports(_ layout: CaptureLayout) -> Bool {
        supportedLayouts.contains(layout)
    }

    var enablesScreenSource: Bool {
        true
    }

    var requiredVideoSources: Set<CaptureSource> {
        switch self {
        case .screenFullscreen: [.screen]
        case .webcamFullscreen, .twoCameras: [.camera]
        case .pause: []
        default: [.screen, .camera]
        }
    }

    /// Generates a portable upper-left scene snapshot for cross-platform compositors (e.g. Windows D3D11).
    func portableSnapshot(for layout: CaptureLayout) -> PortableSceneSnapshot {
        let (width, height): (Int, Int) = switch layout {
        case .vertical: (1080, 1920)
        case .horizontal: (1920, 1080)
        case .square: (1080, 1080)
        }
        var snapshot = PortableSceneSnapshot(canvasWidth: width, canvasHeight: height)
        switch self {
        case .screenFullscreen:
            snapshot.screenEnabled = true
            snapshot.cameraEnabled = false
            snapshot.screenFrame = .full
        case .webcamFullscreen:
            snapshot.screenEnabled = false
            snapshot.cameraEnabled = true
            snapshot.cameraFrame = .full
        case .webcamLeft:
            snapshot.screenEnabled = true
            snapshot.cameraEnabled = true
            snapshot.cameraFrame = NormalizedRect(x: 0, y: 0, width: 0.34, height: 1)
            snapshot.screenFrame = NormalizedRect(x: 0.36, y: 0, width: 0.64, height: 1)
        case .cameraRight:
            snapshot.screenEnabled = true
            snapshot.cameraEnabled = true
            snapshot.screenFrame = NormalizedRect(x: 0, y: 0, width: 0.64, height: 1)
            snapshot.cameraFrame = NormalizedRect(x: 0.66, y: 0, width: 0.34, height: 1)
        case .equalSplit:
            snapshot.screenEnabled = true
            snapshot.cameraEnabled = true
            snapshot.screenFrame = NormalizedRect(x: 0, y: 0, width: 0.49, height: 1)
            snapshot.cameraFrame = NormalizedRect(x: 0.51, y: 0, width: 0.49, height: 1)
        case .screenTop50, .stackedHalves:
            snapshot.screenEnabled = true
            snapshot.cameraEnabled = true
            snapshot.screenFrame = NormalizedRect(x: 0, y: 0, width: 1, height: 0.5)
            snapshot.cameraFrame = NormalizedRect(x: 0, y: 0.515, width: 1, height: 0.485)
        case .screenTop70:
            snapshot.screenEnabled = true
            snapshot.cameraEnabled = true
            snapshot.screenFrame = NormalizedRect(x: 0, y: 0, width: 1, height: 0.7)
            snapshot.cameraFrame = NormalizedRect(x: 0, y: 0.71, width: 1, height: 0.29)
        case .pause:
            snapshot.screenEnabled = false
            snapshot.cameraEnabled = false
        default:
            snapshot.screenEnabled = true
            snapshot.cameraEnabled = true
            snapshot.screenFrame = .full
            snapshot.cameraFrame = .cameraPip
        }
        return snapshot
    }
}
