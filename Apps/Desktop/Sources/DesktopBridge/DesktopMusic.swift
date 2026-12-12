import Foundation

struct DesktopMusic {
    let path: String
    let frames: Int
    let gain: Double

    static func name(_ name: String) -> Bool {
        guard name.hasPrefix("music-"), name.hasSuffix(".wav"), name.count == 46 else { return false }
        let id = String(name.dropFirst(6).dropLast(4))
        return UUID(uuidString: id)?.uuidString.lowercased() == id.lowercased()
    }

    init?(_ track: Fields, directory: URL) {
        guard let name = track["file"] as? String, Self.name(name) else { return nil }
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let url = root.appendingPathComponent(name)
        guard url.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL.path == root.path,
              let info = try? FileManager.default.attributesOfItem(atPath: url.path),
              info[.type] as? FileAttributeType == .typeRegular,
              let bytes = info[.size] as? NSNumber, bytes.intValue > 44, bytes.intValue <= 4_294_967_295,
              (bytes.intValue - 44).isMultiple(of: 4),
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 44), header.count == 44,
              header.prefix(4) == Data("RIFF".utf8),
              header[8..<16] == Data("WAVEfmt ".utf8),
              header[16..<36] == Data([16, 0, 0, 0, 1, 0, 2, 0, 128, 187, 0, 0, 0, 238, 2, 0, 4, 0, 16, 0]),
              header[36..<40] == Data("data".utf8),
              header.suffix(4).reversed().reduce(0, { ($0 << 8) | Int($1) }) == bytes.intValue - 44 else { return nil }
        path = url.path
        frames = (bytes.intValue - 44) / 4
        gain = track["muted"] as? Bool == true ? 0 : min(1, max(0, track["volume"] as? Double ?? 0.18))
    }

    static func writeMacState(root: inout Fields, extras: Fields, previous: Fields, directory: URL) throws {
        guard var editor = root["editorState"] as? Fields else { return }
        let keys = ["backgroundMusicPath", "backgroundMusicBookmarkData", "backgroundMusicVolume"]
        let changed = extras["musicChanged"] as? Bool == true
        if changed && root["desktopOriginalMusic"] == nil {
            root["desktopOriginalMusic"] = editor.filter { keys.contains($0.key) }
        }
        let track = extras["music"] as? Fields
        if changed, track?["missing"] as? Bool != true {
            for key in keys { editor.removeValue(forKey: key) }
            if let track {
                guard let music = DesktopMusic(track, directory: directory) else {
                    throw DesktopError.invalid("Select a readable music file.")
                }
                editor["backgroundMusicPath"] = music.path
                editor["backgroundMusicVolume"] = music.gain
            }
        } else if !changed, previous["musicChanged"] as? Bool == true,
                  let original = root["desktopOriginalMusic"] as? Fields {
            for key in keys { editor[key] = original[key] }
        }
        root["editorState"] = editor
    }

    static func render(_ request: Fields, track: Fields) throws -> Fields {
        guard let directory = request["directory"] as? String,
              let music = Self(track, directory: URL(fileURLWithPath: directory, isDirectory: true)) else {
            if request["exporting"] as? Bool == true, track["muted"] as? Bool != true {
                throw DesktopError.invalid("Background music is missing. Replace or remove it in Audio before exporting.")
            }
            return [:]
        }
        guard music.gain > 0 else { return [:] }
        return ["musicPath": music.path, "musicFrames": music.frames, "musicVolume": music.gain]
    }
}
