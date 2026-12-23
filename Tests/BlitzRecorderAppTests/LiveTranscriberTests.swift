import AVFoundation
import Foundation
import XCTest
@testable import BlitzRecorderApp

final class LiveTranscriberTests: XCTestCase {
    func testEndDuringSuspendedAdvanceDoesNotCrash() async throws {
        let gate = DecodeGate()
        let transcriber = LiveTranscriber { pass in
            await gate.waitIfFirst()
            return Self.passResult(for: pass, word: "hello")
        }
        let tracks = Self.makeTracks(prefix: "end-during-advance", sources: [.microphone, .systemAudio])
        defer { tracks.forEach { LiveAudioTap.shared.unsubscribe(TakeRecoveryFiles.audioSegments(audioURL: $0.audioURL)) } }

        await transcriber.begin(.init(generation: 1, tracks: tracks, language: "en"))
        Self.publishTone(to: tracks, duration: 1.2)

        let advanceTask = Task {
            try await transcriber.advance(.init(generation: 1, isFinal: true))
        }
        await gate.waitUntilEntered()
        await transcriber.end(generation: 1)
        await gate.release()

        let progress = try await advanceTask.value
        XCTAssertTrue(progress.heard.isEmpty)
        XCTAssertTrue(progress.decodedThrough.isEmpty)
    }

    func testBeginNewTakeDuringSuspendedAdvancePreservesNewTake() async throws {
        let gate = DecodeGate()
        let transcriber = LiveTranscriber { pass in
            if pass.generation == 1 {
                await gate.waitIfFirst()
                return Self.passResult(for: pass, word: "stale")
            }
            return Self.passResult(for: pass, word: "fresh")
        }
        let take1 = Self.makeTracks(prefix: "take1", sources: [.microphone, .systemAudio])
        let take2 = Self.makeTracks(prefix: "take2", sources: [.microphone])
        defer {
            (take1 + take2).forEach { LiveAudioTap.shared.unsubscribe(TakeRecoveryFiles.audioSegments(audioURL: $0.audioURL)) }
        }

        await transcriber.begin(.init(generation: 1, tracks: take1, language: "en"))
        Self.publishTone(to: take1, duration: 1.2)

        let staleAdvance = Task {
            try await transcriber.advance(.init(generation: 1, isFinal: true))
        }
        await gate.waitUntilEntered()
        await transcriber.begin(.init(generation: 2, tracks: take2, language: "fr"))
        Self.publishTone(to: take2, duration: 1.2)
        await gate.release()

        let staleProgress = try await staleAdvance.value
        XCTAssertTrue(staleProgress.heard.isEmpty)

        let freshProgress = try await transcriber.advance(.init(generation: 2, isFinal: true))
        XCTAssertEqual(freshProgress.language, "fr")
        XCTAssertEqual(freshProgress.heard.flatMap(\.words).map(\.text), ["fresh"])
    }

    func testStaleEndDoesNotClearNewerGeneration() async throws {
        let transcriber = LiveTranscriber { pass in
            Self.passResult(for: pass, word: pass.source == .microphone ? "mic" : "call")
        }
        let take1 = Self.makeTracks(prefix: "stale-end-1", sources: [.microphone, .systemAudio])
        let take2 = Self.makeTracks(prefix: "stale-end-2", sources: [.microphone, .systemAudio])
        defer {
            (take1 + take2).forEach { LiveAudioTap.shared.unsubscribe(TakeRecoveryFiles.audioSegments(audioURL: $0.audioURL)) }
        }

        await transcriber.begin(.init(generation: 1, tracks: take1, language: "en"))
        await transcriber.begin(.init(generation: 2, tracks: take2, language: "fr"))
        await transcriber.end(generation: 1)
        Self.publishTone(to: take2, duration: 1.2)

        let progress = try await transcriber.advance(.init(generation: 2, isFinal: true))
        XCTAssertEqual(Set(progress.heard.flatMap(\.words).map(\.text)), ["mic", "call"])
    }

