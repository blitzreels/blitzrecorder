import BlitzRecorderDomain
import Foundation

enum DesktopScene {
    static func cameraHeadroom(_ scene: PortableSceneSnapshot) -> Double {
        guard scene.cameraShape == .popout else { return 0 }
        let camera = scene.cameraFrame
        let overlap = scene.screenFrame.y + scene.screenFrame.height - camera.y
        guard scene.screenEnabled, camera.height > 0, abs(camera.x) < 0.001,
              abs(camera.width - 1) < 0.001, abs(camera.y + camera.height - 1) < 0.001,
              overlap > 0, overlap < camera.height else { return 0.2 }
        return max(0.1, min(0.45, overlap / camera.height))
    }

    static func voiceCleanup(_ extras: Fields) throws -> Fields? {
        guard extras["voiceCleanup"] != nil else { return nil }
        guard var settings = extras["voiceCleanup"] as? Fields,
              let strength = settings["strength"] as? Double, (0...1).contains(strength),
              settings["isEnabled"] is Bool, settings["normalizesSpeech"] is Bool,
              settings["ducksMusic"] is Bool else {
            throw DesktopError.invalid("Check the microphone cleanup settings.")
        }
        let method = settings["method"] as? String ?? "noiseFilter"
        guard ["noiseFilter", "voiceIsolation"].contains(method) else {
            throw DesktopError.invalid("This microphone cleanup method is unavailable.")
        }
        settings["method"] = method
        settings["enhancesVoice"] = settings["enhancesVoice"] as? Bool ?? false
        return settings
    }

    static func audioRegions(_ extras: Fields) throws -> [Fields] {
        guard extras["audioRegions"] != nil else { return [] }
        guard let input = extras["audioRegions"] as? [Fields] else {
            throw DesktopError.invalid("Could not read the audio volume changes.")
        }
        let ordered = input.sorted { ($0["start"] as? Double ?? 0) < ($1["start"] as? Double ?? 0) }
        var ends: [String: Double] = [:]
        for region in ordered {
            guard let source = region["source"] as? String, ["Microphone", "System Audio"].contains(source),
                  let start = region["start"] as? Double, start.isFinite, start >= (ends[source] ?? 0) - 0.000001,
                  let end = region["end"] as? Double, end > start, end <= 864000,
                  let volume = region["volume"] as? Double, (0...1).contains(volume) else {
                throw DesktopError.invalid("Check the range and level of each audio volume change.")
            }
            ends[source] = end
        }
        return ordered
    }

    static func privacyMasks(_ extras: Fields) throws -> [Fields] {
        guard extras["masks"] != nil else { return [] }
        guard let masks = extras["masks"] as? [Fields] else {
            throw DesktopError.invalid("Could not read the recording’s privacy masks.")
        }
        for mask in masks {
            let start = mask["start"] as? Double ?? 0
            let end = mask["end"] as? Double ?? 0
            guard let x = mask["x"] as? Double, x >= 0, x < 1,
                  let y = mask["y"] as? Double, y >= 0, y < 1,
                  let width = mask["width"] as? Double, width > 0, width <= 1,
                  let height = mask["height"] as? Double, height > 0, height <= 1,
                  start >= 0, end == 0 || end > start,
                  ["canvas", "screen", "camera"].contains(mask["source"] as? String ?? "canvas"),
                  ["cover", "blur"].contains(mask["style"] as? String ?? "cover") else {
                throw DesktopError.invalid("Check the position and duration of the privacy masks.")
            }
        }
        return masks
    }

    private static func browserMask(_ extras: Fields) throws -> [Fields] {
        guard let browser = extras["browserPrivacy"] as? Fields, let options = browser["options"] as? Fields,
              options["enabled"] as? Bool == true else { return [] }
        let samples = browser["samples"] as? [Fields] ?? []
        let parts = options["bookmarks"] as? Bool == true ? 112.0 : 78.0
        let height = parts * max(0.25, 1 + (options["extraHeight"] as? Double ?? 0) / 80)
        var depth = samples.isEmpty ? height / 1000 : 0
        for record in samples {
            guard let h = record["height"] as? Double, h > 0, let crop = record["crop"] as? [[Double]],
                  crop.count == 2, crop.allSatisfy({ $0.count == 2 }), crop[1][1] > 0 else {
                throw DesktopError.invalid("Could not read the recorded browser toolbar area.")
            }
            depth = max(depth, (height / h - crop[0][1]) / crop[1][1])
        }
        guard depth > 0 else { return [] }
        return [["source": "screen", "style": "blur", "x": 0.0, "y": 0.0, "width": 1.0, "height": min(1, depth)]]
    }

