import Foundation

enum EditorInspectorTab: String, CaseIterable {
    case cameras = "Cameras"
    case layout = "Layout"
    case color = "Color"
    case text = "Text"
    case captions = "Captions"
    case zoom = "Motion"
    case silence = "Silence"
    case mistakes = "Mistakes"
    case privacy = "Privacy"
    case audio = "Audio"

    static let tools: [Self] = [.layout, .zoom, .text, .silence, .audio, .privacy]

    var tool: Self {
        switch self {
        case .color: .layout
        case .captions: .text
        case .mistakes: .silence
        default: self
        }
    }

    var toolName: String { tool == .silence ? "Cleanup" : tool.rawValue }

    var sections: [Self] {
        switch tool {
        case .layout: [.layout, .color]
        case .text: [.text, .captions]
        case .silence: [.silence, .mistakes]
        default: [self]
        }
    }

    var detail: String {
        switch self {
        case .captions: "Turn what you say into captions, made on this Mac."
        case .cameras: "Pick the shot from the playhead on, and whose sound plays."
        case .audio: "Set volumes, clean up your voice and add music."
        case .color: "Choose a look, compare before and after, then fine-tune."
        case .layout: "Hover over a look to preview it while paused. Click to apply it to this part."
        case .text: "Add titles and callouts on top of your video."
        case .privacy: "Hide emails, passwords and anything else viewers shouldn't see."
        case .mistakes: "Cut lines said twice, filler words and sounds without words."
        case .silence: "Cut the long pauses between phrases."
        case .zoom: "Zoom in on what matters and keep the cursor easy to follow."
        }
    }

    var systemImage: String {
        switch self {
        case .cameras: return BlitzSymbols.camera
        case .layout: return BlitzSymbols.layout
        case .color: return "camera.filters"
        case .text: return "textformat"
        case .captions: return "captions.bubble"
        case .zoom: return "cursorarrow.motionlines"
        case .silence: return "waveform.badge.minus"
        case .mistakes: return "text.badge.xmark"
        case .privacy: return "eye.slash"
        case .audio: return BlitzSymbols.systemAudio
        }
    }
}

struct EditorExportPresetRequest {
    let preset: ExportPerformancePreset
    let project: RecordingProject
}

enum EditorCameraInsetControlChange {
    case alignment(CameraInsetAlignment)
    case shape(CameraInsetShape)
    case size(CGFloat)
}

enum EditorScenePresetSourceCorrection {
    static func correction(for preset: ScenePreset) -> RecordingProjectSceneCorrection? {
        switch preset {
        case .screenFullscreen:
            return .screenOnly
        case .webcamFullscreen:
            return .cameraOnly
        default:
            return nil
        }
    }
}