    func testOverlappingAdvancesSerializeWithoutDuplicateDecode() async throws {
        let gate = DecodeGate()
        let tracker = ConcurrencyTracker()
        let transcriber = LiveTranscriber { pass in
            await tracker.enter()
            await gate.waitIfFirst()
            await tracker.exit()
            return Self.passResult(for: pass, word: "once")
        }
        let tracks = Self.makeTracks(prefix: "serialize", sources: [.microphone])
        defer { tracks.forEach { LiveAudioTap.shared.unsubscribe(TakeRecoveryFiles.audioSegments(audioURL: $0.audioURL)) } }

        await transcriber.begin(.init(generation: 1, tracks: tracks, language: "en"))
        Self.publishTone(to: tracks, duration: 1.5)

        let first = Task { try await transcriber.advance(.init(generation: 1, isFinal: false)) }
        await gate.waitUntilEntered()
        let second = Task { try await transcriber.advance(.init(generation: 1, isFinal: true)) }
        await gate.release()

        let firstProgress = try await first.value
        let secondProgress = try await second.value
        let stats = await tracker.stats()
        XCTAssertEqual(stats.maxConcurrent, 1)
        XCTAssertEqual(stats.totalCalls, 1)
        XCTAssertEqual((firstProgress.heard + secondProgress.heard).flatMap(\.words).map(\.text), ["once"])
    }

    private static func makeTracks(prefix: String, sources: [TranscriptWord.Source]) -> [LiveAudioFeed.Track] {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("blitzrecorder-live-transcriber-\(prefix)-\(UUID().uuidString)")
        return sources.map { source in
            let file = source == .microphone ? "audio.m4a" : "system-audio.m4a"
            return LiveAudioFeed.Track(source: source, audioURL: base.appendingPathComponent(file))
        }
    }

    private static func publishTone(to tracks: [LiveAudioFeed.Track], duration: Double) {
        let format = AVAudioFormat(standardFormatWithSampleRate: LiveTranscriber.sampleRate, channels: 1)!
        let frameCount = AVAudioFrameCount(duration * LiveTranscriber.sampleRate)
        for track in tracks {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
            buffer.frameLength = frameCount
            if let channel = buffer.floatChannelData?[0] {
                for index in 0..<Int(frameCount) { channel[index] = 0.05 }
            }
            let directory = TakeRecoveryFiles.audioSegments(audioURL: track.audioURL)
            LiveAudioTap.shared.publish(.init(buffer: buffer, seconds: 0), to: directory)
        }
    }

    private static func passResult(for pass: LiveTranscriber.Pass, word: String) -> LiveTranscriber.PassResult {
        let duration = Double(pass.samples.count) / LiveTranscriber.sampleRate
        return .init(
            speech: [
                .init(
                    words: [.init(text: word, startTime: pass.timelineStart, endTime: pass.timelineStart + duration,
                                  confidence: 0.95, source: pass.source)],
                    samples: pass.samples,
                    start: pass.timelineStart
                )
            ],
            consumedSeconds: duration
        )
    }
}

private actor DecodeGate {
    private var hasPausedOnce = false
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func waitIfFirst() async {
        guard !hasPausedOnce else { return }
        hasPausedOnce = true
        entered = true
        let waiters = enteredWaiters
        enteredWaiters = []
        waiters.forEach { $0.resume() }
        if !released {
            await withCheckedContinuation { releaseWaiters.append($0) }
        }
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters = []
        waiters.forEach { $0.resume() }
    }
}

private actor ConcurrencyTracker {
    private var current = 0
    private var maxConcurrent = 0
    private var totalCalls = 0

    func enter() {
        current += 1
        totalCalls += 1
        maxConcurrent = max(maxConcurrent, current)
    }

    func exit() {
        current -= 1
    }

    func stats() -> (maxConcurrent: Int, totalCalls: Int) {
        (maxConcurrent, totalCalls)
    }
}