    static func zoomKeyframes(_ extras: Fields) throws -> [Fields] {
        guard extras["zoomKeyframes"] != nil else { return [] }
        guard let frames = extras["zoomKeyframes"] as? [Fields] else {
            throw DesktopError.invalid("Could not read the screen zoom track.")
        }
        var previous = 0.0
        for key in frames {
            guard let time = key["time"] as? Double, time >= previous, time <= 86400,
                  let amount = key["amount"] as? Double, (0...0.75).contains(amount),
                  let center = key["position"] as? [String: Double],
                  let x = center["x"], let y = center["y"], abs(x) <= 1, abs(y) <= 1,
                  let curve = key["easing"] as? String, ["linear", "easeInOut"].contains(curve) else {
                throw DesktopError.invalid("Could not read a zoom keyframe. Check the time, amount and position.")
            }
            previous = time
        }
        return frames
    }

    static func resolve(_ request: Fields) throws -> Fields {
        guard let raw = request["scene"] as? Fields else { throw DesktopError.invalid("Missing scene layout.") }
        let scene: PortableSceneSnapshot = try DesktopBridge.decode(raw)
        let extras = request["extras"] as? Fields ?? [:]
        let inputs = request["inputs"] as? [String: Fields] ?? [:]
        let aspectsByRole = inputs.compactMapValues { video -> Double? in
            guard let width = video["width"] as? Double, let height = video["height"] as? Double,
                  width > 0, height > 0 else { return nil }
            return width / height
        }
        let height = request["exporting"] as? Bool == true ? scene.renderSettings?.exportHeight ?? 0 : 0
        guard (2...8192).contains(scene.canvasWidth), (2...8192).contains(scene.canvasHeight),
              (0...4320).contains(height) else { throw DesktopError.invalid("Invalid video dimensions.") }
        let scale = height > 0 ? Double(height) / Double(min(scene.canvasWidth, scene.canvasHeight)) : 1
        let widthPx = 2 * Int((Double(scene.canvasWidth) * scale / 2).rounded())
        let heightPx = 2 * Int((Double(scene.canvasHeight) * scale / 2).rounded())
        guard (2...8192).contains(widthPx), (2...8192).contains(heightPx) else {
            throw DesktopError.invalid("Choose a smaller resolution.")
        }
        var common = raw["renderSettings"] as? Fields ?? [:]
        let fps = common["exportFps"] as? Int ?? 30
        guard [24, 30, 60].contains(fps) else { throw DesktopError.invalid("Choose a supported frame rate.") }
        let profile = DesktopExport(width: widthPx, height: heightPx, fps: fps,
                                     settings: extras["exportRecipe"] as? Fields ?? [:],
                                     duration: request["editedDuration"] as? Double ?? 0)
        common["videoBitrate"] = profile.bitrate
        common["videoCodec"] = profile.codec
        common["exportSpeed"] = profile.playbackRate
        common["audioBitrate"] = profile.audioBitrate
        common["outputFormat"] = profile.format
        common["estimateMB"] = profile.summary["estimateMB"]
        common["canvasWidth"] = widthPx
        common["canvasHeight"] = heightPx
        let backdrop = extras["backdrop"] as? String
        common["smartCamera"] = extras["smartCamera"] as? Bool ?? false
        let looks = try DesktopColor.shared.paths(extras)
        if extras["cameraGrades"] != nil {
            for field in ["camExposure", "camContrast", "camWarmth", "camSaturation"] { common[field] = 0.0 }
        }
        let keys = try zoomKeyframes(extras)
        let enabled = extras["zoomEnabled"] as? Bool ?? true
        let events = keys.isEmpty ? request["zoomEvents"] as? [Fields] ?? [] : MacProject.windows(for: keys)
        common["zoomEvents"] = enabled ? events : []
        common["zoomKeyframes"] = enabled ? keys : []

        func layout(_ snapshot: PortableSceneSnapshot, backdrop: String?, selection: Fields) throws -> Fields {
            let message = selection["pauseMessage"] as? String
            let primary = selection["cameraAngle"] as? Int ?? extras["cameraAngle"] as? Int ?? 1
            let secondary = selection["secondCameraAngle"] as? Int ?? extras["secondCameraAngle"] as? Int ?? 2
            guard (1...99999).contains(primary), (1...99999).contains(secondary),
                  !snapshot.secondCameraEnabled || primary != secondary else {
                throw DesktopError.invalid("Choose a different camera for each angle.")
            }
            var aspects: [PortableLayerKind: Double] = [:]
            aspects[.screen] = aspectsByRole["screen"]
            aspects[.camera] = aspectsByRole[CameraFeed.role(primary)]
            aspects[.secondCamera] = aspectsByRole[CameraFeed.role(secondary)]
            let hidden = extras["hiddenVideoSources"] as? [String] ?? []
            var visible = snapshot
            if hidden.contains("Screen") { visible.screenEnabled = false }
            if hidden.contains("Camera") { visible.cameraEnabled = false }
            if hidden.contains("Second Camera") { visible.secondCameraEnabled = false }
            let resolved = PortableSceneResolver.resolve(scene: visible, sourceAspects: aspects, origin: .upperLeft)
            var style = common
            style["layerOrder"] = resolved.layers.map { $0.kind.rawValue }
            let motion = selection["backgroundAnimated"] as? Bool ?? extras["backgroundAnimated"] as? Bool ?? false
            style["backgroundStyle"] = DesktopBackground.resolve(backdrop, fallback: snapshot.backgroundStyle, motion: motion)
            if let backdrop, backdrop.hasPrefix("image:") {
                if let asset = DesktopImages.library.find(backdrop, directory: request["directory"] as? String) {
                    style["backgroundImage"] = asset.path
                    style["backgroundBlur"] = asset.blur
                } else if request["exporting"] as? Bool == true {
                    throw DesktopError.invalid("A background image is missing. Choose another image in Layout before exporting.")
                } else {
                    style["backgroundStyle"] = 0
                    style["backgroundMissing"] = true
                }
            }
            style["screenEnabled"] = false
            style["cameraEnabled"] = false
            style["secondCameraEnabled"] = false
            style["cameraAngle"] = primary
            style["secondCameraAngle"] = secondary
            style["cameraLook"] = looks[CameraFeed.role(primary)]
            style["secondCameraLook"] = looks[CameraFeed.role(secondary)]
            if let message, !message.isEmpty {
                style["pauseMessage"] = message
                style["layerOrder"] = [String]()
                return style
            }
            for layer in resolved.layers {
                let key = layer.kind.rawValue
                style[key + "Enabled"] = true
                style[key + "X"] = layer.normalizedTarget.x
                style[key + "Y"] = layer.normalizedTarget.y
                style[key + "W"] = layer.normalizedTarget.width
                style[key + "H"] = layer.normalizedTarget.height
                style[key + "CornerRadius"] = scale * layer.cornerRadiusPixels
                style[key + "ShadowEnabled"] = layer.shadowEnabled
                style[key + "Opacity"] = layer.opacity
                if aspects[layer.kind] != nil {
                    style[key + "UV"] = ["x": layer.sourceUV.x, "y": layer.sourceUV.y,
                                         "width": layer.sourceUV.width, "height": layer.sourceUV.height]
                }
                if layer.kind == .camera {
                    let cutout = selection["cameraCutoutEnabled"] as? Bool ?? extras["cameraCutoutEnabled"] as? Bool ?? false
                    style["cameraShape"] = !cutout && layer.isCircular ? 1 : 0
                    style["cameraHeadroom"] = cutout ? 1 : cameraHeadroom(snapshot)
                }
            }
            return style
        }

        var style = try layout(scene, backdrop: backdrop, selection: extras)
        if let sections = extras["segments"] as? [Fields], !sections.isEmpty {
            var segments: [Fields] = [["time": 0.0, "style": style]]
            var previous: Double = 0
            for section in sections {
                guard let time = section["time"] as? Double, time >= previous,
                      let changes = section["layout"] as? Fields else {
                    throw DesktopError.invalid("Invalid scene marker.")
                }
                let next: PortableSceneSnapshot = try DesktopBridge.decode(raw.merging(changes) { _, value in value })
                if time == previous { segments.removeLast() }
                let selection = changes["backdrop"] as? String ?? (changes["backgroundStyle"] == nil ? backdrop : nil)
                let target = try layout(next, backdrop: selection, selection: changes)
                var item: Fields = ["time": time, "style": target]
                if let previous = segments.last, let effect = try DesktopTransition(section["transition"]) {
                    let source = try DesktopTransition.style(at: time, in: previous)
                    item["transition"] = effect.plan(from: source, to: target)
                }
                segments.append(item)
                previous = time
            }
            style["segments"] = segments
        }
        style["masks"] = try privacyMasks(extras) + browserMask(extras)
        if let track = extras["music"] as? Fields {
            style.merge(try DesktopMusic.render(request, track: track)) { _, value in value }
        }
        style["voiceCleanup"] = try voiceCleanup(extras)
        style["audioRegions"] = try audioRegions(extras)
        style["cursor"] = extras["cursor"] as? Fields ?? [:]
        for key in ["microphoneVolume", "systemAudioVolume"] {
            style[key] = min(2, max(0, extras[key] as? Double ?? 1))
        }
        return style
    }
}
