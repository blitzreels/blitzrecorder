import BlitzRecorderDomain
import CProjectLock
import Foundation

struct AgentRenderer {
    struct Input {
        let directory: URL
        let revision: Int
        let destination: URL
        let title: String
    }

    let root: URL
    let render: (URL) throws -> Void

    static func invoke(_ workspace: URL) throws {
        let process = Process()
        let binary = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        #if os(Windows)
        process.executableURL = binary
        #else
        process.executableURL = binary.deletingLastPathComponent().appendingPathComponent("BlitzRecorder")
        #endif
        process.arguments = ["--output", workspace.path]
        var environment = ProcessInfo.processInfo.environment
        for key in ["BR_STUDIO_SMOKE", "BR_RECOVERY_CHECK", "BR_CAPTURE_CHECK_PID", "BR_XVFB_TEST", "BR_TRANSFER_PATH"] {
            environment.removeValue(forKey: key)
        }
        environment["BR_AGENT_RENDER"] = "1"
        #if os(Windows)
        environment["WEBVIEW2_USER_DATA_FOLDER"] = workspace.appendingPathComponent("WebView", isDirectory: true).path
        #else
        environment["XDG_CACHE_HOME"] = workspace.appendingPathComponent("Cache", isDirectory: true).path
        #endif
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.standardError
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        if done.wait(timeout: .now() + 180) == .timedOut {
            let ready = workspace.appendingPathComponent("render-started")
            if !FileManager.default.fileExists(atPath: ready.path) {
                if process.isRunning { process.terminate() }
                process.waitUntilExit()
                throw DesktopError.invalid("Could not start the desktop renderer. Check your desktop session and try again.")
            }
            process.waitUntilExit()
        }
        let receipt = workspace.appendingPathComponent("render-result")
        guard let message = try? String(contentsOf: receipt, encoding: .utf8), !message.isEmpty else {
            throw DesktopError.invalid("The renderer did not finish. Check that the desktop app can open on this computer.")
        }
        guard message == "ready" else { throw DesktopError.invalid(String(message.prefix(512))) }
        guard process.terminationStatus == 0 else { throw DesktopError.invalid("The desktop renderer stopped unexpectedly.") }
    }

    static func destination(_ input: (root: URL, path: String?)) throws -> URL {
        let error = DesktopError.invalid("Choose the recordings folder or one of its existing subfolders.")
        #if os(Windows)
        let path = input.path ?? input.root.path
        guard !path.contains("\0"), input.root.path.withCString({ root in
            path.withCString { br_project_output_directory(root, $0) != 0 }
        }) else { throw error }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        #else
        let manager = FileManager.default
        let selected: URL
        if let path = input.path {
            guard (path as NSString).isAbsolutePath, !path.contains("\0") else { throw error }
            selected = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        } else {
            selected = input.root
        }
        var folder = selected
        while true {
            guard let attributes = try? manager.attributesOfItem(atPath: folder.path),
                  attributes[.type] as? FileAttributeType == .typeDirectory,
                  folder.resolvingSymlinksInPath().standardizedFileURL.path == folder.standardizedFileURL.path else {
                throw error
            }
            if folder.path == input.root.path { return selected }
            guard !folder.lastPathComponent.hasPrefix("."), !folder.lastPathComponent.isEmpty,
                  folder.deletingLastPathComponent().path != folder.path else { throw error }
            folder.deleteLastPathComponent()
        }
        #endif
    }

