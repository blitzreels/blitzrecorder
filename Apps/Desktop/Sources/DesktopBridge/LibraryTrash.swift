import BlitzRecorderDomain
import BlitzRecorderEngine
import Foundation

struct LibraryTrash {
    private struct Receipt: Codable {
        let id: UUID
        let date: Date
        let name: String
        let title: String
        let nested: Bool
        let identity: String
    }

    private let root: URL
    private let manager = FileManager.default
    private let nestedName = "BlitzRecorder Source Takes"
    private var trash: URL { root.appendingPathComponent(".BlitzRecorder-Trash", isDirectory: true) }

    init(_ request: Fields) throws {
        guard let path = request["root"] as? String, !path.isEmpty else {
            throw DesktopError.invalid("Choose a recordings folder.")
        }
        root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
    }

    private func folder(_ url: URL) -> Bool {
        guard let info = try? manager.attributesOfItem(atPath: url.path) else { return false }
        return info[.type] as? FileAttributeType == .typeDirectory &&
            url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path
    }

    private func location(name: String, nested: Bool) throws -> URL {
        let parent = nested ? root.appendingPathComponent(nestedName, isDirectory: true) : root
        guard folder(root), folder(parent), nested || name.hasPrefix("take-"),
              !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
              !name.contains(":"), !name.contains("\0") else {
            throw DesktopError.invalid("Only recording folders in the current library can move to Trash.")
        }
        let url = parent.appendingPathComponent(name, isDirectory: true).standardizedFileURL
        guard url.deletingLastPathComponent().path == parent.path, url.lastPathComponent == name else {
            throw DesktopError.invalid("Invalid recording folder.")
        }
        return url
    }

    private func identity(_ directory: URL) throws -> String {
        let file = directory.appendingPathComponent(TakeFolderLayout.projectName)
        guard folder(directory), !DesktopLibrary.hasRecordingLock(directory),
              let attrs = try? manager.attributesOfItem(atPath: file.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let data = try? DesktopProject.read(file), let tracks = data["sources"] as? [Fields], !tracks.isEmpty,
              let summary = try? StudioBridge.loadTakeSummary(at: directory),
              summary.cameraPath != nil || summary.screenPath != nil else {
            throw DesktopError.invalid("This folder is missing a recording or its saved project.")
        }
        let header = directory.appendingPathComponent(TakeFolderLayout.takeManifestName)
        let manifest = try? DesktopProject.read(header)
        let id = data["id"] as? String ?? manifest?["id"] as? String ?? ""
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let stamp = Int64(((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1000)
        return "\(id):\(size):\(stamp)"
    }

    private func receiptURL(_ id: UUID) -> URL {
        trash.appendingPathComponent(id.uuidString + ".json")
    }

    private func contentURL(_ id: UUID) -> URL {
        trash.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func read(_ id: UUID) throws -> Receipt {
        let file = receiptURL(id)
        guard folder(trash),
              let attrs = try? manager.attributesOfItem(atPath: file.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let receipt = try? JSONDecoder().decode(Receipt.self, from: Data(contentsOf: file)),
              receipt.id == id, folder(contentURL(id)) else {
            throw DesktopError.invalid("This recording is no longer in Trash.")
        }
        return receipt
    }

    private func list() throws -> [Fields] {
        guard folder(trash) else { return [] }
        let names = try manager.contentsOfDirectory(atPath: trash.path)
        let records = names.compactMap { name -> Receipt? in
            guard name.hasSuffix(".json"), let id = UUID(uuidString: String(name.dropLast(5))) else { return nil }
            return try? read(id)
        }
        return records.sorted { $0.date > $1.date }.map {
            ["id": $0.id.uuidString, "title": $0.title, "date": $0.date.timeIntervalSince1970]
        }
    }

    private func move(_ source: URL) throws -> Fields {
        let parent = source.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        let nested = parent.lastPathComponent == nestedName && parent.path != root.path
        let item = try location(name: source.lastPathComponent, nested: nested)
        guard item.deletingLastPathComponent().path == parent.path, folder(item) else {
            throw DesktopError.invalid("Select a recording in this library.")
        }
        let key = try identity(item)
        let project = try StudioBridge.loadTakeSummary(at: item)
        let receipt = Receipt(id: UUID(), date: Date(), name: item.lastPathComponent,
                              title: project.title, nested: nested, identity: key)
        if !manager.fileExists(atPath: trash.path) {
            try manager.createDirectory(at: trash, withIntermediateDirectories: false)
        }
        guard folder(trash) else { throw DesktopError.invalid("Cannot use the library Trash folder.") }
        let record = receiptURL(receipt.id)
        try JSONEncoder().encode(receipt).write(to: record, options: .withoutOverwriting)
        do {
            try manager.moveItem(at: item, to: contentURL(receipt.id))
        } catch {
            try? manager.removeItem(at: record)
            throw error
        }
        return ["id": receipt.id.uuidString, "directory": source.path, "title": receipt.title]
    }

    private func restore(_ id: UUID) throws -> Fields {
        let record = try read(id)
        let destination = try location(name: record.name, nested: record.nested)
        guard (try? manager.attributesOfItem(atPath: destination.path)) == nil else {
            throw DesktopError.invalid("A folder named \(record.name) already exists. Move it before restoring.")
        }
        let content = contentURL(id)
        guard try identity(content) == record.identity else {
            throw DesktopError.invalid("The recording in Trash has changed. Check its files before restoring.")
        }
        try manager.moveItem(at: content, to: destination)
        try? manager.removeItem(at: receiptURL(id))
        return ["id": id.uuidString, "directory": destination.path, "title": record.title]
    }

    func includes(_ value: String, restoring: Bool) -> Bool {
        if restoring {
            guard let id = UUID(uuidString: value) else { return false }
            return (try? read(id)) != nil
        }
        let parent = URL(fileURLWithPath: value, isDirectory: true).deletingLastPathComponent()
            .standardizedFileURL.resolvingSymlinksInPath()
        let nested = root.appendingPathComponent(nestedName, isDirectory: true)
        return parent.path == root.path || parent.path == nested.path
    }

    func handle(_ request: Fields) throws -> Fields {
        let action = request["action"] as? String
        if action == "list" { return ["items": try list()] }
        guard let entries = request["items"] as? [String], !entries.isEmpty,
              action == "trash" || action == "restore" else { throw DesktopError.invalid("Choose recordings.") }
        var completed: [Fields] = []
        var failures: [String] = []
        for value in entries {
            do {
                if action == "trash" {
                    completed.append(try move(URL(fileURLWithPath: value, isDirectory: true)))
                } else if let id = UUID(uuidString: value) {
                    completed.append(try restore(id))
                } else { throw DesktopError.invalid("Invalid Trash item.") }
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        return ["items": completed, "errors": failures]
    }
}
