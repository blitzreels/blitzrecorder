import BlitzRecorderEngine
import Foundation

enum DesktopLibrary {
    static func hasRecordingLock(_ directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(".blitzrecorder-recording").path)
    }

    static func sourceFiles(in folder: URL) throws -> [Fields] {
        let manager = FileManager.default
        var sources: [Fields] = []
        for name in try manager.contentsOfDirectory(atPath: folder.path) {
            let input: String
            let kind: String
            let sequence: Int
            let file = folder.appendingPathComponent(name)
            let base = file.deletingPathExtension().lastPathComponent
            switch name {
            case "screen.mp4", "screen.mov":
                (input, kind, sequence) = ("Screen", "screen", 1)
            case "camera.mp4", "camera.mov":
                (input, kind, sequence) = ("Camera", "camera", 2)
            case "audio.m4a", "audio.wav", "audio.caf":
                (input, kind, sequence) = ("Microphone", "microphone", 4)
            case "system-audio.m4a", "system-audio.wav", "system-audio.caf":
                (input, kind, sequence) = ("System audio", "systemAudio", 6)
            default:
                if name.range(of: #"^camera-[1-9][0-9]{0,4}\.(?:mp4|mov)$"#, options: .regularExpression) != nil {
                    (input, kind, sequence) = ("Camera " + base.dropFirst(7), base, 3)
                } else if name.range(of: #"^microphone-[1-9][0-9]{0,4}\.(?:m4a|wav|caf)$"#, options: .regularExpression) != nil {
                    (input, kind, sequence) = ("Microphone " + base.dropFirst(11), base, 5)
                } else { continue }
            }
            guard let attrs = try? manager.attributesOfItem(atPath: file.path),
                  attrs[.type] as? FileAttributeType == .typeRegular, let size = attrs[.size] as? NSNumber else { continue }
            sources.append(["name": name, "label": String(input), "track": kind, "rank": sequence,
                            "bytes": size.int64Value, "format": file.pathExtension.uppercased()])
        }
        let mixed = sources.contains { ($0["rank"] as? Int) == 5 }
        if mixed, let index = sources.firstIndex(where: { $0["track"] as? String == "microphone" }) {
            sources[index]["label"] = "Microphone mix"
        }
        return sources.sorted { a, b in
            let lhs = a["rank"] as? Int ?? 0
            let rhs = b["rank"] as? Int ?? 0
            if lhs != rhs { return lhs < rhs }
            return (a["name"] as? String ?? "").compare(b["name"] as? String ?? "", options: .numeric) == .orderedAscending
        }
    }

    static func recordings(in root: URL) -> [StudioTakeSummary] {
        StudioBridge.scanTakes(in: root).filter { summary in
            let directory = URL(fileURLWithPath: summary.directory, isDirectory: true)
            guard !hasRecordingLock(directory) else { return false }
            let parent = directory.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL
            return parent.path == root.path || parent.path == root.appendingPathComponent("BlitzRecorder Source Takes").path
        }
    }

    static func list(_ request: Fields, locations: DesktopLocations = .shared) throws -> Fields {
        var seen = Set<String>()
        let takes = try locations.roots(request).flatMap { recordings(in: $0) }
            .filter { seen.insert($0.directory).inserted }
        if let paths = request["selection"] as? [String] {
            let selected = Set(paths)
            return ["items": takes.compactMap { result -> Fields? in
                guard selected.contains(result.directory) else { return nil }
                return LibraryMetrics.recording(in: URL(fileURLWithPath: result.directory, isDirectory: true))
            }]
        }
        if let term = request["search"] as? String {
            return ["matches": takes.compactMap { result -> String? in
                guard !term.isEmpty, let path = result.transcriptPath,
                      let file = try? FileManager.default.attributesOfItem(atPath: path),
                      file[.type] as? FileAttributeType == .typeRegular,
                      let raw = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe),
                      let transcript = try? JSONSerialization.jsonObject(with: raw) as? Fields,
                      let text = transcript["text"] as? String,
                      text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil else { return nil }
                return result.directory
            }]
        }
        let formatter = ISO8601DateFormatter()
        let rows: [Fields] = takes.map { result in
            let directory = URL(fileURLWithPath: result.directory, isDirectory: true)
            let project = try? DesktopProject(request: ["directory": result.directory])
            let state = project?.state ?? [:]
            let header = (try? DesktopProject.read(directory.appendingPathComponent("take.json"))) ?? [:]
            let modified = try? directory.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            let recorded = header["createdAt"] as? String ?? state["createdAt"] as? String
                ?? header["updatedAt"] as? String ?? formatter.string(from: modified?.creationDate ?? modified?.contentModificationDate ?? .distantPast)
            let editor = state["desktopEditor"] as? Fields ?? [:]
            let annotations = state["timelineEdits"] as? Fields ?? [:]
            let settings = state["settings"] as? Fields ?? [:]
            let exported = result.exportPath != nil || (state["exports"] as? [Fields])?.isEmpty == false
            let edited = !result.cuts.isEmpty || state["desktopEditedAt"] != nil || editor["music"] != nil ||
                (annotations["cuts"] as? [Fields])?.isEmpty == false || (state["editRevision"] as? Int ?? 0) > 0
            var item: Fields = ["title": result.title, "directory": result.directory, "id": result.id,
                                "created": recorded, "edited": edited, "exported": exported]
            item["resolution"] = header["outputResolution"] ?? settings["outputResolution"]
            item["screenPath"] = result.screenPath
            item["cameraPath"] = result.cameraPath
            item["microphonePath"] = result.microphonePath
            item["systemAudioPath"] = result.systemAudioPath
            item["transcriptPath"] = result.transcriptPath
            return item
        }
        return ["items": rows.sorted { a, b in
            let left = a["created"] as? String ?? ""
            let right = b["created"] as? String ?? ""
            return left == right ? (a["id"] as? String ?? "") > (b["id"] as? String ?? "") : left > right
        }]
    }
}
