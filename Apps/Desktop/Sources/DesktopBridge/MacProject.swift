import BlitzRecorderDomain
import BlitzRecorderEngine
import Foundation

struct MacProject {
    let events: [Fields]
    let settings: Fields
    let timeline: Fields
    let editor: Fields
    let sourceNames = ["Screen", "Camera"]
    let copiedKeys = [
        "canvasPadding", "screenContentMode", "cameraContentMode", "screenShadowEnabled", "cameraShadowEnabled",
        "screenCropPosition", "cameraCropPosition", "screenCropAmount", "cameraCropAmount",
        "secondCameraCropAmount", "secondCameraCropPosition"
    ]
    let backgrounds = [
        "black": "black", "graphite": "obsidian", "slate": "darkSlate", "midnight": "midnight", "ocean": "midnight",
        "tide": "midnight", "aurora": "emeraldMesh", "emeraldMesh": "emeraldMesh", "obsidian": "obsidian"
    ]

    init?(_ state: Fields) {
        guard let scenes = state["sceneEvents"] as? [Fields], !scenes.isEmpty,
              let settings = state["settings"] as? Fields else { return nil }
        events = scenes.sorted { ($0["time"] as? Double ?? 0) < ($1["time"] as? Double ?? 0) }
        self.settings = settings
        timeline = state["timelineEdits"] as? Fields ?? [:]
        editor = state["editorState"] as? Fields ?? [:]
    }

    struct SceneProperty {
        let key: String
        let value: Any?
    }

    static func mappedProperty(_ input: SceneProperty) -> Any? {
        guard input.key.hasSuffix("CropPosition"), var point = input.value as? Fields,
              let y = point["y"] as? Double else { return input.value }
        point["y"] = -y
        return point
    }

    static func flipLayer(_ value: Any?) -> Fields? {
        guard var frame = value as? Fields, let top = frame["y"] as? Double,
              let height = frame["height"] as? Double else { return nil }
        let y = 1 - top - height
        frame["y"] = abs(y) < 1e-10 ? 0.0 : y
        return frame
    }

    var dimensions: (width: Int, height: Int) {
        let edge = ["720p": 720, "1080p": 1080, "1440p": 1440, "4K": 2160][settings["outputResolution"] as? String ?? ""] ?? 1080
        let wide = edge * 16 / 9
        switch settings["layout"] as? String {
        case "Shorts 9:16": return (edge, wide)
        case "Square 1:1": return (edge, edge)
        default: return (wide, edge)
        }
    }

    private func layerNames(_ scene: Fields) -> [String] {
        let layout = scene["sceneLayout"] as? Fields ?? [:]
        let order = (layout["layerOrder"] as? [String] ?? []).filter(sourceNames.contains)
        return order + sourceNames.filter { !order.contains($0) }
    }

    private func fields(_ scene: Fields) -> Fields {
        let layout = scene["sceneLayout"] as? Fields ?? [:]
        let enabled = scene["enabledSources"] as? [String] ?? sourceNames
        let opacity = scene["sourceOpacities"] as? [String: Double] ?? [:]
        let cutout = layout["cameraCutoutEnabled"] as? Bool == true
        let shape = cutout ? "rectangle" : (layout["cameraMask"] as? String ?? "rectangle")
        var result: Fields = ["layerOrder": layerNames(scene).map { $0.lowercased() },
                              "cameraShape": ["circle", "popout"].contains(shape) ? shape : "rectangle"]
        result["cameraCutoutEnabled"] = cutout
        result["pauseMessage"] = scene["pauseMessage"] as? String ?? ""
        result["cameraAngle"] = CameraFeed.number(scene["cameraFeed"]) ?? 1
        result["secondCameraAngle"] = CameraFeed.number(scene["secondCameraFeed"]) ?? 2
        result["secondCameraFrame"] = Self.flipLayer(layout["secondCameraFrame"])
        result["secondCameraEnabled"] = layout["secondCameraFrame"] != nil && enabled.contains("Camera")
        result["secondCameraOpacity"] = opacity["Camera"] ?? 1
        result["secondCameraCropAmount"] = ["x": 0.0, "y": 0.0]
        result["secondCameraCropPosition"] = ["x": 0.0, "y": 0.0]
        for name in sourceNames {
            let key = name.lowercased()
            result[key + "Enabled"] = enabled.contains(name)
            result[key + "Opacity"] = opacity[name] ?? 1
            if let frame = layout[key + "Frame"] as? Fields {
                result[key + "Frame"] = Self.flipLayer(frame)
                let shortEdge = min(Double(dimensions.width) * (frame["width"] as? Double ?? 1),
                                    Double(dimensions.height) * (frame["height"] as? Double ?? 1))
                if let radius = scene[key + "CornerRadius"] as? Double {
                    result[key + "CornerRadius"] = max(0, radius * shortEdge)
                }
            }
        }
        for key in copiedKeys where scene[key] != nil { result[key] = Self.mappedProperty(.init(key: key, value: scene[key])) }
        result["backgroundStyle"] = backgrounds[scene["canvasBackgroundStyle"] as? String ?? ""] ?? "midnight"
        result["backdrop"] = scene["canvasBackgroundStyle"]
        result["backgroundAnimated"] = scene["canvasBackgroundAnimated"] as? Bool ?? false
        return result
    }

