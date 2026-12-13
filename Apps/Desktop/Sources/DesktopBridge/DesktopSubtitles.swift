import BlitzRecorderDomain
import BlitzRecorderEngine
import Foundation

struct DesktopSubtitles {
    private let track: CaptionTrack
    private let cuts: [TimelineCut]

    init(_ request: Fields) throws {
        track = try DesktopBridge.decode(request["captions"])
        cuts = try DesktopBridge.decode(request["cuts"])
    }

    func timeline() throws -> Fields {
        let cues = CaptionTimeline(.init(track: track, cuts: cuts)).cues
        return ["cues": try DesktopBridge.object(cues)]
    }

    func write(_ request: Fields) throws -> Fields {
        guard let format = request["format"] as? String, ["srt", "vtt"].contains(format),
              let duration = request["duration"] as? Double, duration > 0 else {
            throw DesktopError.invalid("Choose SRT or WebVTT subtitles.")
        }
        let directory = try DesktopProject(request: request).directory
        let contents = format == "vtt"
            ? CaptionSubtitleExporter.vtt(track: track, cuts: cuts, takeDuration: duration)
            : CaptionSubtitleExporter.srt(track: track, cuts: cuts, takeDuration: duration)
        guard contents.contains(" --> ") else {
            throw DesktopError.invalid("There are no captions in the remaining video.")
        }
        var name = "captions"
        var index = 1
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(name + "." + format).path) {
            index += 1
            name = "captions-\(index)"
        }
        let file = directory.appendingPathComponent(name + "." + format)
        try Data(contents.utf8).write(to: file, options: .withoutOverwriting)
        return ["name": file.lastPathComponent]
    }
}

final class CaptionImages: @unchecked Sendable {
    static let shared = CaptionImages()
    private let lock = NSLock()
    private var directory: URL?
    private var index = 0

    func handle(_ request: Fields) throws -> Fields {
        lock.lock()
        defer { lock.unlock() }
        switch request["action"] as? String {
        case "begin":
            guard directory == nil else { throw DesktopError.invalid("A video export is already in progress.") }
            let project = try DesktopProject(request: request)
            let name = ".captions-" + UUID().uuidString
            let folder = project.directory.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            directory = folder
            index = 0
            return ["folder": name]
        case "append":
            guard let directory, request["folder"] as? String == directory.lastPathComponent,
                  let images = request["images"] as? [String], images.count <= 16,
                  request["index"] as? Int == index else {
                throw DesktopError.invalid("Unexpected caption image batch.")
            }
            for image in images {
                guard image.utf8.count <= 16 * 1024 * 1024, let data = Data(base64Encoded: image),
                      data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
                    throw DesktopError.invalid("Cannot render a caption. Try a smaller export size.")
                }
                try data.write(to: directory.appendingPathComponent("\(index).png"), options: .withoutOverwriting)
                index += 1
            }
            return ["count": index]
        case "end":
            guard let folder = directory, request["folder"] as? String == folder.lastPathComponent else {
                throw DesktopError.invalid("No matching caption export.")
            }
            directory = nil
            try FileManager.default.removeItem(at: folder)
            return [:]
        default: throw DesktopError.invalid("Unknown caption export command.")
        }
    }
}
