import BlitzRecorderDomain
import Foundation

enum DesktopScene {
    static func resolve(_ request: Fields) throws -> Fields {
        guard let raw = request["scene"] as? Fields else { throw DesktopError.invalid("Missing scene layout.") }
        let scene: PortableSceneSnapshot = try DesktopBridge.decode(raw)
        let extras = request["extras"] as? Fields ?? [:]
        let inputs = request["inputs"] as? [String: Fields] ?? [:]
        var aspects: [PortableLayerKind: Double] = [:]
        for (name, video) in inputs {
            if let kind = PortableLayerKind(rawValue: name),
               let width = video["width"] as? Double, let height = video["height"] as? Double,
               width > 0, height > 0 { aspects[kind] = width / height }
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
        let background: [PortableBackgroundStyle] = [.black, .obsidian, .darkSlate, .midnight, .emeraldMesh]
        var common = raw["renderSettings"] as? Fields ?? [:]
        common["canvasWidth"] = widthPx
        common["canvasHeight"] = heightPx
        common["backgroundStyle"] = background.firstIndex(of: scene.backgroundStyle) ?? 0
        common["smartCamera"] = extras["smartCamera"] as? Bool ?? false
        common["zoomEvents"] = request["zoomEvents"] as? [Fields] ?? []

        func layout(_ snapshot: PortableSceneSnapshot) -> Fields {
            let resolved = PortableSceneResolver.resolve(scene: snapshot, sourceAspects: aspects, origin: .upperLeft)
            var style = common
            style["screenEnabled"] = false
            style["cameraEnabled"] = false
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
                style[key + "UV"] = ["x": layer.sourceUV.x, "y": layer.sourceUV.y,
                                     "width": layer.sourceUV.width, "height": layer.sourceUV.height]
                if layer.kind == .camera { style["cameraShape"] = layer.isCircular ? 1 : 0 }
            }
            return style
        }

        var style = layout(scene)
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
                segments.append(["time": time, "style": layout(next)])
                previous = time
            }
            style["segments"] = segments
        }
        style["masks"] = extras["masks"] as? [Fields] ?? []
        style["cursor"] = extras["cursor"] as? Fields ?? [:]
        for key in ["microphoneVolume", "systemAudioVolume"] {
            style[key] = min(2, max(0, extras[key] as? Double ?? 1))
        }
        return style
    }
}
