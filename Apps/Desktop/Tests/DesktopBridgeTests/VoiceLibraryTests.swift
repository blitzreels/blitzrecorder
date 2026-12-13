import BlitzRecorderEngine
import Foundation
import XCTest
@testable import DesktopBridge

final class VoiceLibraryTests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func vector(_ index: Int) -> [Float] {
        var value = Array(repeating: Float.zero, count: 256)
        value[index] = 1
        return value
    }

    private func track(_ groups: [Int]) throws -> DesktopSpeakers {
        let segments = groups.enumerated().map { index, group in
            DesktopSpeakers.Window(start: Double(index * 3), end: Double(index * 3 + 2), embedding: vector(group))
        }
        let file = root.appendingPathComponent("speech.voices")
        try JSONEncoder().encode(segments).write(to: file)
        return try DesktopSpeakers(source: .systemAudio, duration: 60, path: file.path)
    }

    func testReturningVoiceAndTimestampCrossingSilence() throws {
        let track = try track([0, 1, 0])
        let turns = track.intervals(maximum: 16)
        XCTAssertEqual(turns.map(\.speakerID), ["sys-1", "sys-2", "sys-1"])
        let words = track.aligning([
            .init(text: "Ready?", startTime: 1.4, endTime: 2.01, confidence: 1),
            .init(text: "I", startTime: 2, endTime: 3, confidence: 1),
            .init(text: "am.", startTime: 3, endTime: 3.65, confidence: 1),
            .init(text: "Great", startTime: 6.25, endTime: 6.65, confidence: 1)
        ])
        XCTAssertEqual(words[1].startTime, 3)
        XCTAssertEqual(words[1].endTime, words[2].startTime)
        XCTAssertEqual(RecordingTranscriptAssembler.speakerID(word: words[1], intervals: turns), "sys-2")
        XCTAssertEqual(RecordingTranscriptAssembler.speakerID(word: words[3], intervals: turns), "sys-1")
    }

    func testTwoSpeakerOptionAndMalformedAnalysis() throws {
        let track = try track([0, 1, 2, 1, 0, 2])
        XCTAssertEqual(Set(track.intervals(maximum: 16).map(\.speakerID)).count, 3)
        XCTAssertEqual(Set(track.intervals(maximum: 2).map(\.speakerID)).count, 2)
        XCTAssertEqual(Set(track.intervals(maximum: 1).map(\.speakerID)).count, 1)
        let file = root.appendingPathComponent("bad.voices")
        try Data(#"[{"start":2,"end":1,"embedding":[1,2]}]"#.utf8).write(to: file)
        XCTAssertThrowsError(try DesktopSpeakers(source: .microphone, duration: 9, path: file.path))
    }

    func testVoiceIsOptInAndNamesSurviveRegeneration() throws {
        let folder = root.appendingPathComponent("private")
        let storage = VoiceLibrary(folder: folder)
        let speech = root.appendingPathComponent("speech.json")
        let analysis = root.appendingPathComponent("speech.voices")
        _ = try track([0, 0, 0])
        try Data(#"{"transcription":[{"text":" A long and clear sentence.","offsets":{"from":100,"to":7000}}]}"#.utf8)
            .write(to: speech)
        try Data().write(to: root.appendingPathComponent("screen.mp4"))
        try Data().write(to: root.appendingPathComponent("system-audio.m4a"))
        let project = try DesktopProject(request: ["directory": root.path])
        let request: Fields = ["whisperJsonPath": speech.path, "audioSource": "systemAudio",
                               "voicePath": analysis.path, "duration": 8.0]
        _ = try project.importSpeech(request)
        let first = try project.readTranscript()
        let speaker = try XCTUnwrap(first.speakers.first)
        let rename: Fields = ["transcriptID": first.id.uuidString, "speakerID": speaker.id, "name": "Alex"]
        _ = try project.editSpeaker(.init(fields: rename, library: storage, read: { _ in
            XCTFail("No sample can be saved before opt-in")
            return Data()
        }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        _ = try project.importSpeech(request)
        let refreshed = try project.readTranscript()
        XCTAssertEqual(refreshed.speakers.first?.name, "Alex")
        XCTAssertNotEqual(first.id, refreshed.id)
        XCTAssertThrowsError(try project.editSpeaker(.init(fields: rename, library: storage, read: { _ in Data() })))
        let memory: Fields = ["transcriptID": refreshed.id.uuidString, "speakerID": speaker.id,
                              "name": "Alex", "remember": true]
        _ = try project.editSpeaker(.init(fields: memory, library: storage, read: { sample in
            XCTAssertTrue(sample.path.hasSuffix("system-audio.m4a"))
            XCTAssertLessThanOrEqual(sample.duration, 12)
            return Data("RIFF0000WAVE".utf8) + Data(repeating: 0, count: 32000)
        }))
        let profile = try XCTUnwrap(storage.profiles().first)
        XCTAssertEqual(try project.readTranscript().speakers.first?.savedVoiceID, profile.id)
        XCTAssertEqual(profile.samples.count, 1)
        let voice = try XCTUnwrap(speaker.voice)
        XCTAssertEqual(voice.model, DesktopSpeakers.model)
        let suggestion = SpeakerIdentity.suggestingNames(.init(transcript: first, profiles: [profile]))
        XCTAssertEqual(suggestion.speakers.first?.identitySuggestion?.name, "Alex")
        XCTAssertEqual(suggestion.speakers.first?.name, "")
        let otherModel = SpeakerVoice(embedding: voice.embedding, duration: voice.duration)
        XCTAssertNil(SpeakerIdentity.match(.init(voice: otherModel, profiles: [profile])))
        let url = folder.appendingPathComponent(try XCTUnwrap(profile.preview?.fileName))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let command: Fields = ["id": profile.id.uuidString, "action": "forget"]
        _ = try storage.handle(.init(fields: command, read: { _ in Data() }))
        XCTAssertTrue(try storage.profiles().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try project.readTranscript().speakers.first?.name, "Alex")
    }
}
