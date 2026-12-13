import BlitzRecorderDomain
import Foundation

extension MacProject {
    struct Update {
        let scene: Fields
        let extras: Fields
        let cuts: [Fields]
        let captions: Fields?
        let zoomEvents: [Fields]
    }

    func updatedEvents(_ edit: Update) -> [Fields] {
        let segments = edit.extras["segments"] as? [Fields] ?? []
        var first = edit.scene
        for key in ["pauseMessage", "cameraAngle", "secondCameraAngle"] { first[key] = edit.extras[key] }
        let parts: [Fields] = [["time": 0.0, "layout": first]] + segments
        return parts.compactMap { part in
            guard let time = part["time"] as? Double, let changes = part["layout"] as? Fields,
                  var event = events.last(where: { ($0["time"] as? Double ?? 0) <= time }) ?? events.first,
                  var scene = event["scene"] as? Fields else { return nil }
            let values = edit.scene.merging(changes) { _, value in value }
            if let transition = part["transition"] as? Fields {
                event["transition"] = transition
            } else if event["time"] as? Double != time {
                event["transition"] = ["curve": "linear", "duration": 0.0] as Fields
            }
            event["time"] = time
            var layout = scene["sceneLayout"] as? Fields ?? [:]
            var enabled = (scene["enabledSources"] as? [String] ?? []).filter { !sourceNames.contains($0) }
            var opacity = scene["sourceOpacities"] as? [String: Double] ?? [:]
            for name in sourceNames {
                let key = name.lowercased()
                if values[key + "Enabled"] as? Bool == true { enabled.append(name) }
                if let level = values[key + "Opacity"] as? Double { opacity[name] = level }
                guard let frame = values[key + "Frame"] as? Fields else { continue }
                layout[key + "Frame"] = Self.flipLayer(frame)
                let edge = min((values["canvasWidth"] as? Double ?? 1920) * (frame["width"] as? Double ?? 1),
                               (values["canvasHeight"] as? Double ?? 1080) * (frame["height"] as? Double ?? 1))
                if let radius = values[key + "CornerRadius"] as? Double, edge > 0 { scene[key + "CornerRadius"] = radius / edge }
            }
            if let order = values["layerOrder"] as? [String] {
                let other = (layout["layerOrder"] as? [String] ?? []).filter { !sourceNames.contains($0) }
                layout["layerOrder"] = order.map(\.capitalized).filter(sourceNames.contains) + other
            }
            let cutout = values["cameraCutoutEnabled"] as? Bool ?? edit.extras["cameraCutoutEnabled"] as? Bool ?? false
            layout["cameraMask"] = cutout ? "popout" : values["cameraShape"]
            layout["cameraCutoutEnabled"] = cutout ? true : nil
            let primary = values["cameraAngle"] as? Int ?? edit.extras["cameraAngle"] as? Int ?? 1
            let secondary = values["secondCameraAngle"] as? Int ?? edit.extras["secondCameraAngle"] as? Int ?? 2
            let pair = values["secondCameraEnabled"] as? Bool == true
            scene["cameraFeed"] = primary == 1 ? nil : CameraFeed.role(primary)
            scene["secondCameraFeed"] = pair ? CameraFeed.role(secondary) : nil
            layout["secondCameraFrame"] = pair ? Self.flipLayer(values["secondCameraFrame"]) : nil
            if let message = changes["pauseMessage"] as? String, !message.isEmpty {
                scene["pauseMessage"] = message
                enabled.removeAll { sourceNames.contains($0) }
            } else {
                scene.removeValue(forKey: "pauseMessage")
            }
            scene["sceneLayout"] = layout
            scene["enabledSources"] = enabled
            scene["sourceOpacities"] = opacity
            let previous = scene["canvasBackgroundStyle"] as? String ?? ""
            let backdrop = changes["backdrop"] as? String ?? edit.extras["backdrop"] as? String
            if let backdrop, DesktopBackground.code(backdrop) != nil || ProjectBackgroundImage(backdrop) != nil {
                scene["canvasBackgroundStyle"] = backdrop
            } else if let color = values["backgroundStyle"] as? String, (backgrounds[previous] ?? "midnight") != color {
                scene["canvasBackgroundStyle"] = ["obsidian": "graphite", "darkSlate": "slate", "emeraldMesh": "aurora"][color] ?? color
            }
            let motion = changes["backgroundAnimated"] as? Bool ?? edit.extras["backgroundAnimated"] as? Bool ?? false
            if let key = scene["canvasBackgroundStyle"] as? String, let code = DesktopBackground.code(key) {
                scene["canvasBackgroundAnimated"] = motion && DesktopBackground.animated(code)
            } else if backdrop?.hasPrefix("image:") == true {
                scene["canvasBackgroundAnimated"] = false
            }
            for key in copiedKeys where values[key] != nil { scene[key] = Self.mappedProperty(.init(key: key, value: values[key])) }
            event["scene"] = scene
            return event
        }
    }

