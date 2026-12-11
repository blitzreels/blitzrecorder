import XCTest
import BlitzRecorderDomain
@testable import BlitzRecorderEngine

final class BlitzRecorderEngineTests: XCTestCase {
    func testAssemblesTranscriptAndMapsAcrossTimelineCuts() {
        let words: [TranscriptWord] = [
            .init(text: "Hello", startTime: 0.2, endTime: 0.5, confidence: 0.95, source: .microphone),
            .init(text: "world", startTime: 0.6, endTime: 1.0, confidence: 0.96, source: .microphone),
            .init(text: "cut", startTime: 2.2, endTime: 2.6, confidence: 0.90, source: .microphone),
            .init(text: "kept", startTime: 5.2, endTime: 5.7, confidence: 0.98, source: .microphone),
        ]
        let intervals: [DiarizedInterval] = [
            .init(speakerID: RecordingTranscriptAssembler.microphoneSpeakerID, startTime: 0, endTime: 6.0)
        ]

        let transcript = RecordingTranscriptAssembler.assemble(.init(
            mediaPath: "take/audio.m4a",
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            duration: 6.0,
            confidence: 0.95,
            text: "Hello world cut kept",
            suggestedTitle: "Demo",
            words: words,
            diarizedIntervals: intervals
        ))

        XCTAssertEqual(transcript.speakers.first?.name, "You")
        XCTAssertEqual(transcript.wordCount, 4)

        let timeMap = TimelineTimeMap(
            takeDuration: MediaTime(seconds: 6.0),
            cuts: [TimelineCut(start: 2.0, end: 5.0, kind: .manual, source: .user)]
        )
        let edited = transcript.mappedToEditedTimeline(timeMap)
        XCTAssertEqual(edited.words?.map(\.text), ["Hello", "world", "kept"])
        XCTAssertEqual(edited.duration, 3.0, accuracy: 0.01)
    }

    func testChunkedRetakeDetectorFindsRepeatedTake() {
        let pieces: [ChunkedRetakeDetector.TranscribedPiece] = [
            .init(start: 0.5, end: 2.2, text: "Today we are going to build"),
            .init(start: 2.8, end: 5.4, text: "Today we are going to build the Windows port cleanly"),
        ]
        let retakes = ChunkedRetakeDetector.detect(pieces: pieces)
        XCTAssertEqual(retakes.count, 1)
        XCTAssertEqual(retakes[0].kind, .retake)
        XCTAssertEqual(retakes[0].start, 0.5, accuracy: 0.01)
        XCTAssertEqual(retakes[0].end, 2.7, accuracy: 0.01)
    }

    func testLiveEchoFilterStripsMirroredCallWords() {
        let call: [TranscriptWord] = [
            .init(text: "Welcome", startTime: 1.0, endTime: 1.3, confidence: 0.9),
            .init(text: "everyone", startTime: 1.4, endTime: 1.7, confidence: 0.9),
            .init(text: "today", startTime: 1.8, endTime: 2.1, confidence: 0.9),
        ]
        let mic = call
        let filtered = LiveEchoFilter.filtered(.init(microphone: mic, call: call))
        XCTAssertTrue(filtered.isEmpty)
    }

    func testSpeakerIdentityDetectsSelfIntroduction() {
        let seg = RecordingTranscript.Segment(
            id: UUID(),
            speakerID: "Speaker 2",
            startTime: 0,
            endTime: 3,
            text: "Hi, my name is Camille and I build apps.",
            confidence: 0.92
        )
        let suggestion = SpeakerIdentity.introduction(.init(speakerID: "Speaker 2", segments: [seg]))
        XCTAssertEqual(suggestion?.name, "Camille")
    }

