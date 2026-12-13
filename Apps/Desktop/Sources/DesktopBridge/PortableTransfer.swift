import Foundation

extension MacProject {
    static func transfer(_ edit: Update) throws -> Fields {
        let config = edit.scene["renderSettings"] as? Fields ?? [:]
        let fps = config["exportFps"] as? Int ?? 30
        let settings: Fields = [
            "layout": "YouTube 16:9", "outputResolution": "1080p", "outputVideoFormat": "mp4",
            "framesPerSecond": [24, 30, 60].contains(fps) ? fps : 30,
            "enabledSources": [String](), "hiddenSources": [String](),
            "canvasBackgroundAnimated": false, "canvasBackgroundStyle": "graphite", "canvasPadding": 0.04,
            "cameraContentMode": "fill", "cameraFramePadding": 0, "cameraShadowEnabled": true
        ]
        let initial: Fields = [
            "canvasBackgroundStyle": "graphite", "canvasBackgroundAnimated": false,
            "screenSourceGeometry": ["usesPickedContent": false], "cameraFramePadding": 0,
            "fillsCanvasWhenOnlyVideoSource": false
        ]
        let event: Fields = ["time": 0.0, "scene": initial, "transition": ["duration": 0.0, "curve": "linear"] as Fields]
        guard let template = MacProject(["settings": settings, "sceneEvents": [event]]) else {
            throw DesktopError.invalid("Could not prepare the project for Mac.")
        }
        let masks = edit.extras["masks"] as? [Fields] ?? []
        let supported = masks.filter { ["camera", "screen"].contains($0["source"] as? String ?? "canvas") }
        var values = edit.extras
        values["masks"] = supported
        var transfer = try template.changes(Update(scene: edit.scene, extras: values, cuts: edit.cuts,
                                                   captions: edit.captions, zoomEvents: edit.zoomEvents))
        transfer["version"] = 1
        transfer["hasCanvasMasks"] = supported.count != masks.count
        if let track = values["music"] as? Fields, let name = track["file"] as? String, DesktopMusic.name(name),
           var editor = transfer["editorState"] as? Fields {
            editor["backgroundMusicPath"] = name
            editor["backgroundMusicVolume"] = track["muted"] as? Bool == true ? 0.0 : track["volume"] as? Double ?? 0.18
            transfer["editorState"] = editor
        }
        if var defaults = transfer["settings"] as? Fields, let scenes = transfer["sceneEvents"] as? [Fields],
           let first = scenes.first?["scene"] as? Fields {
            for key in ["canvasPadding", "canvasBackgroundStyle", "canvasBackgroundAnimated", "screenContentMode", "cameraContentMode",
                        "screenCornerRadius", "cameraCornerRadius", "screenShadowEnabled", "cameraShadowEnabled"] {
                defaults[key] = first[key]
            }
            transfer["settings"] = defaults
        }
        if var timeline = transfer["timelineEdits"] as? Fields {
            timeline.removeValue(forKey: "cuts")
            timeline.removeValue(forKey: "captions")
            transfer["timelineEdits"] = timeline
        }
        return transfer
    }
}
