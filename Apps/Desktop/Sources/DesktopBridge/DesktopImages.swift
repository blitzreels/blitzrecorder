import BlitzRecorderDomain
import Foundation

struct DesktopImages {
    let folder: URL

    static let library: Self = {
        let manager = FileManager.default
        let environment = ProcessInfo.processInfo.environment
        if let location = environment["BR_TEST_BACKGROUND_FOLDER"], !location.isEmpty {
            return Self(folder: URL(fileURLWithPath: location, isDirectory: true))
        }
        #if os(Windows)
        let base = environment["LOCALAPPDATA"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        #else
        let base = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        #endif
        let home = base ?? manager.homeDirectoryForCurrentUser
        return Self(folder: home.appendingPathComponent("BlitzRecorder", isDirectory: true)
            .appendingPathComponent("Backgrounds", isDirectory: true))
    }()

    func store(_ request: Fields) throws -> Fields {
        guard let raw = request["jpeg"] as? String, raw.utf8.count <= 4 * ProjectBackgroundImage.maxBytes / 3,
              let data = Data(base64Encoded: raw), data.count > 8, data.starts(with: [255, 216, 255]),
              let small = request["thumbnail"] as? String, small.utf8.count <= 96 * 1024,
              let thumb = Data(base64Encoded: small), thumb.starts(with: [255, 216, 255]) else {
            throw DesktopError.invalid("Choose a smaller JPEG, PNG or WebP image.")
        }
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        guard ProjectBackgroundImage.isFolder(folder) else {
            throw DesktopError.invalid("Check the background image library.")
        }
        let name = UUID().uuidString + ".jpg"
        let file = folder.appendingPathComponent(name)
        try data.write(to: file, options: .withoutOverwriting)
        do {
            try thumb.write(to: thumbnail(for: name), options: .withoutOverwriting)
        } catch {
            try? manager.removeItem(at: file)
            throw error
        }
        return ["id": "image:" + name, "thumbnail": small]
    }

    private func thumbnail(for name: String) -> URL {
        folder.appendingPathComponent("." + name + ".thumb")
    }

    func recent() -> [Fields] {
        let manager = FileManager.default
        guard ProjectBackgroundImage.isFolder(folder),
              let names = try? manager.contentsOfDirectory(atPath: folder.path) else { return [] }
        let ordered = names.compactMap { name -> (String, Date)? in
            let url = thumbnail(for: name)
            guard ProjectBackgroundImage("image:" + name) != nil,
                  let attrs = try? manager.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular, let size = attrs[.size] as? NSNumber,
                  size.intValue < 96 * 1024, let date = attrs[.modificationDate] as? Date else { return nil }
            return (name, date)
        }.sorted { $0.1 > $1.1 }
        return ordered.prefix(8).compactMap { name, _ in
            guard let image = ProjectBackgroundImage("image:" + name), image.file(in: folder) != nil,
                  let data = try? Data(contentsOf: thumbnail(for: name)) else { return nil }
            return ["id": "image:" + name, "thumbnail": data.base64EncodedString()]
        }
    }

    static func names(in extras: Fields) -> [String] {
        let segments = extras["segments"] as? [Fields] ?? []
        let parts = segments.compactMap { $0["layout"] as? Fields }
        let outputs = extras["outputFormats"] as? Fields
        let versions = outputs?["versions"] as? [Fields] ?? []
        let inactive = versions.compactMap { $0["extras"] as? Fields }
        let changes = inactive.flatMap { $0["segments"] as? [Fields] ?? [] }.compactMap { $0["layout"] as? Fields }
        return ([extras] + parts + inactive + changes).compactMap { $0["backdrop"] as? String }
            .filter { $0.hasPrefix("image:") }
    }

    func attach(_ extras: Fields, in directory: URL) throws {
        for style in Set(Self.names(in: extras)) {
            if let image = ProjectBackgroundImage(style) {
                try image.copyIfNeeded(from: folder, to: ProjectBackgroundImage.projectFolder(directory))
            }
        }
    }

    func find(_ style: String, directory: String?) -> (path: String, blur: Double)? {
        guard let image = ProjectBackgroundImage(style) else { return nil }
        if let directory, !directory.isEmpty {
            let path = ProjectBackgroundImage.projectFolder(URL(fileURLWithPath: directory, isDirectory: true))
            if let file = image.file(in: path) { return (file.path, image.blur) }
        }
        guard let file = image.file(in: folder) else { return nil }
        return (file.path, image.blur)
    }
}
