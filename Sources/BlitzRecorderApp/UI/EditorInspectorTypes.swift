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
    case exports = "Export"
    case blitzReels = "BlitzReels"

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
        case .exports: return BlitzSymbols.export
        case .blitzReels: return "wand.and.sparkles"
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