    private func updatedMask(_ mask: Fields) throws -> Fields {
        guard let source = mask["source"] as? String, ["screen", "camera"].contains(source),
              let x = mask["x"] as? Double, let y = mask["y"] as? Double,
              let width = mask["width"] as? Double, let height = mask["height"] as? Double else {
            throw DesktopError.invalid("Choose Screen or Camera for each privacy mask before saving a Mac project.")
        }
        let id = (mask["id"] as? String).flatMap(UUID.init(uuidString:))?.uuidString ?? UUID().uuidString
        let old = (timeline["privacyMasks"] as? [Fields] ?? []).first { ($0["id"] as? String)?.uppercased() == id }
        let end = mask["end"] as? Double ?? 0
        var record = old ?? [:]
        record["id"] = id
        record["source"] = source.capitalized
        record["frame"] = [[x, y], [min(width, 1 - x), min(height, 1 - y)]]
        record["start"] = mask["start"] as? Double ?? 0
        record["end"] = end > 0 ? end : Double.greatestFiniteMagnitude
        record["style"] = mask["style"] as? String == "blur" ? "Blur" : "Cover"
        return record
    }

    private func updatedZoom(_ edit: Update) -> Fields {
        var zoom = timeline["zoom"] as? Fields ?? [:]
        let original = Self.windows(for: zoom["keyframes"] as? [Fields] ?? [])
        let manual = edit.extras["manualZoom"] as? [Fields] ?? []
        let auto = (edit.scene["renderSettings"] as? Fields)?["autoZoom"] as? Bool ?? false
        let isEnabled = edit.extras["zoomEnabled"] as? Bool ?? true
        if let frames = edit.extras["zoomKeyframes"] as? [Fields] {
            if !(frames as NSArray).isEqual(to: zoom["keyframes"] as? [Fields] ?? []) {
                zoom["generatedFromCursor"] = false
                zoom["keyframes"] = frames
                let peak = frames.compactMap { $0["amount"] as? Double }.max() ?? 0
                zoom["intensity"] = 1 / (1 - min(0.75, max(0, peak)))
            }
            zoom["isEnabled"] = isEnabled
            zoom["keyframes"] = zoom["keyframes"] ?? [Fields]()
            zoom["intensity"] = zoom["intensity"] ?? 1.7
            zoom["generatedFromCursor"] = zoom["generatedFromCursor"] ?? false
            return zoom
        }
        if !auto && (manual as NSArray).isEqual(to: original) && !zoom.isEmpty {
            zoom["isEnabled"] = isEnabled
            return zoom
        }
        let changes = auto && isEnabled ? edit.zoomEvents : manual
        var keys: [Fields] = []
        for event in changes {
            let scale = event["targetScale"] as? Double ?? 1
            let crop = min(0.75, max(0, 1 - 1 / max(1, scale)))
            func position(_ key: String) -> Double {
                guard crop > 0 else { return 0 }
                return min(1, max(-1, ((event[key] as? Double ?? 0.5) - 0.5) * 2 / crop))
            }
            let target = ["x": position("centerX"), "y": position("centerY")]
            for field in ["startTime", "peakStart", "peakEnd", "endTime"] {
                guard let time = event[field] as? Double else { continue }
                let amount = field.hasPrefix("peak") ? crop : 0
                keys.append(["id": UUID().uuidString, "time": time, "amount": amount,
                             "position": target, "easing": "easeInOut"])
            }
        }
        zoom["keyframes"] = keys.sorted { ($0["time"] as? Double ?? 0) < ($1["time"] as? Double ?? 0) }
        zoom["isEnabled"] = isEnabled
        zoom["generatedFromCursor"] = auto
        zoom["intensity"] = ["subtle": 1.4, "medium": 1.7, "strong": 2.2][edit.extras["strength"] as? String ?? ""] ?? 1.7
        return zoom
    }

