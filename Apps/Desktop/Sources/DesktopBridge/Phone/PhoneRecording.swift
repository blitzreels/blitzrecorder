import BlitzRecorderCore
import BlitzRecorderEngine
import CModelDigest
import CProjectLock
import Foundation

struct PhoneRecording: Codable {
    struct Section: Codable {
        var start: Double
        var end: Double?
    }

    let id: UUID
    let phone: UUID
    let name: String
    let angle: Int
    let fps: Int
    let directory: URL
    let started: UInt64
    var sections: [Section]
    var expected: Int64 = 0
    var checksum: String?
    var manifest: RemoteCameraTransferManifest?

    private var folder: URL { directory.appendingPathComponent("iPhone", isDirectory: true) }
    var partial: URL { folder.appendingPathComponent(id.uuidString + ".partial") }
    var original: URL { folder.appendingPathComponent(id.uuidString + ".mov") }
    var proxy: URL { directory.appendingPathComponent(angle == 1 ? "camera.mp4" : "camera-\(angle).mp4") }
    private var preview: URL { folder.appendingPathComponent(id.uuidString + "-preview.mp4") }
    private var pending: URL { PhoneIdentity.folder.appendingPathComponent(id.uuidString + ".json") }
    private var marker: URL { folder.appendingPathComponent(id.uuidString + ".json") }
    private static let unavailable = DesktopError.invalid("The original iPhone recording folder is unavailable.")

    var summary: Fields {
        ["id": id.uuidString, "name": name, "directory": directory.path, "angle": angle,
         "title": (try? StudioBridge.loadTakeSummary(at: directory))?.title ?? directory.lastPathComponent,
         "expected": expected, "received": (try? received()) ?? 0, "hasOriginal": Self.regular(original)]
    }

    static func pending(_ device: UUID) -> [PhoneRecording] {
        let folder = PhoneIdentity.folder
        let paths = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return paths.compactMap { path -> PhoneRecording? in
            guard path.pathExtension == "json", regular(path),
                  let data = try? Data(contentsOf: path),
                  let recording = try? JSONDecoder().decode(Self.self, from: data), recording.phone == device,
                  recording.pending.lastPathComponent == path.lastPathComponent,
                  (try? recording.validate()) != nil else { return nil }
            return recording
        }.sorted { $0.started < $1.started }
    }

    static func regular(_ url: URL) -> Bool {
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return info.isRegularFile == true && info.isSymbolicLink != true
    }

    private static func checkDirectory(_ url: URL) throws {
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink != true else { throw unavailable }
    }

    func register() throws {
        try Self.checkDirectory(directory)
        guard (1...32).contains(angle), [24, 30, 60, 120].contains(fps),
              directory.lastPathComponent.hasPrefix("take-"),
              Self.regular(directory.appendingPathComponent("project.blitzrecorder.json"))
                || FileManager.default.fileExists(atPath: directory.appendingPathComponent(".blitzrecorder-recording").path)
        else { throw Self.unavailable }
        if !FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        try Self.checkDirectory(folder)
        guard !FileManager.default.fileExists(atPath: marker.path) else { throw Self.unavailable }
        try save()
    }

    func validate() throws {
        try Self.checkDirectory(directory)
        try Self.checkDirectory(folder)
        guard (1...32).contains(angle), [24, 30, 60, 120].contains(fps), Self.regular(marker),
              let stored = try? JSONDecoder().decode(Self.self, from: Data(contentsOf: marker)),
              stored.id == id, stored.phone == phone, stored.angle == angle else { throw Self.unavailable }
    }

    func save() throws {
        try Self.checkDirectory(folder)
        let bytes = try JSONEncoder().encode(self)
        try bytes.write(to: marker, options: .atomic)
        try bytes.write(to: pending, options: .atomic)
    }

    func received() throws -> Int64 {
        guard FileManager.default.fileExists(atPath: partial.path) else { return 0 }
        guard Self.regular(partial), let bytes = try partial.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            throw Self.unavailable
        }
        return Int64(bytes)
    }

    func openPartial() throws -> FileHandle {
        try validate()
        if !FileManager.default.fileExists(atPath: partial.path) {
            try Data().write(to: partial, options: .withoutOverwriting)
        }
        guard Self.regular(partial) else { throw Self.unavailable }
        let handle = try FileHandle(forWritingTo: partial)
        try handle.seekToEnd()
        return handle
    }

    func storeOriginal() throws {
        try validate()
        let stored = Self.regular(original)
        let source = stored ? original : partial
        guard expected > 0, Self.regular(source),
              let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize, Int64(size) == expected,
              let checksum, checksum.count == 64, checksum.allSatisfy(\.isHexDigit) else {
            throw DesktopError.invalid("Incomplete iPhone recording. Reconnect to resume the transfer.")
        }
        guard br_model_matches_sha256(source.path, checksum.lowercased()) == 1 else {
            if !stored {
                let rejected = folder.appendingPathComponent(UUID().uuidString + ".incomplete")
                try FileManager.default.moveItem(at: partial, to: rejected)
            }
            throw DesktopError.invalid("The iPhone file did not match its checksum. Reconnect and try again.")
        }
        guard let seconds = try LibraryMetrics.movieSeconds(at: source), seconds > 0 else {
            throw DesktopError.invalid("The iPhone clip could not be read. The live preview was kept.")
        }
        if !stored { try FileManager.default.moveItem(at: partial, to: original) }
        try save()
    }

    func complete() throws {
        try validate()
        if Self.regular(pending) { try FileManager.default.removeItem(at: pending) }
    }

    func install(_ movie: URL) throws {
        try validate()
        let lock = directory.appendingPathComponent(".blitzrecorder-edit.lock").path.withCString(br_project_lock)
        guard lock != 0 else { throw DesktopError.invalid("Close the editor to finish importing the iPhone clip.") }
        defer { br_project_unlock(lock) }
        let manager = FileManager.default
        guard Self.regular(proxy), Self.regular(movie), Self.regular(original), !DesktopLibrary.hasRecordingLock(directory) else {
            throw DesktopError.invalid("Finish the recording before importing the iPhone clip.")
        }
        if !manager.fileExists(atPath: preview.path) {
            if !DesktopProject.linkMedia((proxy, preview)) { try manager.copyItem(at: proxy, to: preview) }
        }
        guard Self.regular(preview) else {
            throw DesktopError.invalid("Could not save an independent copy of the iPhone preview.")
        }
        let result = br_phone_replace_proxy(movie.path, proxy.path)
        guard result == 1 else {
            throw DesktopError.invalid("Close the recording before replacing its live preview (file error \(abs(result))).")
        }
    }

    mutating func setPaused(_ value: Bool) throws {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now >= started, !sections.isEmpty else { return }
        let time = Double(now - started) / 1e9
        if value, sections.last?.end == nil {
            sections[sections.count - 1].end = time
        } else if !value, sections.last?.end != nil {
            sections.append(.init(start: time))
        }
        try save()
    }
}