    private func mask(_ record: Fields) throws -> Fields {
        guard let source = record["source"] as? String, sourceNames.contains(source),
              let frame = record["frame"] as? [[Double]], frame.count == 2, frame.allSatisfy({ $0.count == 2 }),
              let start = record["start"] as? Double, let end = record["end"] as? Double else {
            throw DesktopError.invalid("This recording has an unsupported privacy mask. Open it on Mac to review it.")
        }
        var result: Fields = ["source": source.lowercased(), "style": (record["style"] as? String ?? "Cover").lowercased(),
                              "x": frame[0][0], "y": frame[0][1], "width": frame[1][0], "height": frame[1][1],
                              "start": start, "end": end > 1e9 ? 0 : end]
        result["id"] = record["id"]
        return result
    }

    private func controls() throws -> Fields {
        let levels = editor["audioLevels"] as? Fields ?? [:]
        let muted = editor["mutedAudioSources"] as? [String] ?? []
        let zoom = timeline["zoom"] as? Fields ?? [:]
        let intensity = zoom["intensity"] as? Double ?? 1.7
        var extras: Fields = [
            "hiddenVideoSources": editor["hiddenVideoSources"] as? [String] ?? [],
            "unmutedVolumes": ["microphone": levels["microphone"] as? Double ?? 1.0,
                               "systemAudio": levels["systemAudio"] as? Double ?? 1.0],
            "microphoneVolume": muted.contains("Microphone") ? 0.0 : levels["microphone"] as? Double ?? 1.0,
            "systemAudioVolume": muted.contains("System Audio") ? 0.0 : levels["systemAudio"] as? Double ?? 1.0,
            "smartCamera": timeline["cameraFollowsZoom"] as? Bool ?? false,
            "strength": intensity < 1.55 ? "subtle" : intensity >= 1.95 ? "strong" : "medium",
            "zoomEnabled": zoom["isEnabled"] as? Bool ?? true,
            "textOverlays": timeline["textOverlays"] as? [Fields] ?? [],
            "manualZoom": Self.windows(for: zoom["keyframes"] as? [Fields] ?? [])
        ]
        if let frames = zoom["keyframes"] as? [Fields], !frames.isEmpty {
            extras["zoomKeyframes"] = frames
        }
        extras["voiceCleanup"] = try DesktopScene.voiceCleanup(timeline)
        if let regions = levels["regions"] {
            extras["audioRegions"] = try DesktopScene.audioRegions(["audioRegions": regions])
        }
        if let path = editor["backgroundMusicPath"] as? String, !path.isEmpty {
            let name = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? "Music"
            var track: Fields = ["title": name, "volume": editor["backgroundMusicVolume"] as? Double ?? 0.18]
            if DesktopMusic.name(name) { track["file"] = name }
            extras["music"] = track
        }
        if var cursor = timeline["cursorStyle"] as? Fields {
            cursor["cursorScale"] = cursor.removeValue(forKey: "scale")
            extras["cursor"] = cursor
        }
        if let masks = timeline["privacyMasks"] {
            guard let records = masks as? [Fields] else { throw DesktopError.invalid("Unable to read privacy masks.") }
            extras["masks"] = try records.map(mask)
        }
        if let chrome = timeline["chromePrivacy"] as? Fields {
            extras["browserPrivacy"] = chrome
        }
        _ = try DesktopScene.privacyMasks(extras)
        return extras
    }