    func changesForCurrent(_ edit: Update) throws -> Fields {
        var next = timeline
        next.removeValue(forKey: "outputVariants")
        next.removeValue(forKey: "activeOutputLayout")
        let extras = edit.extras
        next["cuts"] = edit.cuts.map { cut in
            var item = cut
            item["enabled"] = item.removeValue(forKey: "isEnabled") ?? true
            return item
        }
        if let titles = extras["textOverlays"] as? [Fields] { next["textOverlays"] = titles }
        if let captions = edit.captions { next["captions"] = captions }
        if let masks = extras["masks"] as? [Fields] { next["privacyMasks"] = try masks.map(updatedMask) }
        if var browser = extras["browserPrivacy"] as? Fields, var options = browser["options"] as? Fields {
            options["extraHeight"] = options["extraHeight"] ?? 0
            options["bookmarks"] = options["bookmarks"] ?? false
            browser["options"] = options
            browser["samples"] = browser["samples"] ?? [Fields]()
            next["chromePrivacy"] = browser
        }
        if extras["cameraGrades"] != nil {
            next["cameraGrades"] = try DesktopBridge.object(DesktopGrade.settings(extras))
        } else if let values = edit.scene["renderSettings"] as? Fields {
            var grades = next["cameraGrades"] as? [String: Fields] ?? [:]
            let key = grades["Camera"] != nil ? "Camera" : "camera"
            var grade = grades[key] ?? [:]
            for property in ["exposure", "contrast", "saturation", "warmth"] {
                if let value = values["cam" + property.capitalized] as? Double,
                   value != 0 || grade[property] != nil { grade[property] = value }
            }
            if !grade.isEmpty {
                grades[key] = grade
                next["cameraGrades"] = grades
            }
        }
        if var cursor = extras["cursor"] as? Fields {
            cursor["scale"] = cursor.removeValue(forKey: "cursorScale") ?? 1.5
            cursor["smoothed"] = cursor["smoothed"] ?? true
            cursor["emphasizesClicks"] = cursor["emphasizesClicks"] ?? true
            next["cursorStyle"] = cursor
        }
        next["zoom"] = updatedZoom(edit)
        next["cameraFollowsZoom"] = extras["smartCamera"]
        if let voice = try DesktopScene.voiceCleanup(extras) { next["voiceCleanup"] = voice }
        let recordedTimes = Set(events.compactMap { $0["time"] as? Double })
        let originalSplits = Set(timeline["videoSplits"] as? [Double] ?? [])
        next["videoSplits"] = (extras["segments"] as? [Fields] ?? []).compactMap { $0["time"] as? Double }
            .filter { originalSplits.contains($0) || !recordedTimes.contains($0) }
        var state = editor
        var levels = state["audioLevels"] as? Fields ?? [:]
        var muted = state["mutedAudioSources"] as? [String] ?? []
        for (key, name) in [("microphone", "Microphone"), ("systemAudio", "System Audio")] {
            guard let volume = extras[key + "Volume"] as? Double else { continue }
            muted.removeAll { $0 == name }
            if volume == 0 {
                muted.append(name)
                if let level = (extras["unmutedVolumes"] as? Fields)?[key] as? Double, level > 0, level <= 2 {
                    levels[key] = level
                }
            } else {
                levels[key] = volume
            }
        }
        if extras["audioRegions"] != nil { levels["regions"] = try DesktopScene.audioRegions(extras) }
        state["audioLevels"] = levels
        state["mutedAudioSources"] = muted
        state["hiddenVideoSources"] = extras["hiddenVideoSources"] as? [String] ?? state["hiddenVideoSources"] as? [String] ?? []
        var updatedSettings = settings
        if let quality = extras["recordingQuality"] as? Fields,
           let edge = quality["edge"] as? Int, [720, 1080, 1440, 2160].contains(edge) {
            updatedSettings["outputResolution"] = edge == 2160 ? "4K" : "\(edge)p"
        }
        let width = edit.scene["canvasWidth"] as? Int ?? dimensions.width
        let height = edit.scene["canvasHeight"] as? Int ?? dimensions.height
        if let options = extras["exportRecipe"] as? Fields {
            let config = edit.scene["renderSettings"] as? Fields ?? [:]
            let edge = config["exportHeight"] as? Int ?? 0
            let scale = edge == 0 ? 1 : Double(edge) / Double(max(1, min(width, height)))
            let output = DesktopExport(width: Int((Double(width) * scale).rounded()),
                                       height: Int((Double(height) * scale).rounded()),
                                       fps: config["exportFps"] as? Int ?? 30, settings: options, duration: 0)
            if options["changed"] as? Bool == true {
                state["exportRecipe"] = output.recipe
            }
            if options["changed"] as? Bool == true || extras["recordingQuality"] != nil {
                updatedSettings["outputVideoFormat"] = output.format
                updatedSettings["audioQuality"] = output.audioQuality
            }
        }
        updatedSettings["layout"] = height > width ? "Shorts 9:16" : width > height ? "YouTube 16:9" : "Square 1:1"
        return ["timelineEdits": next, "editorState": state, "settings": updatedSettings,
                "sceneEvents": updatedEvents(edit), "updatedAt": ISO8601DateFormatter().string(from: Date())]
    }
}
