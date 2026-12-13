import BlitzRecorderDomain
import Foundation
import XCTest
@testable import DesktopBridge

final class DesktopBridgeTests: XCTestCase {
    func testDuckingFollowsTheEditedTimelineAndMergesPhrases() throws {
        var levels = [Double](repeating: -65, count: 100)
        for i in [8, 9, 20, 33, 34, 80] { levels[i] = -21 }
        let cut: Fields = ["id": UUID().uuidString, "start": 0.6, "end": 1.6,
                           "isEnabled": true, "kind": "manual", "source": "user"]
        let result = try call(["command": "musicDucking", "rmsDb": levels, "cuts": [cut], "duration": 5])
        let ranges = try XCTUnwrap(result["ranges"] as? [[String: Double]])
        XCTAssertEqual(ranges.count, 2)
        XCTAssertEqual(try XCTUnwrap(ranges.first?["start"]), 0.3, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(ranges.first?["end"]), 1.05, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(ranges.last?["start"]), 2.9, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(ranges.last?["end"]), 3.35, accuracy: 0.001)
    }

    private func call(_ request: Fields) throws -> Fields {
        let input = try JSONSerialization.data(withJSONObject: request)
        let reply = DesktopBridge.handleJSON(String(decoding: input, as: UTF8.self))
        let result = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? Fields)
        guard let payload = result["payload"] as? Fields else {
            throw DesktopError.invalid(result["error"] as? String ?? "Missing result")
        }
        return payload
    }

    private func preset(_ name: String) throws -> Fields {
        try call(["command": "applyPreset", "preset": name, "layout": "YouTube 16:9"])
    }

    func testLibraryTrashRestoreSurvivesRestartAndNeverReplacesARecording() throws {
        let manager = FileManager.default
        let home = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = home.appendingPathComponent("My recordings")
        defer { try? manager.removeItem(at: home) }
        let direct = root.appendingPathComponent("take-1")
        let nested = root.appendingPathComponent("BlitzRecorder Source Takes/Été")
        let elsewhere = home.appendingPathComponent("take-3")
        let other = root.appendingPathComponent("Documents")
        let missing = root.appendingPathComponent("take-invalid")
        let source = Data(#"{"sources":[{"role":"screen","path":"screen.mp4"}],"version":1}"#.utf8)
        for directory in [direct, nested, elsewhere, other, missing] {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            if directory != missing { try source.write(to: directory.appendingPathComponent("project.blitzrecorder.json")) }
            try Data([1, 2, 3]).write(to: directory.appendingPathComponent("screen.mp4"))
        }
        let base: Fields = ["root": root.path, "command": "libraryTrash"]
        var items = [direct, nested, elsewhere, other, missing]
        #if !os(Windows)
        let alias = root.appendingPathComponent("take-alias")
        try manager.createSymbolicLink(at: alias, withDestinationURL: elsewhere)
        items.append(alias)
        #endif
        let move = try call(base.merging(["action": "trash", "items": items.map(\.path)]) { _, new in new })
        XCTAssertEqual((move["errors"] as? [String])?.count, items.count - 2)
        XCTAssertEqual((move["items"] as? [Fields])?.count, 2)
        for item in [direct, nested] { XCTAssertFalse(manager.fileExists(atPath: item.path)) }
        for item in [elsewhere, other, missing] { XCTAssertTrue(manager.fileExists(atPath: item.path)) }
        let list = base.merging(["action": "list"]) { _, new in new }
        let ids = try XCTUnwrap(try call(list)["items"] as? [Fields]).compactMap { $0["id"] as? String }
        XCTAssertEqual(ids.count, 2)
        try Data([9]).write(to: direct)
        let restore = base.merging(["action":"restore", "items":ids]) { _,new in new }
        let result = try call(restore)
        XCTAssertEqual((result["errors"] as? [String])?.count, 1)
        XCTAssertEqual(try Data(contentsOf: direct), Data([9]))
        XCTAssertEqual(try Data(contentsOf: nested.appendingPathComponent("screen.mp4")), Data([1,2,3]))
        try manager.removeItem(at: direct)
        let repeated = try call(restore)
        XCTAssertEqual((repeated["items"] as? [Fields])?.count, 1)
        XCTAssertEqual(try Data(contentsOf: direct.appendingPathComponent("project.blitzrecorder.json")), source)
        XCTAssertEqual((try call(list)["items"] as? [Fields])?.count, 0)
    }

    func testOriginalMediaIncludesAnglesAndIsolatedInputsButSkipsLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["camera-2.mp4", "camera-12.mov","camera.mp4", "screen.mov", "microphone-1.wav",
                     "microphone-2.m4a", "system-audio.m4a", "audio.m4a", "export.mov", "camera-extra.mov"] {
            try Data(repeating: 1, count: 10).write(to: root.appendingPathComponent(name))
        }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("camera-3.mp4"), withIntermediateDirectories: false)
        #if !os(Windows)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("camera-5.mov"),
            withDestinationURL: root.appendingPathComponent("screen.mov"))
        #endif
        let rows = try DesktopLibrary.sourceFiles(in: root)
        XCTAssertEqual(rows.compactMap { $0["label"] as? String }, ["Screen", "Camera", "Camera 2", "Camera 12",
                    "Microphone mix", "Microphone 1", "Microphone 2", "System audio"])
        XCTAssertTrue(rows.allSatisfy { $0["bytes"] as? Int64 == 10 })
    }

    func testLibraryWaitsForFinalizedProjectsAndKeepsInterruptedOriginalsPrivate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("take-interrupted")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: source.appendingPathComponent("screen.mp4"))
        let marker = source.appendingPathComponent(".blitzrecorder-recording")
        try Data().write(to: marker)
        let request: Fields = ["command": "desktopLibrary", "root": root.path]
        XCTAssertEqual((try call(request)["items"] as? [Fields])?.count, 0)
        let recovered = root.appendingPathComponent("take-recovered")
        try FileManager.default.createDirectory(at: recovered, withIntermediateDirectories: true)
        try Data().write(to: recovered.appendingPathComponent("screen.mp4"))
        XCTAssertEqual((try call(request)["items"] as? [Fields])?.count, 1)
        try FileManager.default.removeItem(at: marker)
        XCTAssertEqual((try call(request)["items"] as? [Fields])?.count, 2)
    }

    func testSearchAcrossNestedTakesAndStatusFilters() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("BlitzRecorder Source Takes/Demo")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data().write(to: source.appendingPathComponent("screen.mov"))
        try Data(#"{"text":"Bienvenue à Montréal."}"#.utf8).write(to: source.appendingPathComponent("transcript.json"))
        try Data(#"{"desktopEditedAt":"2026-09-10","exports":[{"width":1280}]}"#.utf8)
            .write(to: source.appendingPathComponent("project.blitzrecorder.json"))
        let library = try call(["command": "desktopLibrary", "root": root.path])
        let items = try XCTUnwrap(library["items"] as? [Fields])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?["edited"] as? Bool, true)
        XCTAssertEqual(items.first?["exported"] as? Bool, true)
        let result = try call(["command": "desktopLibrary", "root": root.path, "search": "MONTREAL"])
        XCTAssertEqual(result["matches"] as? [String], [try XCTUnwrap(items.first?["directory"] as? String)])
        let empty = try call(["command": "desktopLibrary", "root": root.path, "search": "unspoken"])
        XCTAssertEqual(empty["matches"] as? [String], [])
    }

    func testSilencePreviewProtectsSpeechAndDoesNotSaveCuts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("camera.mp4"))
        let file = root.appendingPathComponent("project.blitzrecorder.json")
        let original = Data(#"{"untouched":true}"#.utf8)
        try original.write(to: file)
        let settings: Fields = ["automaticThreshold": true, "threshold": -42, "minimumDuration": 0.3,
                                "paddingBefore": 0.15, "paddingAfter": 0.15, "linkedPadding": true,
                                "intensity": 2, "minimumAudio": 0.2, "customized": false]
        var request: Fields = ["command": "previewSilence", "directory": root.path, "duration": 6,
                              "settings": settings, "rmsDb": Array(repeating: -25.0, count: 120)]
        XCTAssertTrue(try XCTUnwrap(try call(request)["pauses"] as? [Fields]).isEmpty)
        let sound = Array(repeating: -15.0, count: 20)
        let silence = Array(repeating: -80.0, count: 80)
        request["rmsDb"] = sound + silence + sound
        let pauses = try XCTUnwrap(try call(request)["pauses"] as? [Fields])
        XCTAssertEqual(pauses.count, 1)
        XCTAssertEqual(pauses.first?["kind"] as? String, "silence")
        XCTAssertEqual(pauses.first?["source"] as? String, "auto")
        XCTAssertEqual(try XCTUnwrap(pauses.first?["start"] as? Double), 1.15, accuracy: 0.001)
        let input = root.appendingPathComponent("whisper.json")
        try Data(#"{"transcription":[{"text":" Quiet words","offsets":{"from":2000,"to":3900}}]}"#.utf8).write(to: input)
        _ = try call(["command": "importWhisperJson", "directory": root.path, "duration": 6,
                      "whisperJsonPath": input.path])
        let protected = try XCTUnwrap(try call(request)["pauses"] as? [Fields])
        XCTAssertFalse(protected.isEmpty)
        for pause in protected {
            let start = try XCTUnwrap(pause["start"] as? Double)
            let end = try XCTUnwrap(pause["end"] as? Double)
            XCTAssertTrue(end <= 2.001 || start >= 3.899, "Speech inside \(start)–\(end)")
        }
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testSpeechCombinesBothSourcesAndSupportsRenamingMergingAndReopening() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("screen.mp4"))
        let mic = root.appendingPathComponent("mic.json")
        let system = root.appendingPathComponent("system.json")
        try Data(#"{"transcription":[{"text":" I am presenting our design","offsets":{"from":100,"to":1900}}]}"#.utf8)
            .write(to: mic)
        try Data(#"{"transcription":[{"text":" Looks good from here","offsets":{"from":2200,"to":3900}}]}"#.utf8)
            .write(to: system)
        let tracks = [["audioSource": "systemAudio", "whisperJsonPath": system.path],
                      ["audioSource": "microphone", "whisperJsonPath": mic.path]]
        let request: Fields = ["command": "importWhisperJson", "directory": root.path, "duration": 4,
                               "whisperSources": tracks]
        let payload = try call(request)
        let transcript = try XCTUnwrap(payload["transcript"] as? Fields)
        let words = try XCTUnwrap(transcript["words"] as? [Fields])
        XCTAssertEqual(words.first?["source"] as? String, "microphone")
        XCTAssertEqual(words.last?["source"] as? String, "systemAudio")
        let who = try XCTUnwrap(words.last?["speakerID"] as? String)
        let presenter = try XCTUnwrap(words.first?["speakerID"] as? String)
        XCTAssertNotEqual(who, presenter)
        XCTAssertEqual(transcript["suggestedTitle"] as? String, "I am presenting our design Looks good from here")
        let identifier = try XCTUnwrap(transcript["id"] as? String)
        var change: Fields = ["command": "editTranscriptSpeaker", "transcriptID": identifier, "directory": root.path,
                              "speakerID": who, "name": "Sofia"]
        _ = try call(change)
        let stored = try XCTUnwrap(try call(["command": "openTake", "directory": root.path])["transcript"] as? Fields)
        XCTAssertEqual((stored["speakers"] as? [Fields])?.first { $0["id"] as? String == who }?["name"] as? String, "Sofia")
        change["mergeInto"] = presenter
        let merged = try XCTUnwrap(try call(change)["transcript"] as? Fields)
        XCTAssertEqual((merged["speakers"] as? [Fields])?.count, 1)
        XCTAssertTrue(try XCTUnwrap(merged["words"] as? [Fields]).allSatisfy { $0["speakerID"] as? String == presenter })
        XCTAssertThrowsError(try call(change))
        _ = try call(request)
        XCTAssertThrowsError(try call(change))
        let hints = try call(["command": "desktopSpeechPlan", "vocabulary": "BlitzRecorder,  Noah\nNOAH",
                              "speakerNames": ["Noah", "Sofia"]])
        XCTAssertEqual(hints["prompt"] as? String, "BlitzRecorder, Noah, Sofia")
    }

    func testSpeechImportPreservesManualCaptionsAndPriorTranscriptOnSilence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("camera.mp4"))
        let file = root.appendingPathComponent("project.blitzrecorder.json")
        let manual = Data(#"{"captions":{"cues":[],"isEnabled":false,"style":"outline","size":"small","position":"top"}}"#.utf8)
        try manual.write(to: file)
        let input = root.appendingPathComponent("whisper.json")
        let transcript = root.appendingPathComponent("transcript.json")
        let request: Fields = ["command": "importWhisperJson", "directory": root.path, "duration": 3,
                               "whisperJsonPath": input.path]
        try Data(#"{"transcription":[{"text":" Bonjour Bruxelles","offsets":{"from":100,"to":2100}}]}"#.utf8).write(to: input)
        let payload = try call(request)
        XCTAssertFalse(try XCTUnwrap(payload["cues"] as? [Fields]).isEmpty)
        let stored = try Data(contentsOf: transcript)
        XCTAssertTrue(String(decoding: stored, as: UTF8.self).contains("camera.mp4"))
        try Data(#"{"transcription":[]}"#.utf8).write(to: input)
        XCTAssertThrowsError(try call(request))
        XCTAssertEqual(try Data(contentsOf: transcript), stored)
        XCTAssertEqual(try Data(contentsOf: file), manual)
        let metadata = try call(["command": "desktopMetadata", "directory": root.path])
        XCTAssertEqual((metadata["captions"] as? Fields)?["cues"] as? [String], [])
        let auto = try call(["command": "desktopCaptionCues", "directory": root.path])
        XCTAssertEqual((auto["cues"] as? [Fields])?.first?["text"] as? String, "Bonjour Bruxelles")
    }

    func testCaptionTimingBeforeAndAfterACutAndSidecarVersions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cut: Fields = ["id": UUID().uuidString, "start": 0.5, "end": 1.5, "kind": "manual",
                           "source": "user", "isEnabled": true]
        let cue: Fields = ["id": UUID().uuidString, "start": 0.25, "end": 2.5, "text": "Bonjour", "words": []]
        let replacement: Fields = ["id": UUID().uuidString, "start": 1.75, "end": 2, "text": "À tous", "words": []]
        let captions: Fields = ["isEnabled": true, "cues": [cue, replacement]]
        var request: Fields = ["command": "desktopCaptionTimeline", "directory": root.path,
                               "captions": captions, "cuts": [cut], "duration": 3]
        let result = try XCTUnwrap(try call(request)["cues"] as? [Fields])
        XCTAssertEqual(result.compactMap { $0["text"] as? String }, ["Bonjour", "Bonjour", "À tous", "Bonjour"])
        XCTAssertEqual(result.compactMap { $0["start"] as? Double }, [0.25, 1.5, 1.75, 2])
        request["command"] = "exportDesktopSubtitles"
        for format in ["vtt", "srt"] {
            request["format"] = format
            let name = try XCTUnwrap(try call(request)["name"] as? String)
            let saved = try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
            XCTAssertTrue(saved.contains("À tous"))
            XCTAssertTrue(saved.contains(format == "srt" ? "00:00:00,750 --> 00:00:01,000" : "00:00:00.750 --> 00:00:01.000"))
            XCTAssertEqual(try call(request)["name"] as? String, "captions-2.\(format)")
        }
    }

    func testCaptionBatchOnlyAcceptsItsOwnImagesInOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let command = "desktopCaptionImages"
        let request: Fields = ["command": command, "action": "begin", "directory": root.path]
        let name = try XCTUnwrap(try call(request)["folder"] as? String)
        let folder = root.appendingPathComponent(name)
        let end: Fields = ["command": command, "action": "end", "folder": name]
        defer { _ = try? call(end) }
        XCTAssertThrowsError(try call(request))
        XCTAssertThrowsError(try call(["command": command, "action": "end", "folder": ".."]))
        let data = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="
        var batch: Fields = ["command": command, "action": "append", "index": 0,
                             "folder": name, "images": ["dGV4dA=="]]
        XCTAssertThrowsError(try call(batch))
        batch["images"] = [data]
        XCTAssertEqual(try call(batch)["count"] as? Int, 1)
        XCTAssertThrowsError(try call(batch))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("0.png").path))
        _ = try call(end)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testBackgroundImportTravelsWithProjectAndRejectsReferencesOutsideIt() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let images = DesktopImages(folder: root.appendingPathComponent("User/Backgrounds"))
        defer { try? manager.removeItem(at: root) }
        let image = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("ui/gradients/42-0.jpg")
        let data = try Data(contentsOf: image)
        let inputs: Fields = ["jpeg": data.base64EncodedString(), "thumbnail": data.prefix(2048).base64EncodedString()]
        let id = try XCTUnwrap(try images.store(inputs)["id"] as? String)
        XCTAssertEqual(images.recent().first?["id"] as? String, id)
        let project = root.appendingPathComponent("Movie")
        let blurred = id + "|blur=strong"
        let segments: [Fields] = [["time": 1.0, "layout": ["backdrop": blurred]]]
        let extras: Fields = ["segments": segments, "backdrop": "linen"]
        try images.attach(extras, in: project)
        try manager.removeItem(at: images.folder)
        let copy = try XCTUnwrap(images.find(blurred, directory: project.path))
        XCTAssertEqual(copy.blur, 0.035)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: copy.path)), data)
        let scene = try preset("Screen Fullscreen")
        let request: Fields = ["command": "resolveDesktopScene", "scene": scene, "extras": extras,
                               "directory": project.path, "exporting": true]
        let render = try call(request)
        XCTAssertEqual(render["backgroundStyle"] as? Int, 43)
        let sections = try XCTUnwrap(render["segments"] as? [Fields])
        let part = try XCTUnwrap(sections.last?["style"] as? Fields)
        XCTAssertEqual(part["backgroundImage"] as? String, copy.path)
        XCTAssertEqual(try XCTUnwrap(part["backgroundBlur"] as? Double), 0.035, accuracy: 1e-10)
        let file = URL(fileURLWithPath: copy.path)
        try manager.removeItem(at: file)
        XCTAssertThrowsError(try call(request))
        for invalid in [id + "|blur=abc", "image:../file.jpg", "image:" + file.lastPathComponent + ".txt",
                        "image:/tmp/test.jpg", "image:.." + file.lastPathComponent] {
            XCTAssertNil(images.find(invalid, directory: project.path))
        }
        #if !os(Windows)
        try manager.createSymbolicLink(at: file, withDestinationURL: image)
        XCTAssertNil(images.find(id, directory: project.path))
        try manager.removeItem(at: file.deletingLastPathComponent())
        try manager.createSymbolicLink(at: file.deletingLastPathComponent(), withDestinationURL: image.deletingLastPathComponent())
        XCTAssertFalse(ProjectBackgroundImage.isFolder(file.deletingLastPathComponent()))
        #endif
    }

    func testGentleMotionStaysWithTheSelectedSceneThroughMacTransfer() throws {
        let scene = try preset("Screen Fullscreen")
        let segments: [Fields] = [
            ["time": 0.6, "layout": ["backdrop": "electric", "backgroundAnimated": false] as Fields],
            ["time": 1.2, "layout": ["backdrop": "tide", "backgroundAnimated": true] as Fields]
        ]
        let extras: Fields = ["backdrop": "electric", "backgroundAnimated": true, "segments": segments]
        let request: Fields = ["command": "resolveDesktopScene", "scene": scene, "extras": extras]
        let render = try call(request)
        XCTAssertEqual(render["backgroundStyle"] as? Int, 140)
        let styles = try XCTUnwrap(render["segments"] as? [Fields]).compactMap { $0["style"] as? Fields }
        XCTAssertEqual(styles.compactMap { $0["backgroundStyle"] as? Int }, [140, 40, 41])
        let update = MacProject.Update(scene: scene, extras: extras, cuts: [], captions: nil, zoomEvents: [])
        let transfer = try MacProject.transfer(update)
        let native = try XCTUnwrap(transfer["sceneEvents"] as? [Fields])
        XCTAssertEqual(native.compactMap { ($0["scene"] as? Fields)?["canvasBackgroundAnimated"] as? Bool }, [true, false, false])
        XCTAssertEqual((transfer["settings"] as? Fields)?["canvasBackgroundAnimated"] as? Bool, true)
        let reopened = try XCTUnwrap(try MacProject(transfer)?.imported()["extras"] as? Fields)
        XCTAssertEqual(reopened["backgroundAnimated"] as? Bool, true)
        let options = try XCTUnwrap(try call(["command": "desktopBackgrounds"])["motion"] as? [String])
        XCTAssertEqual(options.count, 27)
        XCTAssertTrue(options.contains("electric"))
        XCTAssertFalse(options.contains("tide"))
        XCTAssertFalse(options.contains("macos-sonoma"))
    }

    func testBackgroundPresetsAndColorsSurviveSceneSwitches() throws {
        let catalog = try XCTUnwrap(try call(["command": "desktopBackgrounds"])["presets"] as? [[String: String]])
        XCTAssertEqual(catalog.count, 40)
        for preset in catalog {
            let code = try XCTUnwrap(DesktopBackground.code(try XCTUnwrap(preset["id"])))
            XCTAssertEqual(preset["file"], String(code))
        }
        let section: Fields = ["time": 1.25, "layout": ["backdrop": "color:11CCFF"]]
        let extras: Fields = ["backdrop": "ocean", "segments": [section]]
        let render = try call(["command": "resolveDesktopScene", "scene": try preset("Webcam Left"), "extras": extras])
        XCTAssertEqual(render["backgroundStyle"] as? Int, DesktopBackground.code("ocean"))
        let segments = try XCTUnwrap(render["segments"] as? [Fields])
        XCTAssertEqual((segments.last?["style"] as? Fields)?["backgroundStyle"] as? Int, -1 - 0x11ccff)
        XCTAssertNil(DesktopBackground.code("color:07AB9Z"))
        XCTAssertNil(DesktopBackground.code("image:other.jpg"))
    }

    func testExportContainerAndAudioQualitySurviveTransfer() throws {
        for (format, quality, bitrate) in [("mov", "high", 256_000), ("m4v", "studio", 320_000), ("mp4", "standard", 192_000)] {
            let scene = try preset("Camera Inset")
            let options: Fields = ["format": format, "audioQuality": quality, "changed": true, "targetMB": 10.0]
            let extras: Fields = ["exportRecipe": options]
            let result = try call(["command": "resolveDesktopScene", "scene": scene, "extras": extras,
                                   "editedDuration": 10.0, "exporting": true])
            XCTAssertEqual(result["audioBitrate"] as? Int, bitrate)
            XCTAssertEqual(result["outputFormat"] as? String, format)
            XCTAssertEqual(result["videoBitrate"] as? Int, 7_880_000 - bitrate)
            let transfer = try MacProject.transfer(.init(scene: scene, extras: extras, cuts: [], captions: nil, zoomEvents: []))
            let mac = try XCTUnwrap(MacProject(transfer))
            XCTAssertEqual(mac.settings["outputVideoFormat"] as? String, format)
            XCTAssertEqual(mac.settings["audioQuality"] as? String, quality)
            let imported = try mac.imported()["extras"] as? Fields
            let recipe = imported?["exportRecipe"] as? Fields
            XCTAssertEqual(recipe?["format"] as? String, format)
            XCTAssertEqual(recipe?["audioQuality"] as? String, quality)
        }
    }

    func testCameraResolutionAndCustomBitrateSurviveTransfer() throws {
        for edge in [720, 1080, 1440, 2160] {
            var scene = try preset("Camera Inset")
            scene["canvasWidth"] = edge
            scene["canvasHeight"] = edge * 16 / 9
            let extras: Fields = ["recordingQuality": ["edge": edge], "exportRecipe": ["videoBitrate": 31_500_000]]
            let result = try call(["command": "resolveDesktopScene", "scene": scene, "extras": extras, "exporting": true])
            XCTAssertEqual(result["videoBitrate"] as? Int, 31_500_000)
            let transfer = try MacProject.transfer(.init(scene: scene, extras: extras, cuts: [], captions: nil, zoomEvents: []))
            let mac = try XCTUnwrap(MacProject(transfer))
            XCTAssertEqual(mac.settings["outputResolution"] as? String, edge == 2160 ? "4K" : "\(edge)p")
            XCTAssertEqual(mac.dimensions.width, edge)
            XCTAssertEqual(mac.dimensions.height, edge * 16 / 9)
        }
    }

    func testPortableImportCarriesVerticalScenesAndFlagsCanvasMasks() throws {
        var scene = try preset("Camera Inset")
        scene["canvasWidth"] = 1080
        scene["canvasHeight"] = 1920
        scene["renderSettings"] = ["exportFps": 60, "camExposure": -0.75] as Fields
        let browser: Fields = ["options": ["enabled": true]]
        let segments: [Fields] = [["time": 0.6, "layout": ["pauseMessage": "Stand by"]],
                                  ["time": 1.8, "layout": ["pauseMessage": ""]]]
        let mask: Fields = ["x": 0.5, "y": 0.6, "width": 0.2, "height": 0.1, "source": "screen", "style": "blur"]
        let extra: Fields = ["segments": segments, "browserPrivacy": browser, "masks": [mask],
                             "zoomKeyframes": [Fields](), "cursor": ["cursorScale": 1.25]]
        let transfer = try MacProject.transfer(.init(scene: scene, extras: extra, cuts: [], captions: nil, zoomEvents: []))
        let mac = try XCTUnwrap(MacProject(transfer))
        XCTAssertEqual(mac.settings["layout"] as? String, "Shorts 9:16")
        XCTAssertEqual(mac.settings["framesPerSecond"] as? Int, 60)
        XCTAssertEqual(mac.events.compactMap { $0["time"] as? Double }, [0, 0.6, 1.8])
        XCTAssertEqual((mac.timeline["zoom"] as? Fields)?["generatedFromCursor"] as? Bool, false)
        XCTAssertEqual((mac.timeline["privacyMasks"] as? [Fields])?.first?["style"] as? String, "Blur")
        XCTAssertEqual(((mac.timeline["chromePrivacy"] as? Fields)?["options"] as? Fields)?["extraHeight"] as? Int, 0)
        XCTAssertEqual(transfer["hasCanvasMasks"] as? Bool, false)
        let reopened = try mac.imported()
        XCTAssertEqual((reopened["renderSettings"] as? Fields)?["camExposure"] as? Double, -0.75)
        var whole = mask
        whole["source"] = "canvas"
        let unsupported = try MacProject.transfer(.init(scene: scene, extras: ["masks": [whole]],
                                                       cuts: [], captions: nil, zoomEvents: []))
        XCTAssertEqual(unsupported["hasCanvasMasks"] as? Bool, true)
    }

    func testSwappedCameraAnglesKeepTheirOwnAspectAndNativeFeeds() throws {
        var scene = try preset("Webcam Fullscreen")
        scene["cameraContentMode"] = "fit"
        scene["canvasPadding"] = 0.0
        let first = ["x": 0.0, "y": 0.0, "width": 0.5, "height": 1.0]
        let second = ["x": 0.5, "y": 0.0, "width": 0.5, "height": 1.0]
        let pair: Fields = ["cameraEnabled": true, "secondCameraEnabled": true, "screenEnabled": false,
                            "cameraAngle": 2, "secondCameraAngle": 1, "cameraFrame": first, "secondCameraFrame": second]
        let parts: [Fields] = [["time": 1.0, "layout": pair]]
        let extras: Fields = ["segments": parts, "cameraAngle": 1]
        let inputs = ["camera": ["width": 1920, "height": 1080], "camera-2": ["width": 720, "height": 1280]]
        let render = try call(["command": "resolveDesktopScene", "scene": scene, "inputs": inputs, "extras": extras])
        let layers = try XCTUnwrap(render["segments"] as? [Fields])
        let resolved = try XCTUnwrap(layers.last?["style"] as? Fields)
        XCTAssertEqual(resolved["cameraAngle"] as? Int, 2)
        XCTAssertEqual(resolved["layerOrder"] as? [String], ["camera", "secondCamera"])
        XCTAssertEqual(try XCTUnwrap(resolved["cameraH"] as? Double), 1.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(resolved["secondCameraH"] as? Double), 0.5, accuracy: 0.001)
        let transfer = try MacProject.transfer(.init(scene: scene, extras: extras, cuts: [], captions: nil, zoomEvents: []))
        let mac = try XCTUnwrap(MacProject(transfer))
        let last = try XCTUnwrap(mac.events.last?["scene"] as? Fields)
        XCTAssertEqual(last["cameraFeed"] as? String, "camera-2")
        XCTAssertEqual(last["secondCameraFeed"] as? String, "camera")
        let reopened = try XCTUnwrap(mac.imported()["extras"] as? Fields)
        let segments = try XCTUnwrap(reopened["segments"] as? [Fields])
        let layout = try XCTUnwrap(segments.first?["layout"] as? Fields)
        XCTAssertEqual(layout["cameraAngle"] as? Int, 2)
        XCTAssertEqual(layout["secondCameraAngle"] as? Int, 1)
        XCTAssertEqual(layout["secondCameraEnabled"] as? Bool, true)
        XCTAssertEqual(layout["secondCameraFrame"] as? [String: Double], second)
        scene["secondCameraEnabled"] = true
        scene["secondCameraFrame"] = second
        XCTAssertThrowsError(try call(["command": "resolveDesktopScene", "scene": scene,
                                      "extras": ["cameraAngle": 2, "secondCameraAngle": 2]]))
    }

    func testTransitionsMatchMacCurvesAndKeepLeavingSourcesStill() throws {
        for (curve, middle) in [("linear", 0.5), ("quick", 0.6875), ("easeInOut", 0.5), ("glide", 0.5)] {
            let effect = try XCTUnwrap(try DesktopTransition(["curve": curve, "duration": 0.2] as Fields))
            XCTAssertEqual(effect.progress(0.1), middle, accuracy: 1e-8)
            XCTAssertEqual(effect.progress(0), 0)
            XCTAssertEqual(effect.progress(1), 1)
        }
        let scene = try preset("Camera Inset")
        let change: Fields = ["duration": 0.35, "curve": "easeInOut"]
        let sections: [Fields] = [["time": 1.0, "transition": change, "layout": ["pauseMessage": "Stand by"]],
                                  ["time": 1.175, "transition": change, "layout": ["pauseMessage": ""]]]
        let render = try call(["command": "resolveDesktopScene", "scene": scene, "extras": ["segments": sections]])
        let states = try XCTUnwrap(render["segments"] as? [Fields])
        let first = try DesktopTransition.style(at: 1.0, in: states[0])
        let middle = try DesktopTransition.style(at: 1.175, in: states[1])
        XCTAssertEqual(first["cameraW"] as? Double, middle["cameraW"] as? Double)
        XCTAssertEqual(first["screenY"] as? Double, middle["screenY"] as? Double)
        XCTAssertEqual(try XCTUnwrap(middle["cameraOpacity"] as? Double), 0.5, accuracy: 1e-8)
        let interrupted = try DesktopTransition.style(at: 1.175, in: states[2])
        XCTAssertEqual(try XCTUnwrap(middle["cameraOpacity"] as? Double),
                       try XCTUnwrap(interrupted["cameraOpacity"] as? Double), accuracy: 1e-12)
        let transfer = try MacProject.transfer(.init(scene: scene, extras: ["segments": sections], cuts: [], captions: nil, zoomEvents: []))
        let imported = try XCTUnwrap(MacProject(transfer)).imported()["extras"] as? Fields
        let restored = try XCTUnwrap(imported?["segments"] as? [Fields]).compactMap { $0["transition"] as? Fields }
        XCTAssertEqual(restored.compactMap { $0["duration"] as? Double }, [0.35, 0.35])
        XCTAssertEqual(restored.compactMap { $0["curve"] as? String }, ["easeInOut", "easeInOut"])
        XCTAssertThrowsError(try DesktopTransition(["duration": -0.5, "curve": "quick"] as Fields))
    }

    func testPauseSceneHasNoVisibleSourcesAndRestoresTheNextArrangement() throws {
        let scene = try preset("Camera Inset")
        let segments: [Fields] = [["time": 1.0, "layout": ["pauseMessage": "Stand by"]],
                                  ["time": 1.5, "layout": ["pauseMessage": ""]]]
        let render = try call(["command": "resolveDesktopScene", "scene": scene,
                               "inputs": [:] as Fields, "extras": ["segments": segments]])
        let states = try XCTUnwrap(render["segments"] as? [Fields]).compactMap { $0["style"] as? Fields }
        XCTAssertEqual(states.count, 3)
        XCTAssertEqual(states.compactMap { $0["cameraEnabled"] as? Bool }, [true, false, true])
        XCTAssertEqual(states.compactMap { $0["screenEnabled"] as? Bool }, [true, false, true])
        XCTAssertEqual(states.compactMap { $0["pauseMessage"] as? String }, ["Stand by"])
    }

    func testArbitraryZoomKeyframesArePreservedInPlaybackAndExport() throws {
        let scene = try preset("Screen Fullscreen")
        let keys: [Fields] = [0.0, 0.25, 0.44, 0.18].enumerated().map { index, amount in
            ["id": UUID().uuidString, "time": Double(index) / 2, "amount": amount,
             "position": ["x": Double(index) / 4, "y": -0.5], "easing": index == 1 ? "linear" : "easeInOut"]
        }
        var extras: Fields = ["zoomKeyframes": keys]
        var request: Fields = ["command": "resolveDesktopScene", "scene": scene, "extras": extras]
        for exporting in [false, true] {
            request["exporting"] = exporting
            let rendered = try XCTUnwrap(try call(request)["zoomKeyframes"] as? [Fields])
            XCTAssertTrue((rendered as NSArray).isEqual(to: keys))
        }
        extras["zoomEnabled"] = false
        request["extras"] = extras
        XCTAssertTrue(try XCTUnwrap(try call(request)["zoomKeyframes"] as? [Fields]).isEmpty)
        extras["zoomKeyframes"] = Array(keys.reversed())
        request["extras"] = extras
        XCTAssertThrowsError(try call(request))
    }

    func testSharedSceneResolution() throws {
        let scene = try preset("Camera Inset")
        let cameraOnly = try preset("Webcam Fullscreen")
        let args: Fields = ["command": "resolveDesktopScene", "scene": scene,
                            "inputs": ["screen": ["width": 1080, "height": 1920]],
                            "extras": ["segments": [["time": 2.5, "layout": cameraOnly]], "microphoneVolume": 0]]
        let render = try call(args)
        XCTAssertLessThan(try XCTUnwrap(render["screenW"] as? Double), 0.4)
        XCTAssertEqual(render["microphoneVolume"] as? Double, 0)
        let segments = try XCTUnwrap(render["segments"] as? [Fields])
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments.last?["time"] as? Double, 2.5)
        XCTAssertEqual((segments.last?["style"] as? Fields)?["screenEnabled"] as? Bool, false)
    }

    func testEditingKeepsProjectDataAndReadsLegacySettings() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("Édit \(UUID())", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let project = directory.appendingPathComponent("project.blitzrecorder.json")
        let initial: Fields = ["linuxEditor": ["notes": "legacy"], "settings": ["canvasPadding": 0.2],
                               "edits": ["markers": [1]], "future": true, "version": 1, "sources": []]
        try JSONSerialization.data(withJSONObject: initial).write(to: project)
        try Data([1]).write(to: directory.appendingPathComponent("export.mp4"))
        let request: Fields = ["directory": directory.path, "command": "desktopMetadata"]
        let original = try call(request)
        XCTAssertEqual((original["exports"] as? [Fields])?.first?["bytes"] as? Int, 1)
        XCTAssertEqual((original["extras"] as? Fields)?["notes"] as? String, "legacy")
        XCTAssertEqual((original["original"] as? Fields)?["canvasPadding"] as? Double, 0.2)
        var save: Fields = ["directory": directory.path, "command": "saveDesktopEdit", "scene": try preset("Camera Inset"),
                            "cuts": [], "extras": ["notes": "A / B"]]
        _ = try call(save)
        _ = try call(["command": "renameRecording", "directory": directory.path, "title": "  Été "])
        let data = try Data(contentsOf: project)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? Fields)
        XCTAssertEqual(root["title"] as? String, "Été")
        XCTAssertEqual(root["future"] as? Bool, true)
        XCTAssertEqual((root["edits"] as? Fields)?["markers"] as? [Int], [1])
        XCTAssertNil(root["linuxEditor"])
        XCTAssertNotNil(root["studioScene"])
        XCTAssertEqual((try call(request)["extras"] as? Fields)?["notes"] as? String, "A / B")
        save["captions"] = ["invalid": true]
        XCTAssertThrowsError(try call(save))
        XCTAssertEqual(data, try Data(contentsOf: project))
    }

    func testOpeningAndSavingMacSceneSequenceProtectsBothTracks() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("project.blitzrecorder.json")
        let camera: Fields = ["x": 0.1, "y": 0.7, "width": 0.3, "height": 0.2]
        let full: Fields = ["x": 0.0, "y": 0.0, "width": 1.0, "height": 1.0]
        let layout: Fields = ["screenFrame": full, "cameraFrame": camera,
                              "layerOrder": ["Screen", "Camera"], "cameraMask": "circle"]
        let first: Fields = ["enabledSources": ["Camera", "Screen"], "sceneLayout": layout,
                             "canvasBackgroundStyle": "ocean", "cameraCornerRadius": 0.08,
                             "screenCropAmount": ["x": 0.25, "y": 0], "sourceOpacities": ["Camera": 0.8]]
        var second = first
        second["enabledSources"] = ["Camera"]
        let events: [Fields] = [["time": 0.0, "scene": first], ["time": 2.0, "scene": second]]
        let cut: Fields = ["id": UUID().uuidString, "start": 2.1, "end": 2.7,
                           "kind": "manual", "source": "user", "enabled": true]
        let mask: Fields = ["id": UUID().uuidString, "style": "Blur", "source": "Camera",
                            "frame": [[0.1, 0.2], [0.4, 0.25]], "start": 0.3, "end": 2.5]
        let keys: [Fields] = [0.0, 0.5, 0.5, 0.0].enumerated().map { index, amount in
            ["id": UUID().uuidString, "time": Double(index) / 2, "amount": amount,
             "position": ["x": -0.9, "y": 0.25], "easing": "easeInOut"]
        }
        let zoom: Fields = ["keyframes": keys, "intensity": 2.0, "generatedFromCursor": false, "isEnabled": true]
        let timeline: Fields = ["cuts": [cut], "privacyMasks": [mask], "future": ["preserved"], "zoom": zoom,
                                "videoSplits": [1.0], "cameraFollowsZoom": true]
        let editor: Fields = ["mutedAudioSources": ["Microphone"], "audioLevels": ["systemAudio": 0.6]]
        let raw: Fields = ["version": 1, "sceneEvents": events, "timelineEdits": timeline, "editorState": editor,
                           "settings": ["layout": "Shorts 9:16"], "sources": []]
        try JSONSerialization.data(withJSONObject: raw).write(to: file)
        let metadata = try call(["command": "desktopMetadata", "directory": directory.path])
        let scene = try preset("Camera Inset").merging(try XCTUnwrap(metadata["scene"] as? Fields)) { _, v in v }
        XCTAssertEqual(scene["canvasWidth"] as? Int, 1080)
        XCTAssertEqual(scene["canvasHeight"] as? Int, 1920)
        XCTAssertEqual(scene["cameraShape"] as? String, "circle")
        XCTAssertEqual(scene["cameraOpacity"] as? Double, 0.8)
        let extras = try XCTUnwrap(metadata["extras"] as? Fields)
        XCTAssertEqual(extras["backdrop"] as? String, "ocean")
        XCTAssertEqual(extras["microphoneVolume"] as? Double, 0)
        XCTAssertEqual(extras["systemAudioVolume"] as? Double, 0.6)
        let importedKeys = try XCTUnwrap(extras["zoomKeyframes"] as? [Fields])
        XCTAssertEqual(importedKeys.count, keys.count)
        XCTAssertEqual(importedKeys[2]["id"] as? String, keys[2]["id"] as? String)
        let event = try XCTUnwrap((extras["manualZoom"] as? [Fields])?.first)
        XCTAssertEqual(event["targetScale"] as? Double, 2)
        XCTAssertEqual(try XCTUnwrap(event["centerX"] as? Double), 0.275, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(event["centerY"] as? Double), 0.5625, accuracy: 1e-6)
        let masks = try XCTUnwrap(extras["masks"] as? [Fields])
        XCTAssertEqual(masks.first?["source"] as? String, "camera")
        XCTAssertEqual(masks.first?["style"] as? String, "blur")
        let paint = try call(["command": "resolveDesktopScene", "scene": scene, "extras": extras])
        let parts = try XCTUnwrap(paint["segments"] as? [Fields])
        XCTAssertEqual(parts.count, 3)
        XCTAssertEqual((parts.last?["style"] as? Fields)?["screenEnabled"] as? Bool, false)
        XCTAssertEqual((parts.first?["style"] as? Fields)?["screenEnabled"] as? Bool, true)
        let cuts = try XCTUnwrap(metadata["cuts"] as? [Fields])
        XCTAssertEqual(cuts.first?["isEnabled"] as? Bool, true)
        _ = try call(["command": "saveDesktopEdit", "directory": directory.path, "scene": scene,
                      "extras": extras, "cuts": cuts])
        let updated = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Fields)
        let saved = try XCTUnwrap(updated["timelineEdits"] as? Fields)
        XCTAssertEqual(saved["future"] as? [String], ["preserved"])
        XCTAssertEqual((saved["cuts"] as? [Fields])?.first?["enabled"] as? Bool, true)
        XCTAssertEqual((saved["privacyMasks"] as? [Fields])?.first?["style"] as? String, "Blur")
        XCTAssertEqual((saved["privacyMasks"] as? [Fields])?.first?["frame"] as? [[Double]], [[0.1, 0.2], [0.4, 0.25]])
        let restoredZoom = try XCTUnwrap(saved["zoom"] as? Fields)
        XCTAssertEqual((restoredZoom["keyframes"] as? [Fields])?.first?["id"] as? String, keys.first?["id"] as? String)
        let reopened = try XCTUnwrap(try MacProject(updated)?.imported())
        XCTAssertEqual((reopened["extras"] as? Fields)?["backdrop"] as? String, "ocean")
        XCTAssertEqual((reopened["scene"] as? Fields)?["backgroundStyle"] as? String, "midnight")
        XCTAssertEqual((reopened["cuts"] as? [Fields])?.first?["id"] as? String, cut["id"] as? String)
    }

    func testDefaultTracksAreExplicitInMacProject() throws {
        let scene = try preset("Camera Inset")
        let transfer = try MacProject.transfer(.init(scene: scene, extras: [:], cuts: [], captions: nil, zoomEvents: []))
        let state = try XCTUnwrap(transfer["editorState"] as? Fields)
        XCTAssertEqual(state["hiddenVideoSources"] as? [String], [])
        XCTAssertEqual(state["mutedAudioSources"] as? [String], [])
    }

    func testTrackControlsPreserveScenesAndUnmutedGainAcrossMacTransfer() throws {
        let scene = try preset("Camera Inset")
        let segment: Fields = ["time": 0.3, "layout": ["cameraFrame": ["x": 0.1, "y": 0.1, "width": 0.3, "height": 0.3]]]
        let extras: Fields = ["hiddenVideoSources": ["Camera"], "microphoneVolume": 0.0,
                            "unmutedVolumes": ["microphone": 1.25], "segments": [segment]]
        let render = try call(["command": "resolveDesktopScene", "scene": scene, "extras": extras])
        let parts = try XCTUnwrap(render["segments"] as? [Fields])
        XCTAssertEqual(parts.compactMap { ($0["style"] as? Fields)?["cameraEnabled"] as? Bool }, [false, false])
        let transfer = try MacProject.transfer(.init(scene: scene, extras: extras, cuts: [], captions: nil, zoomEvents: []))
        let mac = try XCTUnwrap(MacProject(transfer))
        XCTAssertEqual(mac.editor["hiddenVideoSources"] as? [String], ["Camera"])
        XCTAssertTrue(mac.events.allSatisfy {
            (($0["scene"] as? Fields)?["enabledSources"] as? [String])?.contains("Camera") == true
        })
        let imported = try mac.imported()
        var values = try XCTUnwrap(imported["extras"] as? Fields)
        XCTAssertEqual(values["hiddenVideoSources"] as? [String], ["Camera"])
        XCTAssertEqual(values["microphoneVolume"] as? Double, 0)
        XCTAssertEqual((values["unmutedVolumes"] as? Fields)?["microphone"] as? Double, 1.25)
        values["hiddenVideoSources"] = [String]()
        let restored = try call(["command": "resolveDesktopScene", "scene": scene, "extras": values])
        let visible = try XCTUnwrap(restored["segments"] as? [Fields])
        XCTAssertEqual(visible.compactMap { ($0["style"] as? Fields)?["cameraEnabled"] as? Bool }, [true, true])
    }

    func testAudioSelectionSurvivesMacTransferAndRejectsBadRanges() throws {
        let scene = try preset("Camera Inset")
        let microphone: Fields = ["start": 2.0, "end": 3.5, "volume": 0.0, "source": "Microphone"]
        let system: Fields = ["start": 1.0, "end": 2.5, "volume": 0.35, "source": "System Audio"]
        let extras: Fields = ["audioRegions": [microphone, system]]
        let render = try call(["command": "resolveDesktopScene", "scene": scene, "extras": extras])
        let regions = try XCTUnwrap(render["audioRegions"] as? [Fields])
        XCTAssertEqual(regions.compactMap { $0["volume"] as? Double }, [0.35, 0])
        let transfer = try MacProject.transfer(.init(scene: scene, extras: extras, cuts: [], captions: nil, zoomEvents: []))
        let mac = try XCTUnwrap(MacProject(transfer))
        let imported = try XCTUnwrap(try mac.imported()["extras"] as? Fields)
        XCTAssertTrue((try DesktopScene.audioRegions(imported) as NSArray).isEqual(to: regions))
        for changes: Fields in [["source": "Camera"], ["end": 1], ["volume": 1.3]] {
            let bad = microphone.merging(changes) { _, value in value }
            XCTAssertThrowsError(try DesktopScene.audioRegions(["audioRegions": [bad]]))
        }
        XCTAssertThrowsError(try DesktopScene.audioRegions(["audioRegions": [microphone, microphone]]))
    }

    func testRecordingSummaryReadsMovieTimescaleAndRejectsBrokenAtoms() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let atom: [UInt8] = [0, 0, 0, 8] + Array("free".utf8)
        let movie: [UInt8] = [0, 0, 0, 36] + Array("moov".utf8)
        let header: [UInt8] = [0, 0, 0, 28] + Array("mvhd".utf8) + Array(repeating: 0, count: 12)
        let valid = atom + movie + header + [0, 0, 0, 100, 0, 0, 1, 44]
        try Data(valid).write(to: file)
        XCTAssertEqual(try LibraryMetrics.movieSeconds(at: file), 3)
        let extended: [UInt8] = [0, 0, 0, 1] + Array("moov".utf8) + [0, 0, 0, 0, 0, 0, 0, 56]
        let wide: [UInt8] = [0, 0, 0, 40] + Array("mvhd".utf8) + [1] + Array(repeating: 0, count: 19)
        try Data(extended + wide + [0, 0, 0, 60, 0, 0, 0, 0, 0, 0, 0, 90]).write(to: file)
        XCTAssertEqual(try LibraryMetrics.movieSeconds(at: file), 1.5)
        for malformed: [UInt8] in [Array(valid.dropLast()), atom, [0, 0, 0, 1], Array(valid.dropFirst(12))] {
            try Data(malformed).write(to: file)
            XCTAssertNil(try LibraryMetrics.movieSeconds(at: file))
        }
    }

    func testMaskDrawingUsesSourceCoordinatesAfterCropZoomAndTransition() throws {
        var scene = try preset("Screen Fullscreen")
        scene["screenContentMode"] = "fill"
        scene["canvasWidth"] = 1000
        scene["canvasHeight"] = 1000
        scene["canvasPadding"] = 0.0
        let key: Fields = ["time": 0.5, "amount": 0.5, "position": ["x": 1.0, "y": -1.0], "easing": "linear"]
        let layout: Fields = ["screenFrame": ["x": 0.5, "y": 0.0, "width": 0.5, "height": 1.0]]
        let segments: [Fields] = [["time": 1.0, "layout": layout, "transition": ["duration": 1.0, "curve": "linear"] as Fields]]
        let extras: Fields = ["zoomKeyframes": [key], "segments": segments]
        var query: Fields = ["command": "desktopGeometry", "scene": scene, "time": 0.5, "extras": extras,
                             "inputs": ["screen": ["width": 2000, "height": 1000]]]
        let layers = try XCTUnwrap(try call(query)["layers"] as? [Fields])
        let crop = try XCTUnwrap(layers.first?["uv"] as? [String: Double])
        XCTAssertEqual(layers.first?["source"] as? String, "screen")
        XCTAssertEqual(crop, ["x": 0.5, "y": 0.0, "width": 0.25, "height": 0.5])
        query["time"] = 1.5
        let middle = try XCTUnwrap(try call(query)["layers"] as? [Fields])
        XCTAssertEqual(middle.first?["frame"] as? [String: Double], ["x": 0.25, "y": 0.0, "width": 0.75, "height": 1.0])
        XCTAssertEqual(middle.first?["uv"] as? [String: Double], ["x": 0.5, "y": 0.0, "width": 0.1875, "height": 0.5])
        query["extras"] = ["pauseMessage": "Be right back"]
        XCTAssertEqual((try call(query)["layers"] as? [Fields])?.count, 0)
    }

    func testPopOutAndFullCutoutSurviveSceneChangesAndMacEdits() throws {
        var scene = try preset("Camera Inset")
        scene["cameraShape"] = "popout"
        scene["screenFrame"] = ["x": 0.0, "y": 0.0, "width": 1.0, "height": 0.55]
        scene["cameraFrame"] = ["x": 0.0, "y": 0.4, "width": 1.0, "height": 0.6]
        let changes: Fields = ["cameraShape": "rectangle", "cameraCutoutEnabled": true]
        let extras: Fields = ["segments": [["time": 0.5, "layout": changes] as Fields]]
        let render = try call(["command": "resolveDesktopScene", "scene": scene, "extras": extras])
        let layers = try XCTUnwrap(render["segments"] as? [Fields])
        XCTAssertEqual(layers.count, 2)
        let first = try XCTUnwrap(layers.first?["style"] as? Fields)
        let last = try XCTUnwrap(layers.last?["style"] as? Fields)
        XCTAssertEqual(try XCTUnwrap(first["cameraHeadroom"] as? Double), 0.25, accuracy: 1e-8)
        XCTAssertEqual(last["cameraHeadroom"] as? Double, 1)
        let transfer = try MacProject.transfer(.init(scene: scene, extras: extras, cuts: [], captions: nil, zoomEvents: []))
        let imported = try XCTUnwrap(MacProject(transfer)).importedCurrent()
        let main = try XCTUnwrap(imported["scene"] as? Fields)
        let controls = try XCTUnwrap(imported["extras"] as? Fields)
        let segment = try XCTUnwrap((controls["segments"] as? [Fields])?.first?["layout"] as? Fields)
        XCTAssertEqual(main["cameraShape"] as? String, "popout")
        XCTAssertEqual(controls["cameraCutoutEnabled"] as? Bool, false)
        XCTAssertEqual(segment["cameraShape"] as? String, "rectangle")
        XCTAssertEqual(segment["cameraCutoutEnabled"] as? Bool, true)
    }

    func testInvalidPrivacyDataFailsClosed() throws {
        let scene = try preset("Screen Fullscreen")
        let request: Fields = ["command": "resolveDesktopScene", "scene": scene,
                               "extras": ["masks": [["source": "missing", "style": "cover"]]]]
        XCTAssertThrowsError(try call(request))
        let crop = [[0.0, 0], [1, 0.5]]
        let browser: Fields = ["options": ["enabled": true, "bookmarks": true],
                               "samples": [["height": 1000, "crop": crop] as Fields]]
        let style = try call(["command": "resolveDesktopScene", "scene": scene,
                              "extras": ["browserPrivacy": browser]])
        let shield = try XCTUnwrap((style["masks"] as? [Fields])?.first)
        XCTAssertEqual(shield["height"] as? Double, 0.224)
        XCTAssertEqual(shield["source"] as? String, "screen")
    }
}