    func testStudioBridgeOpensMacTakeAndPreservesUnknownKeysOnSave() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("br-bridge-test-\(UUID().uuidString)", isDirectory: true)
        let takeDir = tempRoot.appendingPathComponent("take-mac-sample", isDirectory: true)
        try FileManager.default.createDirectory(at: takeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let macProjectJSON = """
        {
          "version": 1,
          "title": "Mac Studio Take",
          "macOnlyMetadata": { "preserved": true },
          "sources": [
            { "role": "screen", "path": "screen.mov" },
            { "role": "camera", "path": "camera.mov" }
          ],
          "cuts": [],
          "scene": {
            "canvasWidth": 1920,
            "canvasHeight": 1080,
            "screen": { "x": 0, "y": 0, "width": 1, "height": 1 },
            "camera": { "x": 0.68, "y": 0.68, "width": 0.28, "height": 0.28 },
            "cameraShape": "circle"
          }
        }
        """
        try Data(macProjectJSON.utf8).write(to: takeDir.appendingPathComponent(TakeFolderLayout.projectName))
        try Data("stub".utf8).write(to: takeDir.appendingPathComponent("screen.mov"))
        try Data("stub".utf8).write(to: takeDir.appendingPathComponent("camera.mov"))

        let takes = StudioBridge.scanTakes(in: tempRoot)
        XCTAssertEqual(takes.count, 1)
        XCTAssertEqual(takes[0].title, "Mac Studio Take")
        XCTAssertEqual(takes[0].scene.cameraShape, .circle)

        var updatedScene = takes[0].scene
        updatedScene.canvasPadding = 0.08
        try StudioBridge.saveProjectEdits(in: takeDir, scene: updatedScene, cuts: [])

        let savedRaw = try Data(contentsOf: takeDir.appendingPathComponent(TakeFolderLayout.projectName))
        let savedObj = try XCTUnwrap(JSONSerialization.jsonObject(with: savedRaw) as? [String: Any])
        let macOnly = try XCTUnwrap(savedObj["macOnlyMetadata"] as? [String: Any])
        XCTAssertEqual(macOnly["preserved"] as? Bool, true)

        let reopened = try StudioBridge.openTake(at: takeDir)
        XCTAssertEqual(reopened.take.scene.canvasPadding, 0.08, accuracy: 0.0001)
        XCTAssertEqual(reopened.renderScene.layers.count, 2)
    }

