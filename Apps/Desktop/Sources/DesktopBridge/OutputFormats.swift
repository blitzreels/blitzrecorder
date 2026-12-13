import BlitzRecorderEngine
import Foundation

extension MacProject {
    private static let formatExtras: Set<String> = [
        "pauseMessage", "cameraAngle", "secondCameraAngle", "cameraCutoutEnabled", "backdrop", "backgroundAnimated", "segments", "textOverlays"
    ]

    private struct Version {
        let layout: String
        let scenes: [Fields]
        let titles: [Fields]
    }

    private func version(_ version: Version) throws -> MacProject {
        var settings = self.settings
        settings["layout"] = version.layout
        var edits = timeline
        edits["textOverlays"] = version.titles
        edits.removeValue(forKey: "outputVariants")
        edits.removeValue(forKey: "activeOutputLayout")
        guard let project = MacProject([
            "settings": settings, "sceneEvents": version.scenes, "timelineEdits": edits, "editorState": editor
        ]) else {
            throw DesktopError.invalid("This output format has no scenes. Open the original recording on Mac.")
        }
        return project
    }

    private func storedVersions() throws -> [Version] {
        let variants = timeline["outputVariants"] as? [Fields] ?? []
        var layouts = Set([settings["layout"] as? String ?? "YouTube 16:9"])
        return try variants.map { row in
            guard let layout = row["layout"] as? String, CaptureLayout(rawValue: layout) != nil,
                  layouts.insert(layout).inserted, let scenes = row["scenes"] as? [Fields], !scenes.isEmpty else {
                throw DesktopError.invalid("This recording has an unsupported output format. Review the project on Mac.")
            }
            return Version(layout: layout, scenes: scenes, titles: row["textOverlays"] as? [Fields] ?? [])
        }
    }

    func imported() throws -> Fields {
        let original = settings["layout"] as? String ?? "YouTube 16:9"
        let active = timeline["activeOutputLayout"] as? String ?? original
        var current = try importedCurrent()
        let versions = try storedVersions()
        if versions.isEmpty && active == original { return current }
        var inactive: [Fields] = []
        struct Output {
            let layout: String
            let project: Fields

            var snapshot: Fields {
                let extras = project["extras"] as? Fields ?? [:]
                return ["layout": layout, "scene": project["scene"] as? Fields ?? [:],
                        "extras": extras.filter { MacProject.formatExtras.contains($0.key) }]
            }
        }
        if active != original {
            guard versions.contains(where: { $0.layout == active }) else {
                throw DesktopError.invalid("The selected output format is missing. Select a different format on Mac.")
            }
            inactive.append(Output(layout: original, project: current).snapshot)
        }
        for item in versions {
            let imported = try version(item).importedCurrent()
            if item.layout == active { current = imported }
            else { inactive.append(Output(layout: item.layout, project: imported).snapshot) }
        }
        var extras = current["extras"] as? Fields ?? [:]
        extras["outputFormats"] = ["original": original, "versions": inactive] as Fields
        current["extras"] = extras
        return current
    }

    private static func layout(_ scene: Fields) -> String? {
        guard let width = scene["canvasWidth"] as? Int, let height = scene["canvasHeight"] as? Int,
              width > 0, height > 0 else { return nil }
        return height > width ? "Shorts 9:16" : width > height ? "YouTube 16:9" : "Square 1:1"
    }

    func changes(_ edit: Update) throws -> Fields {
        guard let formats = edit.extras["outputFormats"] as? Fields else { return try changesForCurrent(edit) }
        guard let original = formats["original"] as? String, CaptureLayout(rawValue: original) != nil,
              let active = Self.layout(edit.scene), let versions = formats["versions"] as? [Fields], versions.count <= 2 else {
            throw DesktopError.invalid("Review the recording’s output formats before saving.")
        }
        var all = [active: edit]
        var order = [active]
        for item in versions {
            guard let name = item["layout"] as? String, all[name] == nil,
                  var scene = item["scene"] as? Fields, name == Self.layout(scene),
                  let local = item["extras"] as? Fields, let segments = local["segments"] as? [Fields],
                  local["textOverlays"] is [Fields] else {
                throw DesktopError.invalid("Check the scenes and titles in the other output formats.")
            }
            for part in segments { _ = try DesktopTransition(part["transition"]) }
            let extras = edit.extras.filter { !Self.formatExtras.contains($0.key) }
                .merging(local.filter { Self.formatExtras.contains($0.key) }) { _, new in new }
            scene["renderSettings"] = edit.scene["renderSettings"]
            all[name] = Update(scene: scene, extras: extras, cuts: edit.cuts, captions: edit.captions, zoomEvents: edit.zoomEvents)
            order.append(name)
        }
        guard let main = all[original] else {
            throw DesktopError.invalid("The original output format is missing from this edit.")
        }
        let existing = try storedVersions()
        var patch = try changesForCurrent(main)
        var edits = patch["timelineEdits"] as? Fields ?? [:]
        var variants: [Fields] = []
        for name in order where name != original {
            guard let change = all[name] else { continue }
            let template = try existing.first(where: { $0.layout == name }).map(version) ?? self
            let scenes = template.updatedEvents(change)
            guard !scenes.isEmpty else {
                throw DesktopError.invalid("Cannot save an output format without a scene.")
            }
            variants.append(["layout": name, "scenes": scenes, "textOverlays": change.extras["textOverlays"] as? [Fields] ?? []])
        }
        edits["outputVariants"] = variants
        edits["activeOutputLayout"] = active == original ? nil : active
        patch["timelineEdits"] = edits
        return patch
    }
}
