import BlitzRecorderEngine
import Foundation

enum DesktopLibrary {
    static func list(_ request: Fields) throws -> Fields {
        guard let folder = request["root"] as? String, !folder.isEmpty else {
            throw DesktopError.invalid("Choose a recordings folder.")
        }
        let root = URL(fileURLWithPath: folder, isDirectory: true)
        let takes = StudioBridge.scanTakes(in: root)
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
