import BlitzRecorderEngine
import CProjectLock
import Foundation

public struct DesktopVoiceSample: Sendable {
    public let path: String
    public let start: Double
    public let duration: Double
}

struct VoiceLibrary {
    typealias Reader = (DesktopVoiceSample) throws -> Data
    static let local: VoiceLibrary = {
        let test = ProcessInfo.processInfo.environment["BR_TEST_BACKGROUND_FOLDER"].flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true)
        }
        let base = (test ?? SpeechModels.storage).deletingLastPathComponent()
        return VoiceLibrary(folder: base.appendingPathComponent("Speakers", isDirectory: true))
    }()

    let folder: URL
    private var file: URL { folder.appendingPathComponent("speakers.json") }
    private var manager: FileManager { .default }

    private func sampleFile(_ id: UUID) -> URL {
        folder.appendingPathComponent(id.uuidString + ".wav")
    }

    private func secure(_ url: URL) throws {
        #if !os(Windows)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #endif
    }

    private func read(_ url: URL) throws -> Data {
        let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true else {
            throw DesktopError.invalid("The saved voices file is unavailable.")
        }
        return try Data(contentsOf: url)
    }

    func profiles() throws -> [SavedSpeakerVoice] {
        guard manager.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([SavedSpeakerVoice].self, from: read(file))
    }

    private func change<T>(_ body: (inout [SavedSpeakerVoice]) throws -> T) throws -> T {
        #if os(Windows)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        #else
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        #endif
        let key = folder.appendingPathComponent(".speaker.lock").path.withCString(br_project_lock)
        guard key != 0 else { throw DesktopError.invalid("Speakers are being updated. Try again.") }
        defer { br_project_unlock(key) }
        var entries = try profiles()
        let result = try body(&entries)
        try JSONEncoder().encode(entries).write(to: file, options: .atomic)
        try secure(file)
        return result
    }

    static func name(_ text: String?) throws -> String {
        guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value.count <= 80, value.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw DesktopError.invalid("Enter a name of up to 80 characters.")
        }
        return value
    }

    struct Memory {
        let name: String
        let voice: SpeakerVoice
        let sample: SpeakerExcerpt?
        let read: Reader
    }

    func remember(_ item: Memory) throws -> UUID {
        let name = try Self.name(item.name)
        guard item.voice.isUsable else {
            throw DesktopError.invalid("This speaker needs at least three seconds of clear speech.")
        }
        return try change { entries in
            var profile = entries.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
                ?? SavedSpeakerVoice(id: UUID(), name: name, samples: [])
            if !profile.samples.contains(item.voice) {
                profile.samples = Array((profile.samples + [item.voice]).suffix(16))
            }
            if profile.preview == nil, let sample = item.sample,
               let audio = try? sample.audio(item.read) {
                let url = sampleFile(profile.id)
                try audio.write(to: url, options: .atomic)
                try secure(url)
                profile.preview = SavedSpeakerPreview(fileName: url.lastPathComponent, sourceTitle: sample.title,
                    sourceProjectID: sample.project, duration: sample.request.duration, text: sample.text)
            }
            entries.removeAll { $0.id == profile.id }
            entries.append(profile)
            return profile.id
        }
    }

    private func list() throws -> Fields {
        let items: [Fields] = try profiles().sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }.map { profile in
            var row: Fields = ["id": profile.id.uuidString, "name": profile.name, "samples": profile.samples.count]
            if let preview = profile.preview, manager.fileExists(atPath: sampleFile(profile.id).path) {
                row["title"] = preview.sourceTitle
                row["duration"] = preview.duration
                row["text"] = preview.text
            }
            return row
        }
        return ["speakers": items]
    }

    struct Command {
        let fields: Fields
        let read: Reader
    }

    func handle(_ command: Command) throws -> Fields {
        let request = command.fields
        let action = request["action"] as? String
        switch action {
        case "list": return try list()
        case "detect":
            guard let root = request["root"] as? String, !root.isEmpty else {
                throw DesktopError.invalid("Choose a recordings folder.")
            }
            return try VoiceReview(profiles: profiles()).scan(URL(fileURLWithPath: root, isDirectory: true))
        case "previewRecording":
            let source = try DesktopProject(request: request)
            let current = try source.checkedSpeaker(request)
            guard let excerpt = source.excerpt(current) else {
                throw DesktopError.invalid("No clear sample is available in this recording.")
            }
            return ["audio": try excerpt.audio(command.read).base64EncodedString()]
        case "preview", "rename", "forget":
            guard let id = (request["id"] as? String).flatMap(UUID.init(uuidString:)),
                  try profiles().contains(where: { $0.id == id }) else {
                throw DesktopError.invalid("This speaker is no longer saved.")
            }
            if action == "preview" { return ["audio": try read(sampleFile(id)).base64EncodedString()] }
            try change { entries in
                guard let index = entries.firstIndex(where: { $0.id == id }) else {
                    throw DesktopError.invalid("Refresh Speakers and try again.")
                }
                if action == "forget" {
                    let sample = sampleFile(id)
                    if manager.fileExists(atPath: sample.path) { try manager.removeItem(at: sample) }
                    entries.remove(at: index)
                } else {
                    let name = try Self.name(request["name"] as? String)
                    guard !entries.contains(where: {
                        $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
                    }) else { throw DesktopError.invalid("This name already belongs to a saved speaker.") }
                    entries[index].name = name
                }
            }
            return try list()
        default: throw DesktopError.invalid("Unknown speaker operation.")
        }
    }
}
