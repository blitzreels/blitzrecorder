import Foundation

/// An iPhone clip can reach its take folder long after the take was saved, or after a crashed take was already
/// rebuilt without it. This puts the clip in the project the library shows, wherever that project is now.
enum LateCameraClip {
    struct Request: Sendable {
        let takeDirectory: URL
        let settings: RecordingSettings
    }

    private static let lock = NSLock()
    private static let projectFileName = "project.blitzrecorder.json"
    private static let cameraFileNames = ["camera.remote-camera-manifest.json", "camera.mov"]

    /// Safe to call from both the import and the recovery: whichever finishes last finds everything in place.
    /// Returns whether a project gained the clip.
    @discardableResult
    static func deliver(_ request: Request) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let fileManager = FileManager.default
        let clip = request.takeDirectory.appendingPathComponent("camera.mov")
        guard fileManager.fileExists(atPath: clip.path) else { return false }
        let projectURL = try InterruptedTakeRecovery.recoveredProjectURL(takeDirectory: request.takeDirectory)
            ?? request.takeDirectory.appendingPathComponent(projectFileName)
        guard fileManager.fileExists(atPath: projectURL.path) else { return false }
        let directory = projectURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.appendingPathComponent("camera.mov").path) {
            for name in cameraFileNames {
                try copy(.init(source: request.takeDirectory.appendingPathComponent(name), directory: directory))
            }
        }
        return try TakeFileStore().addLateCamera(.init(projectURL: projectURL, baseSettings: request.settings))
    }

    private struct Copy {
        let source: URL
        let directory: URL
    }

    private static func copy(_ copy: Copy) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: copy.source.path) else { return }
        let destination = copy.directory.appendingPathComponent(copy.source.lastPathComponent)
        let temporary = copy.directory.appendingPathComponent(".arriving-\(UUID().uuidString)-\(copy.source.lastPathComponent)")
        defer { try? fileManager.removeItem(at: temporary) }
        try fileManager.copyItem(at: copy.source, to: temporary)
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: destination)
        }
    }
}