    func testHiddenCameraSurvivesReopenAndMalformedProjectsArePreserved() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for file in ["screen.mp4", "camera.mp4"] {
            try Data().write(to: directory.appendingPathComponent(file))
        }
        try StudioBridge.saveProjectEdits(in: directory, scene: PortableSceneSnapshot(portableLayout: .screenOnly), cuts: [])
        let reopened = try StudioBridge.openTake(at: directory)
        XCTAssertNotNil(reopened.take.cameraPath)
        XCTAssertFalse(reopened.take.scene.cameraEnabled)
        XCTAssertTrue(reopened.take.scene.screenEnabled)
        let project = directory.appendingPathComponent(TakeFolderLayout.projectName)
        let original = Data("{".utf8)
        try original.write(to: project)
        XCTAssertThrowsError(try StudioBridge.saveProjectEdits(in: directory, scene: .cameraOnly, cuts: []))
        XCTAssertThrowsError(try StudioBridge.saveCaptions(in: directory, captions: .empty))
        XCTAssertEqual(try Data(contentsOf: project), original)
    }

    func testWave2PresetsClampsAndStabilizer() {
        XCTAssertEqual(CaptureLayout.horizontal.aspectRatio, 16.0 / 9.0, accuracy: 0.0001)
        XCTAssertEqual(ScenePreset.defaultPreset(for: .vertical), .screenTop50)

        let shorts = ScenePreset.screenTop50.portableSnapshot(for: .vertical)
        XCTAssertEqual(shorts.canvasWidth, 1080)
        XCTAssertEqual(shorts.canvasHeight, 1920)
        XCTAssertTrue(shorts.screenEnabled && shorts.cameraEnabled)

        XCTAssertEqual(CaptureValueClamps.gain(5.0), 2.0)
        XCTAssertNil(CaptureValueClamps.persistedScreenCrop(DomainRect(x: 0, y: 0, width: 1, height: 1)))

        var stabilizer = AspectRatioStabilizer()
        XCTAssertEqual(stabilizer.feed(16.0 / 9.0), 16.0 / 9.0, accuracy: 0.0001)
        for _ in 0..<7 {
            XCTAssertEqual(stabilizer.feed(4.0 / 3.0), 16.0 / 9.0, accuracy: 0.0001)
        }
        XCTAssertEqual(stabilizer.feed(4.0 / 3.0), 4.0 / 3.0, accuracy: 0.0001)

        let reply = StudioBridge.handleJSON(#"{"command":"applyPreset","preset":"Webcam Left","layout":"YouTube 16:9"}"#)
        XCTAssertTrue(reply.contains("\"ok\":true"))
        XCTAssertTrue(reply.contains("\"canvasWidth\":1920"))
    }

    func testStudioBridgeComputeTimeMapAndApplyMistakeCuts() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("blitz-mistake-cuts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        FileManager.default.createFile(atPath: dir.appendingPathComponent("screen.mp4").path, contents: Data([0]))
        let transcript = RecordingTranscript(
            version: 1,
            id: UUID(),
            mediaPath: "screen.mp4",
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            duration: 12.0,
            confidence: 0.95,
            text: "um hello world",
            suggestedTitle: "Intro",
            speakers: [.init(id: "speaker-1", name: "Alex", context: "Host")],
            segments: [.init(id: UUID(), speakerID: "speaker-1", startTime: 1.0, endTime: 4.0, text: "um hello world", confidence: 0.95)],
            words: [
                .init(text: "um", startTime: 1.0, endTime: 1.4, confidence: 0.9, speakerID: "speaker-1", source: .microphone),
                .init(text: "hello", startTime: 1.6, endTime: 2.1, confidence: 0.98, speakerID: "speaker-1", source: .microphone),
                .init(text: "world", startTime: 2.2, endTime: 2.8, confidence: 0.98, speakerID: "speaker-1", source: .microphone)
            ]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(transcript).write(to: dir.appendingPathComponent("transcript.json"))

        let result = try StudioBridge.applyMistakeCuts(in: dir, kinds: ["filler"])
        XCTAssertEqual(result.addedCount, 1)
        XCTAssertEqual(result.cuts.count, 1)
        XCTAssertEqual(result.timeMap.takeDuration, 12.0, accuracy: 0.01)
        XCTAssertLessThan(result.timeMap.editedDuration, 12.0)

        let second = try StudioBridge.applyMistakeCuts(in: dir, kinds: ["filler"])
        XCTAssertEqual(second.addedCount, 0)
        XCTAssertEqual(second.cuts.count, 1)

        let rpcIn = """
        {"command":"computeTimeMap","duration":10.0,"cuts":[{"id":"\(UUID().uuidString)","start":2.0,"end":4.5,"kind":"manual","source":"user","isEnabled":true}]}
        """
        let rpcOut = StudioBridge.handleJSON(rpcIn)
        XCTAssertTrue(rpcOut.contains("\"ok\":true"))
        XCTAssertTrue(rpcOut.contains("\"editedDuration\":7.5"))
    }

    func testWhisperImportAndCutAwareCaptionSrtExport() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("blitz-whisper-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        FileManager.default.createFile(atPath: dir.appendingPathComponent("screen.mp4").path, contents: Data([0]))
        let whisperJson = """
        {
          "transcription": [
            {
              "offsets": { "from": 500, "to": 2800 },
              "text": " Hello world.",
              "tokens": [
                { "text": "[_BEG_]", "offsets": { "from": 500, "to": 500 }, "p": 0.99 },
                { "text": " Hello", "offsets": { "from": 500, "to": 1400 }, "p": 0.96 },
                { "text": " world", "offsets": { "from": 1500, "to": 2500 }, "p": 0.95 },
                { "text": ".", "offsets": { "from": 2500, "to": 2800 }, "p": 0.95 }
              ]
            },
            {
              "offsets": { "from": 5000, "to": 7200 },
              "text": " Second line.",
              "tokens": [
                { "text": " Second", "offsets": { "from": 5000, "to": 6000 }, "p": 0.97 },
                { "text": " line.", "offsets": { "from": 6100, "to": 7200 }, "p": 0.94 }
              ]
            }
          ]
        }
        """
        let whisperURL = dir.appendingPathComponent("whisper.json")
        try Data(whisperJson.utf8).write(to: whisperURL)

        let payload = try StudioBridge.importWhisperJson(in: dir, whisperJsonURL: whisperURL, fallbackDuration: 8.0)
        XCTAssertEqual(payload.transcript?.words?.count, 4)
        XCTAssertEqual(payload.captions.cues.count, 2)
        XCTAssertEqual(payload.captions.cues.first?.text, "Hello world.")

        // Cut out 3.0..5.0s so the second caption shifts 2.0s earlier in exported SRT!
        let cut = TimelineCut(start: 3.0, end: 5.0, kind: .manual, source: .user, isEnabled: true)
        var track = payload.captions
        track.isEnabled = true
        let exported = try StudioBridge.exportSrt(in: dir, captions: track, cuts: [cut], duration: 8.0)
        XCTAssertEqual(exported.cueCount, 2)
        let srtText = try String(contentsOfFile: exported.outputPath, encoding: .utf8)
        XCTAssertTrue(srtText.contains("00:00:00,500 --> 00:00:02,800"))
        XCTAssertTrue(srtText.contains("00:00:03,000 --> 00:00:05,200"))
        XCTAssertTrue(srtText.contains("Second line."))
    }

    func testPortableSilenceDetectionAndCursorZoomEvaluator() throws {
        // 4 seconds of audio at 50ms frames: 0..1s speech (-18 dB), 1..3s silence (-65 dB), 3..4s speech (-16 dB)
        var rmsDb: [Double] = []
        for i in 0..<80 {
            rmsDb.append((i >= 20 && i < 60) ? -65.0 : -18.0)
        }
        var settings = SilenceRemovalSettings.standard
        settings.automaticThreshold = false
        settings.threshold = -40.0
        settings.minimumDuration = 0.5
        settings.paddingBefore = 0.2
        settings.paddingAfter = 0.2
        let cuts = PortableSilenceDetector.detect(rmsDb: rmsDb, frameDuration: 0.05, settings: settings)
        XCTAssertEqual(cuts.count, 1)
        XCTAssertEqual(cuts[0].kind, .silence)
        XCTAssertEqual(cuts[0].start, 1.2, accuracy: 0.06)
        XCTAssertEqual(cuts[0].end, 2.8, accuracy: 0.06)

        let track = PortableCursorTrack(samples: [
            PortableCursorSample(time: 1.0, x: 0.25, y: 0.30, clicked: false),
            PortableCursorSample(time: 2.0, x: 0.72, y: 0.40, clicked: true),
            PortableCursorSample(time: 2.5, x: 0.74, y: 0.42, clicked: false)
        ])
        let events = PortableCursorZoomEvaluator.buildEvents(from: track, targetScale: 1.8)
        XCTAssertEqual(events.count, 1)
        let before = PortableCursorZoomEvaluator.evaluate(events: events, at: 0.5)
        let peak = PortableCursorZoomEvaluator.evaluate(events: events, at: 2.6)
        XCTAssertEqual(before.scale, 1.0, accuracy: 0.001)
        XCTAssertEqual(peak.scale, 1.8, accuracy: 0.01)
        XCTAssertEqual(peak.centerX, 0.72, accuracy: 0.01)
    }
}
