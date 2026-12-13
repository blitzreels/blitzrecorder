import BlitzRecorderDomain
import Foundation

struct DesktopVideoBatch {
    struct Clip {
        let directory: URL
        let title: String
        let movie: DesktopAngleMedia
        let sound: DesktopAngleMedia?
        let onsets: DesktopAngleSync.Onsets?
    }

    struct Angle {
        let clip: Clip
        let match: DesktopAngleSync.Placement?
        var offset: Double { match?.offset ?? 0 }
        var drift: Double {
            guard let match, match.checks.count >= 2,
                  abs(match.drift) >= DesktopAngleSync.Placement.driftLimit,
                  abs(match.drift) <= 0.015, match.fitError <= 0.025 else { return 0 }
            return match.drift
        }
        var end: Double { offset + clip.movie.duration * (1 + drift) }
    }

    let root: URL
    let stage: URL
    let clips: [Clip]
    let failed: Int

    init(_ request: Fields) throws {
        let invalid = DesktopError.invalid("Choose videos to import into your recording library.")
        guard let path = request["root"] as? String, !path.isEmpty,
              let name = request["stage"] as? String,
              name.range(of: #"^\.BlitzRecorder-Import-[A-Za-z0-9_-]{6,80}$"#, options: .regularExpression) != nil,
              let entries = request["entries"] as? [Fields], !entries.isEmpty else { throw invalid }
        root = URL(fileURLWithPath: path, isDirectory: true)
        stage = root.appendingPathComponent(name, isDirectory: true)
        guard ProjectBackgroundImage.isFolder(stage) else { throw invalid }
        var seen = Set<String>()
        var valid: [Clip] = []
        for entry in entries {
            guard let leaf = entry["name"] as? String, let title = entry["title"] as? String,
                  leaf.range(of: #"^take-[A-Za-z0-9+-]{1,90}$"#, options: .regularExpression) != nil,
                  seen.insert(leaf).inserted else { throw invalid }
            let directory = stage.appendingPathComponent(leaf, isDirectory: true)
            guard ProjectBackgroundImage.isFolder(directory) else { throw invalid }
            let video = directory.appendingPathComponent("screen.mp4")
            let audio = directory.appendingPathComponent("audio.m4a")
            guard PhoneRecording.regular(video), let seconds = try? LibraryMetrics.movieSeconds(at: video),
                  seconds > 0 else { continue }
            let sound = PhoneRecording.regular(audio) ? DesktopAngleMedia(source: audio, duration: seconds) : nil
            let onsets = try? sound?.measure()
            valid.append(Clip(directory: directory, title: title.isEmpty ? "Imported video" : title,
                              movie: DesktopAngleMedia(source: video, duration: seconds), sound: sound, onsets: onsets))
        }
        guard !valid.isEmpty else { throw invalid }
        clips = valid
        failed = (request["failed"] as? Int ?? 0) + entries.count - valid.count
    }

    func matched() -> [Angle] {
        let heard = clips.filter { ($0.onsets?.speechLevel ?? -120) > -85 }
        guard heard.count >= 2, let reference = heard.max(by: {
            ($0.onsets?.speechLevel ?? -120) < ($1.onsets?.speechLevel ?? -120)
        }), let first = reference.onsets else { return [] }
        var angles = [Angle(clip: reference, match: nil)]
        for clip in heard where clip.directory != reference.directory && angles.count < 9 {
            guard let onsets = clip.onsets,
                  let match = DesktopAngleSync.place(.init(reference: first, other: onsets)),
                  match.confidence >= 0.5 else { continue }
            angles.append(Angle(clip: clip, match: match))
        }
        return angles.count < 2 ? [] : angles.sorted { $0.offset < $1.offset }
    }

    func finish() throws -> Fields {
        var synced = matched()
        var results = [String]()
        var separate = false
        if !synced.isEmpty {
            do {
                results.append(try group(synced).path)
            } catch {
                synced.removeAll()
                separate = true
            }
        }
        let grouped = Set(synced.map { $0.clip.directory })
        var errors = failed
        for clip in clips where !grouped.contains(clip.directory) {
            do {
                let folder = try makeProject { directory in
                    try clip.movie.copy(to: directory.appendingPathComponent("screen.mp4"))
                    try clip.sound?.copy(to: directory.appendingPathComponent("audio.m4a"))
                    let project = try DesktopProject(request: ["directory": directory.path])
                    var record: Fields = ["version": 1, "title": clip.title, "cuts": [Fields]()]
                    try project.includeSources(&record)
                    _ = try project.write(record)
                }
                results.append(folder.path)
            } catch { errors += 1 }
        }
        guard let first = results.first else { throw DesktopError.invalid("Could not save these videos in the library.") }
        return ["takeDir": first, "directories": results, "failed": errors, "synced": synced.count,
                "checkSync": synced.contains { $0.match?.isConfident == false }, "separate": separate]
    }

    private func makeProject(_ write: (URL) throws -> Void) throws -> URL {
        let manager = FileManager.default
        let destination = root.appendingPathComponent(TakeFolderLayout.takeDirectoryName(), isDirectory: true)
        let folder = stage.appendingPathComponent("ready-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        var published = false
        defer { if !published { try? manager.removeItem(at: folder) } }
        try TakeJSON.write(TakeManifest(), to: folder.appendingPathComponent(TakeFolderLayout.takeManifestName))
        try write(folder)
        try manager.moveItem(at: folder, to: destination)
        published = true
        return destination
    }

    private func group(_ angles: [Angle]) throws -> URL {
        let start = angles.map(\.offset).min() ?? 0
        let duration = (angles.map(\.end).max() ?? 0) - start
        return try makeProject { folder in
            var records = [Fields]()
            for (index, angle) in angles.enumerated() {
                let role = index == 0 ? "camera" : "camera-\(index + 1)"
                let offset = max(0, angle.offset - start)
                func target(_ file: String) -> DesktopAngleMedia.Output {
                    .init(file: folder.appendingPathComponent(file), offset: offset, length: duration, drift: angle.drift)
                }
                try angle.clip.movie.alignedVideo(target(role + ".mp4"))
                if let sound = angle.clip.sound {
                    let file = "microphone-\(index + 1).m4a"
                    try sound.alignedAudio(target(file))
                    if angle.match == nil {
                        try DesktopAngleMedia(source: folder.appendingPathComponent(file), duration: duration)
                            .copy(to: folder.appendingPathComponent("audio.m4a"))
                    }
                }
                records.append(["role": role, "title": angle.clip.title, "offsetSeconds": offset, "end": angle.end - start,
                                "method": angle.match == nil ? "reference" : "audio", "drift": angle.drift,
                                "confidence": angle.match?.confidence ?? 1, "checkSync": angle.match?.isConfident == false])
            }
            let project = try DesktopProject(request: ["directory": folder.path])
            _ = try project.write(["version": 1, "title": groupTitle(angles), "importedAngles": records])
            let opening = try scenes(angles)
            _ = try DesktopProject(request: ["directory": folder.path]).save(opening)
        }
    }

    private func groupTitle(_ angles: [Angle]) -> String {
        var name = angles.first?.clip.title ?? ""
        for angle in angles.dropFirst() { name = name.commonPrefix(with: angle.clip.title, options: .caseInsensitive) }
        let characters = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let prefix = name.trimmingCharacters(in: characters)
        return prefix.count >= 3 ? prefix : "Multicam video"
    }

    private func scenes(_ angles: [Angle]) throws -> Fields {
        let start = angles.map(\.offset).min() ?? 0
        let times = Set(angles.flatMap { [$0.offset, $0.end] }).sorted()
        var sections = [Fields]()
        var previous = [Int]()
        for time in times {
            let rolling = Array(angles.indices.filter { angles[$0].offset <= time && angles[$0].end > time }.prefix(2))
            guard let first = rolling.first, rolling != previous else { continue }
            previous = rolling
            var scene = PortableSceneSnapshot.cameraOnly
            scene.canvasWidth = 1920
            scene.canvasHeight = 1080
            if rolling.count == 2 {
                scene.layerOrder = [.camera, .secondCamera]
                scene.cameraFrame = NormalizedRect(x: 0, y: 0, width: 0.5, height: 1)
                scene.secondCameraEnabled = true
                scene.secondCameraFrame = NormalizedRect(x: 0.5, y: 0, width: 0.5, height: 1)
            }
            var layout = try DesktopBridge.object(scene) as? Fields ?? [:]
            layout["cameraAngle"] = first + 1
            layout["secondCameraAngle"] = rolling.count == 2 ? rolling[1] + 1 : (first == 0 ? 2 : 1)
            if let last = sections.last?["time"] as? Double, time - start - last < 0.05 {
                sections[sections.count - 1]["layout"] = layout
            } else {
                sections.append(["time": time - start, "layout": layout])
            }
        }
        guard let initial = sections.first?["layout"] as? Fields else {
            throw DesktopError.invalid("The videos could not be aligned.")
        }
        let extras: Fields = ["cameraAngle": initial["cameraAngle"] ?? 1,
                              "secondCameraAngle": initial["secondCameraAngle"] ?? 2,
                              "segments": Array(sections.dropFirst())]
        return ["scene": initial, "extras": extras, "cuts": [Fields]()]
    }
}
