import AVFoundation
import XCTest
@testable import BlitzRecorderApp

final class TranscriptionAudioPreparerTests: XCTestCase {
    func testRecognitionAudioPreservesPCMWithoutAnotherLossyEncode() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: source) }
        let samples = (0..<16_000).map { Float(sin(Double($0) * 0.1)) * 0.4 }
        try writeAudio(.init(url: source, samples: samples))
        let original = try Data(contentsOf: source)
        let prepared = try await TranscriptionAudioPreparer().prepare(.recording(source))
        defer { cleanup(prepared) }
        let audio = try AVAudioFile(forReading: try XCTUnwrap(prepared.tracks.first).audioURL)
        XCTAssertEqual(audio.fileFormat.streamDescription.pointee.mFormatID, kAudioFormatLinearPCM)
        XCTAssertEqual(audio.processingFormat.sampleRate, 16_000)
        XCTAssertEqual(audio.processingFormat.channelCount, 1)
        XCTAssertEqual(prepared.duration, 1, accuracy: 1.0 / 16_000)
        let output = try readSamples(audio)
        XCTAssertEqual(output.count, samples.count)
        let largestError = samples.enumerated().map { abs($0.element - output[$0.offset]) }.max() ?? 1
        XCTAssertLessThan(largestError, 0.00001)
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    func testProjectAudioKeepsDelayedSourcesAlignedAndPreventsMixClipping() async throws {
        let fixture = try SyntheticRecording()
        let source = fixture.root.appendingPathComponent("microphone.caf")
        try writeAudio(.init(url: source, samples: Array(repeating: 0.8, count: 16_000)))
        let store = TakeFileStore()
        _ = try store.loadRecordingProject(at: fixture.take.projectURL)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.take.projectURL)) as? [String: Any])
        object["sources"] = [
            ["role": "microphone", "path": source.path, "exists": true],
            ["role": "systemAudio", "path": source.path, "exists": true]
        ]
        object["sourceTimelineOffsetSeconds"] = ["microphone": 0.75, "systemAudio": 1.25]
        object["timelineTrimOffsetSeconds"] = 0.25
        try JSONSerialization.data(withJSONObject: object).write(to: fixture.take.projectURL)
        let before = try Data(contentsOf: fixture.take.projectURL)
        let prepared = try await TranscriptionAudioPreparer().prepare(.project(fixture.take.projectURL))
        defer { cleanup(prepared) }
        XCTAssertEqual(prepared.tracks.count, 2)
        XCTAssertEqual(prepared.duration, 2, accuracy: 0.01)
        let microphone = try XCTUnwrap(prepared.tracks.first { $0.source == .microphone })
        let systemAudio = try XCTUnwrap(prepared.tracks.first { $0.source == .systemAudio })
        let microphoneSamples = try readSamples(AVAudioFile(forReading: microphone.audioURL))
        let systemSamples = try readSamples(AVAudioFile(forReading: systemAudio.audioURL))
        XCTAssertEqual(microphone.duration, 1.5, accuracy: 0.01)
        XCTAssertEqual(systemAudio.duration, 2, accuracy: 0.01)
        XCTAssertEqual(microphoneSamples[4_000], 0, accuracy: 0.00001)
        XCTAssertEqual(microphoneSamples[12_000], 0.8, accuracy: 0.00001)
        XCTAssertEqual(systemSamples[12_000], 0, accuracy: 0.00001)
        XCTAssertEqual(systemSamples[20_000], 0.8, accuracy: 0.00001)
        XCTAssertEqual(try Data(contentsOf: fixture.take.projectURL), before)
    }

    func testParallelResamplingDownsamplesLong48kHzStereoTo16kHzMonoAccurately() async throws {
        // 70 seconds at 48 kHz stereo triggers the multi-part parallel resampler (> 30s per part).
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: source) }
        let sampleRate = 48_000.0
        let durationSeconds = 70
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2))
        let file = try AVAudioFile(forWriting: source, settings: format.settings)
        let chunkFrames = 48_000
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunkFrames)))
        for second in 0..<durationSeconds {
            buffer.frameLength = AVAudioFrameCount(chunkFrames)
            let left = try XCTUnwrap(buffer.floatChannelData?[0])
            let right = try XCTUnwrap(buffer.floatChannelData?[1])
            let amplitude: Float = (second >= 10 && second < 60) ? 0.5 : 0.0
            for index in 0..<chunkFrames {
                let t = Double(second * chunkFrames + index) / sampleRate
                let value = Float(sin(2 * .pi * 440 * t)) * amplitude
                left[index] = value
                right[index] = value
            }
            try file.write(from: buffer)
        }

        let prepared = try await TranscriptionAudioPreparer().prepare(.recording(source))
        defer { cleanup(prepared) }
        XCTAssertEqual(prepared.tracks.count, 1)
        XCTAssertEqual(prepared.duration, Double(durationSeconds), accuracy: 0.02)
        let outputFile = try AVAudioFile(forReading: try XCTUnwrap(prepared.tracks.first).audioURL)
        XCTAssertEqual(outputFile.processingFormat.sampleRate, 16_000)
        XCTAssertEqual(outputFile.processingFormat.channelCount, 1)
        let samples = try readSamples(outputFile)
        XCTAssertEqual(samples.count, durationSeconds * 16_000, accuracy: 320)

        // Leading silence (t = 2..8s) stays silent, tone region (t = 12..58s, spanning part boundaries at 35s)
        // preserves RMS energy, and trailing silence (t = 62..68s) stays silent.
        let leadPower = CallAudioAnalysis.power(.init(samples: samples, range: .init(startTime: 2, endTime: 8)))
        let midPower = CallAudioAnalysis.power(.init(samples: samples, range: .init(startTime: 30, endTime: 40)))
        let tailPower = CallAudioAnalysis.power(.init(samples: samples, range: .init(startTime: 62, endTime: 68)))
        XCTAssertLessThan(leadPower, 1e-6)
        // Expected RMS^2 of 0.5 * sin(wt) is 0.5^2 / 2 = 0.125
        XCTAssertEqual(midPower, 0.125, accuracy: 0.01)
        XCTAssertLessThan(tailPower, 1e-6)
    }

    private func cleanup(_ prepared: PreparedTranscriptionAudio) {
        for track in prepared.tracks {
            try? FileManager.default.removeItem(at: track.audioURL)
        }
    }

    private struct AudioRequest {
        let url: URL
        let samples: [Float]
    }

    private func readSamples(_ audio: AVAudioFile) throws -> [Float] {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 4096))
        var samples: [Float] = []
        while audio.framePosition < audio.length {
            try audio.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            samples.append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        }
        return samples
    }

    private func writeAudio(_ request: AudioRequest) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format,
            frameCapacity: AVAudioFrameCount(request.samples.count)))
        buffer.frameLength = AVAudioFrameCount(request.samples.count)
        request.samples.withUnsafeBufferPointer {
            buffer.floatChannelData![0].update(from: $0.baseAddress!, count: $0.count)
        }
        let file = try AVAudioFile(forWriting: request.url, settings: format.settings)
        try file.write(from: buffer)
    }
}
