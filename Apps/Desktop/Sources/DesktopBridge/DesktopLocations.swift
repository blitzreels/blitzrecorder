import BlitzRecorderEngine
import CProjectLock
import Foundation

struct DesktopLocations {
    static let shared = DesktopLocations(
        file: SpeechModels.storage.deletingLastPathComponent().appendingPathComponent("Libraries.json")
    )

    let file: URL
    private let manager = FileManager.default
    private static let mutex = NSLock()

    private struct Storage: Codable {
        var folders: [String] = []
    }

    private func key(_ url: URL) -> String {
        #if os(Windows)
        return url.standardizedFileURL.path.replacingOccurrences(of: "\\", with: "/").lowercased()
        #else
        return url.standardizedFileURL.path
        #endif
    }

    private func canonical(_ path: String) -> URL {
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        return manager.fileExists(atPath: path) ? url.resolvingSymlinksInPath() : url
    }

    private func connected(_ folder: URL) -> Bool {
        var directory: ObjCBool = false
        return manager.fileExists(atPath: folder.path, isDirectory: &directory) && directory.boolValue &&
            manager.isReadableFile(atPath: folder.path)
    }

    private func read() throws -> Storage {
        if !manager.fileExists(atPath: file.path) { return Storage() }
        return try JSONDecoder().decode(Storage.self, from: Data(contentsOf: file))
    }

    private func write(_ value: Storage) throws {
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
    }

    private func distinct(_ raw: [String]) -> [URL] {
        var seen = Set<String>()
        return raw.map(canonical).filter { seen.insert(key($0)).inserted }
    }

    private func primary(_ request: Fields) throws -> String {
        guard let root = request["root"] as? String, !root.isEmpty else {
            throw DesktopError.invalid("Choose a destination for new recordings.")
        }
        return root
    }

    func roots(_ request: Fields) throws -> [URL] {
        let root = try primary(request)
        if request["useLibraries"] as? Bool != true { return [canonical(root)] }
        return distinct([root] + ((try? read().folders) ?? []))
    }

    private func defaultSearchFolders() -> [URL] {
        let env = ProcessInfo.processInfo.environment
        if env["BR_TEST_BACKGROUND_FOLDER"] != nil || env["BR_STUDIO_SMOKE"] == "1" { return [] }
        var roots: [URL] = []
        #if os(Windows)
        let mask = br_library_drives()
        for letter in 2..<26 where (mask & (1 << letter)) != 0 {
            let path = String(UnicodeScalar(65 + letter)!) + ":\\"
            roots.append(URL(fileURLWithPath: path, isDirectory: true))
        }
        #elseif os(Linux)
        for directory in ["/media/" + NSUserName(), "/run/media/" + NSUserName(), "/mnt"] {
            let folder = URL(fileURLWithPath: directory, isDirectory: true)
            let entries = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            roots += entries.prefix(32).filter { (try? manager.attributesOfItem(atPath: $0.path)[.type] as? FileAttributeType) == .typeDirectory }
        }
        #endif
        var suggestions = roots.flatMap { disk -> [URL] in
            var candidates = [disk.appendingPathComponent("BlitzRecorder"), disk.appendingPathComponent("Videos/BlitzRecorder")]
            if manager.fileExists(atPath: disk.appendingPathComponent("BlitzRecorder Source Takes").path) {
                candidates.append(disk)
            }
            return candidates
        }
        suggestions.append(manager.homeDirectoryForCurrentUser.appendingPathComponent("Videos/BlitzRecorder"))
        if let movies = manager.urls(for: .moviesDirectory, in: .userDomainMask).first {
            suggestions.append(movies.appendingPathComponent("BlitzRecorder"))
        }
        return suggestions
    }

    func handle(_ request: Fields, search: [URL]? = nil) throws -> Fields {
        Self.mutex.lock()
        defer { Self.mutex.unlock() }
        let root = try primary(request)
        let active = canonical(root)
        let action = request["action"] as? String ?? "review"
        var storage = try read()
        if action == "add" || action == "remove" || action == "include" {
            guard let path = request["folder"] as? String, !path.isEmpty else {
                throw DesktopError.invalid("Choose a recordings folder.")
            }
            let candidate = canonical(path)
            let target = key(candidate)
            if action == "remove" {
                guard target != key(active) else { throw DesktopError.invalid("Choose another save folder first.") }
                storage.folders.removeAll { key(canonical($0)) == target }
            } else {
                if action == "include" {
                    let allowed = (search ?? defaultSearchFolders()).contains { key(canonical($0.path)) == target }
                    guard allowed else { throw DesktopError.invalid("Refresh the available folders.") }
                }
                guard connected(candidate) else { throw DesktopError.invalid("Connect the disk and choose the folder again.") }
                storage.folders = distinct(storage.folders + [candidate.path]).map(\.path)
            }
            try write(storage)
        } else if action != "review" {
            throw DesktopError.invalid("Unknown folder action.")
        }
        let registered = distinct([root] + storage.folders)
        let known = Set(registered.map(key))
        let locations = registered.map { folder -> Fields in
            let online = connected(folder)
            var item: Fields = ["folder": folder.path, "connected": online, "primary": key(active) == key(folder)]
            if online && request["brief"] as? Bool != true { item["count"] = DesktopLibrary.recordings(in: folder).count }
            return item
        }
        let possible = distinct((search ?? defaultSearchFolders()).map(\.path))
        let suggestions = possible.compactMap { folder -> Fields? in
            guard !known.contains(key(folder)), connected(folder) else { return nil }
            let count = DesktopLibrary.recordings(in: folder).count
            guard count > 0 else { return nil }
            return ["folder": folder.path, "count": count]
        }
        return ["locations": locations, "suggestions": suggestions]
    }

    func trash(_ request: Fields) throws -> Fields {
        let folders = try roots(request)
        let bins = try folders.map { try LibraryTrash(["root": $0.path]) }
        if bins.count == 1 { return try bins[0].handle(request) }
        let action = request["action"] as? String
        if action == "list" {
            let entries = try bins.flatMap { bin in try bin.handle(request)["items"] as? [Fields] ?? [] }
            return ["items": entries.sorted { ($0["date"] as? Double ?? 0) > ($1["date"] as? Double ?? 0) }]
        }
        guard let items = request["items"] as? [String], !items.isEmpty, action == "trash" || action == "restore" else {
            throw DesktopError.invalid("Choose recordings.")
        }
        var completed: [Fields] = []
        var failures: [String] = []
        for value in items {
            var args = request
            args["items"] = [value]
            let matching = bins.filter { $0.includes(value, restoring: action == "restore") }
            guard matching.count == 1, let bin = matching.first else {
                failures.append("Connect the disk containing the recording and refresh Library.")
                continue
            }
            let reply = try bin.handle(args)
            completed += reply["items"] as? [Fields] ?? []
            failures += reply["errors"] as? [String] ?? []
        }
        return ["items": completed, "errors": failures]
    }
}