    private static func slug(_ title: String) -> String {
        let words = title.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        let stem = String(words.joined(separator: "-").prefix(96)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if stem.isEmpty || stem.range(of: #"^(?:aux|con|nul|prn|com[0-9]|lpt[0-9])$"#, options: .regularExpression) != nil {
            return "blitzrecorder-export"
        }
        return stem
    }

    private func snapshot(_ request: (directory: URL, revision: Int, take: URL)) throws {
        let manager = FileManager.default
        let directory = request.directory
        let parent = directory.deletingLastPathComponent().standardizedFileURL.path
        guard [root.path, root.appendingPathComponent("BlitzRecorder Source Takes").path].contains(parent),
              directory.standardizedFileURL.path == directory.resolvingSymlinksInPath().standardizedFileURL.path,
              !DesktopLibrary.hasRecordingLock(directory) else { throw DesktopError.invalid("Select a finished recording.") }
        let project = try DesktopProject(request: ["directory": directory.path])
        guard project.revision == request.revision else {
            throw DesktopError.invalid("The project changed after it was queued. Review the latest edit before exporting.")
        }
        let info = try project.metadata()
        let extras = info["extras"] as? Fields ?? [:]
        guard (info["missingBackgrounds"] as? [String] ?? []).isEmpty,
              (extras["music"] as? Fields)?["missing"] as? Bool != true else {
            throw DesktopError.invalid("Relink the missing background image or music in the editor.")
        }
        try manager.createDirectory(at: request.take, withIntermediateDirectories: false)
        let sidecars: Set<String> = [TakeFolderLayout.transcriptName, TakeFolderLayout.cursorTrackName, TakeFolderLayout.takeManifestName]
        let sources = Set((info["sourceFiles"] as? [Fields] ?? []).compactMap { $0["name"] as? String })
        let music = (extras["music"] as? Fields)?["file"] as? String
        let contents = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        for url in contents {
            let name = url.lastPathComponent
            guard sources.contains(name) || sidecars.contains(name) || (music == name && DesktopMusic.name(name)) else { continue }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw DesktopError.invalid("A source file is unavailable.")
            }
            let destination = request.take.appendingPathComponent(name)
            if !sidecars.contains(name) {
                #if os(Windows)
                let linked = url.path.withCString { source in
                    destination.path.withCString { br_link_project_source(source, $0) != 0 }
                }
                if linked { continue }
                #else
                if (try? manager.linkItem(at: url, to: destination)) != nil { continue }
                #endif
            }
            try manager.copyItem(at: url, to: destination)
        }
        let media = try DesktopLibrary.sourceFiles(in: request.take)
        let staged = Set(media.compactMap { $0["name"] as? String })
        guard !sources.isEmpty, staged == sources else {
            throw DesktopError.invalid("Could not copy every recording track to the export folder.")
        }
        let backgrounds = ProjectBackgroundImage.projectFolder(directory)
        for key in DesktopImages.names(in: extras) {
            guard let image = ProjectBackgroundImage(key), image.file(in: backgrounds) != nil else { continue }
            _ = try image.copyIfNeeded(from: backgrounds, to: ProjectBackgroundImage.projectFolder(request.take))
        }
        let data = try JSONSerialization.data(withJSONObject: project.state)
        try data.write(to: request.take.appendingPathComponent(TakeFolderLayout.projectName), options: .withoutOverwriting)
    }

    private static func clear(_ workspace: URL) {
        let manager = FileManager.default
        #if os(Windows)
        try? manager.removeItem(at: workspace.appendingPathComponent("take-agent"))
        let deadline = Date().addingTimeInterval(12)
        while manager.fileExists(atPath: workspace.path) {
            do {
                try manager.removeItem(at: workspace)
                return
            } catch {
                if Date() >= deadline { return }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        #else
        try? manager.removeItem(at: workspace)
        #endif
    }

    func export(_ input: Input) throws -> URL {
        let manager = FileManager.default
        let workspace = root.appendingPathComponent(".BlitzRecorder-Render-" + UUID().uuidString, isDirectory: true)
        #if os(Windows)
        try manager.createDirectory(at: workspace, withIntermediateDirectories: false)
        #else
        try manager.createDirectory(at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        #endif
        defer { Self.clear(workspace) }
        let take = workspace.appendingPathComponent("take-agent", isDirectory: true)
        try snapshot((input.directory, input.revision, take))
        try render(workspace)
        let video = take.appendingPathComponent("export.mp4")
        let attributes = try manager.attributesOfItem(atPath: video.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular, let size = attributes[.size] as? NSNumber,
              size.int64Value > 32 else { throw DesktopError.invalid("No video was produced.") }
        let folder = try Self.destination((root, input.destination.path))
        let base = Self.slug(input.title)
        for index in 1...10000 {
            let filename = base + (index == 1 ? "" : "-\(index)") + ".mp4"
            let destination = folder.appendingPathComponent(filename)
            if manager.fileExists(atPath: destination.path) { continue }
            do {
                try manager.moveItem(at: video, to: destination)
                return destination
            } catch {
                if !manager.fileExists(atPath: destination.path) { throw error }
            }
        }
        throw DesktopError.invalid("Choose an export folder with fewer versions of this video.")
    }
}