    func importedCurrent() throws -> Fields {
        guard let initial = events.first?["scene"] as? Fields else {
            throw DesktopError.invalid("Could not read the initial scene.")
        }
        var first = fields(initial)
        var extras = try controls()
        var segments: [Fields] = []
        let splits = timeline["videoSplits"] as? [Double] ?? []
        let boundaries = Set(events.dropFirst().compactMap { $0["time"] as? Double } + splits).sorted()
        for time in boundaries where time > 0 {
            guard let event = events.last(where: { ($0["time"] as? Double ?? 0) <= time }),
                  let scene = event["scene"] as? Fields else { continue }
            let changes = fields(scene).filter { key, value in
                if copiedKeys.contains(key) || ["screenOpacity", "cameraOpacity", "secondCameraOpacity",
                    "pauseMessage", "backdrop", "backgroundAnimated", "backgroundStyle",
                    "screenCornerRadius", "screenShadowEnabled", "cameraCornerRadius", "cameraShadowEnabled",
                    "cameraAngle", "secondCameraAngle", "cameraCutoutEnabled", "secondCameraEnabled", "secondCameraFrame", "screenEnabled", "cameraEnabled", "screenFrame", "cameraFrame", "cameraShape", "layerOrder"].contains(key) {
                    return true
                }
                return !Self.same(value, as: first[key])
            }
            var segment: Fields = ["time": time, "layout": changes]
            if event["time"] as? Double == time, let effect = event["transition"] as? Fields,
               try DesktopTransition(effect) != nil { segment["transition"] = effect }
            segments.append(segment)
        }
        for key in ["pauseMessage", "cameraAngle", "secondCameraAngle", "cameraCutoutEnabled"] { extras[key] = first.removeValue(forKey: key) }
        extras["segments"] = segments
        extras["backdrop"] = first.removeValue(forKey: "backdrop")
        extras["backgroundAnimated"] = first.removeValue(forKey: "backgroundAnimated")
        first["canvasWidth"] = dimensions.width
        first["canvasHeight"] = dimensions.height
        let export = editor["exportRecipe"] as? Fields ?? [:]
        let fps = export["framesPerSecond"] as? Int ?? settings["framesPerSecond"] as? Int ?? 30
        var rendering: Fields = ["exportFps": [24, 30, 60].contains(fps) ? fps : 30]
        if let resolution = export["resolution"] as? String {
            rendering["exportHeight"] = ["720p": 720, "1080p": 1080, "1440p": 1440, "4K": 2160][resolution] ?? 0
        }
        var options: Fields = ["quality": DesktopExport.profile(export["quality"]),
                               "playbackRate": export["playbackRate"] as? Double ?? 1,
                               "preset": export["preset"] as? String ?? "custom",
                               "format": export["format"] as? String ?? settings["outputVideoFormat"] as? String ?? "mov",
                               "audioQuality": export["audioQuality"] as? String ?? settings["audioQuality"] as? String ?? "standard"]
        if let bytes = export["targetFileSize"] as? Double { options["targetMB"] = bytes / 1_000_000 }
        extras["exportRecipe"] = options
        if let grades = timeline["cameraGrades"] as? [String: Fields] {
            extras["cameraGrades"] = grades
            let grade = grades["camera"] ?? grades["Camera"] ?? [:]
            for property in ["exposure", "contrast", "saturation", "warmth"] {
                rendering["cam" + property.capitalized] = grade[property]
            }
        }
        var patch: Fields = ["scene": first, "renderSettings": rendering, "extras": extras]
        if let cuts = timeline["cuts"] as? [Fields] {
            patch["cuts"] = cuts.map { source in
                var item = source
                item["isEnabled"] = item.removeValue(forKey: "enabled") ?? true
                return item
            }
        }
        if let captions = timeline["captions"] as? Fields {
            let track: CaptionTrack = try DesktopBridge.decode(captions)
            patch["captions"] = try DesktopBridge.object(track)
        }
        return patch
    }

    private static func same(_ value: Any, as other: Any?) -> Bool {
        guard let other else { return false }
        return (value as? NSObject)?.isEqual(other) == true
    }

    static func windows(for keyframes: [Fields]) -> [Fields] {
        var result: [Fields] = []
        var start = 0.0, peakStart = 0.0, peakEnd = 0.0, amount = 0.0
        var center = [String: Double]()
        func append(until end: Double) {
            if amount <= 0 || end <= start { return }
            let crop = min(0.75, amount)
            func origin(_ axis: String) -> Double {
                0.5 + min(1, max(-1, center[axis] ?? 0)) * crop / 2
            }
            result.append(["startTime": start, "peakStart": peakStart, "peakEnd": peakEnd, "endTime": end,
                           "centerX": origin("x"), "centerY": origin("y"), "targetScale": 1 / (1 - crop)])
        }
        for key in keyframes {
            guard let time = key["time"] as? Double, time >= 0, let next = key["amount"] as? Double else { continue }
            if next <= 0.001 {
                append(until: time)
                start = time
                amount = 0
            } else if next >= amount {
                if next > amount { peakStart = time }
                peakEnd = time
                amount = next
                center = key["position"] as? [String: Double] ?? [:]
            }
        }
        if amount > 0 { append(until: peakEnd + 0.35) }
        return result
    }
}

enum CameraFeed {
    static func role(_ number: Int) -> String {
        number == 1 ? "camera" : "camera-\(number)"
    }

    static func number(_ value: Any?) -> Int? {
        guard let role = value as? String else { return nil }
        if role == "camera" { return 1 }
        guard role.hasPrefix("camera-"), let index = Int(role.dropFirst(7)),
              (2...99999).contains(index), self.role(index) == role else { return nil }
        return index
    }
}
