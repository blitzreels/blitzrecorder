import Accelerate
import AVFoundation
import CoreML
import FluidAudio
import Foundation

enum CallAudioAnalysis {
    struct Request {
        let tracks: [PreparedTranscriptionTrack]
        let intervals: [DiarizedInterval]
        let detector: VadManager
        var detectorFactory: (@Sendable () -> VadManager)? = nil
    }

    struct Track: Sendable {
        let source: RecordingTranscriptAssembler.WordSource
        let samples: [Float]
        let windows: [RecordingTranscript.SpeechRange]

        func audio(_ range: RecordingTranscript.SpeechRange) -> [Float] {
            let start = max(0, min(samples.count, Int(range.startTime * 16_000)))
            let end = max(start, min(samples.count, Int(range.endTime * 16_000)))
            return Array(samples[start..<end])
        }

        var languageSample: [Float] {
            var result: [Float] = []
            for range in windows.sorted(by: { $0.endTime - $0.startTime > $1.endTime - $1.startTime }) {
                result.append(contentsOf: audio(range).prefix(max(0, 400_000 - result.count)))
                if result.count >= 400_000 { break }
            }
            return result
        }

        /// How speech is grouped into the windows decoded one at a time.
        struct WindowLimits {
            /// Speech closer than this to the window before joins it.
            let joinGapSeconds: Double
            let maximumSeconds: Double

            /// Long windows read best after the take.
            static let afterTake = WindowLimits(joinGapSeconds: 1.5, maximumSeconds: 27)
            /// While recording, short windows let a sentence show without waiting for the speaker to pause.
            static let live = WindowLimits(joinGapSeconds: 0.6, maximumSeconds: 10)
        }

        var decodingWindows: [RecordingTranscript.SpeechRange] {
            decodingWindows(.afterTake)
        }

        func decodingWindows(_ limits: WindowLimits) -> [RecordingTranscript.SpeechRange] {
            var result: [RecordingTranscript.SpeechRange] = []
            let duration = Double(samples.count) / 16_000
            for range in windows {
                let padded = RecordingTranscript.SpeechRange(startTime: max(0, range.startTime - 0.4),
                                                              endTime: min(duration, range.endTime + 0.4))
                if let previous = result.last, padded.startTime - previous.endTime <= limits.joinGapSeconds,
                   padded.endTime - previous.startTime <= limits.maximumSeconds {
                    result[result.count - 1] = .init(startTime: previous.startTime, endTime: padded.endTime)
                } else {
                    result.append(padded)
                }
            }
            return result
        }
    }

    static func analyze(_ request: Request) async throws -> [Track] {
        let factory = request.detectorFactory
        let tracks: [Track] = try await withThrowingTaskGroup(of: (Int, Track).self) { group in
            for (index, track) in request.tracks.enumerated() {
                group.addTask {
                    try Task.checkCancellation()
                    let samples = try readSamples(track.audioURL)
                    let windows = try await segmentSpeech(
                        samples: samples,
                        detector: index == 0 ? request.detector : (factory?() ?? request.detector),
                        detectorFactory: factory
                    )
                    return (index, Track(source: track.source, samples: samples, windows: windows))
                }
            }
            var ordered = [Track?](repeating: nil, count: request.tracks.count)
            for try await (index, track) in group { ordered[index] = track }
            return ordered.compactMap { $0 }
        }
        return removingLeakage(.init(tracks: tracks, intervals: request.intervals))
    }

    /// Runs VAD across parallel chunks on long tracks (> 3 min) when lightweight per-worker `VadManager` instances
    /// sharing the same CoreML model are available.
    private static func segmentSpeech(
        samples: [Float],
        detector: VadManager,
        detectorFactory: (@Sendable () -> VadManager)?
    ) async throws -> [RecordingTranscript.SpeechRange] {
        let config = VadSegmentationConfig(
            minSpeechDuration: 0.2, minSilenceDuration: 0.4, maxSpeechDuration: 20, speechPadding: 0.1
        )
        let rate = 16_000
        let durationSeconds = Double(samples.count) / Double(rate)
        guard let detectorFactory, durationSeconds > 180 else {
            let speech = try await detector.segmentSpeech(samples, config: config)
            return speech.map { .init(startTime: $0.startTime, endTime: $0.endTime) }
        }
        let workers = max(1, min(4, Int(durationSeconds / 180)))
        guard workers > 1 else {
            let speech = try await detector.segmentSpeech(samples, config: config)
            return speech.map { .init(startTime: $0.startTime, endTime: $0.endTime) }
        }
        let samplesPerWorker = (samples.count + workers - 1) / workers
        let overlap = 2 * rate
        let chunks: [[RecordingTranscript.SpeechRange]] = try await withThrowingTaskGroup(
            of: (Int, [RecordingTranscript.SpeechRange]).self
        ) { group in
            for worker in 0..<workers {
                let coreStart = worker * samplesPerWorker
                let coreEnd = min(samples.count, coreStart + samplesPerWorker)
                guard coreEnd > coreStart else { continue }
                let sliceStart = max(0, coreStart - (worker > 0 ? overlap : 0))
                let sliceEnd = min(samples.count, coreEnd + (worker + 1 < workers ? overlap : 0))
                let slice = Array(samples[sliceStart..<sliceEnd])
                let offset = Double(sliceStart) / Double(rate)
                let workerDetector = worker == 0 ? detector : detectorFactory()
                group.addTask {
                    try Task.checkCancellation()
                    let speech = try await workerDetector.segmentSpeech(slice, config: config)
                    return (worker, speech.map {
                        .init(startTime: offset + $0.startTime, endTime: offset + $0.endTime)
                    })
                }
            }
            var ordered = [[RecordingTranscript.SpeechRange]](repeating: [], count: workers)
            for try await (worker, ranges) in group { ordered[worker] = ranges }
            return ordered
        }
        var merged: [RecordingTranscript.SpeechRange] = []
        for range in chunks.flatMap({ $0 }).sorted(by: { $0.startTime < $1.startTime }) {
            if let last = merged.last, range.startTime <= last.endTime + 0.05 {
                merged[merged.count - 1] = .init(startTime: last.startTime, endTime: max(last.endTime, range.endTime))
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    struct LeakageRequest {
        let tracks: [Track]
        let intervals: [DiarizedInterval]
    }

    struct DecodingRequest {
        let track: Track
        let intervals: [DiarizedInterval]
    }

    static func nativeIntervals(_ request: DecodingRequest) -> [DiarizedInterval] {
        request.intervals.filter { interval in
            switch request.track.source {
            case .microphone: RecordingTranscriptAssembler.isMicrophoneSpeaker(interval.speakerID)
            case .systemAudio: interval.speakerID.hasPrefix(RecordingTranscriptAssembler.systemSpeakerPrefix)
            case .mixed: true
            }
        }.sorted { $0.startTime < $1.startTime }
    }

    static func decodingWindows(_ request: DecodingRequest) -> [RecordingTranscript.SpeechRange] {
        let native = nativeIntervals(request)
        return request.track.decodingWindows.flatMap { window in
            splitDecodingWindow(window, native: native)
        }
    }

    static func splitDecodingWindow(
        _ window: RecordingTranscript.SpeechRange,
        native: [DiarizedInterval]
    ) -> [RecordingTranscript.SpeechRange] {
        let relevant = native.filter { $0.startTime < window.endTime && $0.endTime > window.startTime }
        guard Set(relevant.map(\.speakerID)).count > 1 else { return [window] }
        let hasOverlap = relevant.indices.contains { index in
            relevant.dropFirst(index + 1).contains {
                $0.speakerID != relevant[index].speakerID && $0.startTime < relevant[index].endTime
            }
        }
        guard !hasOverlap else { return [window] }
        var turns: [(id: String, start: Double, end: Double)] = []
        for interval in relevant {
            if let previous = turns.last, previous.id == interval.speakerID {
                turns[turns.count - 1].end = max(previous.end, interval.endTime)
            } else {
                turns.append((interval.speakerID, interval.startTime, interval.endTime))
            }
        }
        return turns.compactMap { turn in
            let start = max(window.startTime, turn.start - 0.4)
            let end = min(window.endTime, turn.end + 0.1)
            guard end - start >= 0.15 else { return nil }
            return .init(startTime: start, endTime: end)
        }
    }

    static func voiceLinks(_ request: LeakageRequest) -> [String: String] {
        guard let microphone = request.tracks.first(where: { $0.source == .microphone }),
              let system = request.tracks.first(where: { $0.source == .systemAudio }) else { return [:] }
        let mic = request.intervals.filter { RecordingTranscriptAssembler.isMicrophoneSpeaker($0.speakerID) }
        let remote = request.intervals.filter { $0.speakerID.hasPrefix(RecordingTranscriptAssembler.systemSpeakerPrefix) }
        var result: [String: String] = [:]
        for (id, intervals) in Dictionary(grouping: mic, by: \.speakerID) {
            let duration = intervals.reduce(0.0) { $0 + max(0, $1.endTime - $1.startTime) }
            guard duration >= 3 else { continue }
            var evidence: [String: Double] = [:]
            for interval in intervals {
                let range = RecordingTranscript.SpeechRange(startTime: interval.startTime, endTime: interval.endTime)
                let callPower = power(.init(samples: system.samples, range: range))
                let micPower = power(.init(samples: microphone.samples, range: range))
                guard callPower >= 0.000064, callPower >= micPower * 16,
                      let match = remote.filter({
                          overlap(.init(left: interval, right: $0)) > min(interval.endTime - interval.startTime,
                                                                          $0.endTime - $0.startTime) * 0.6
                      }).min(by: {
                          RecordingTranscriptAssembler.cosineDistance(interval.embedding, $0.embedding)
                              < RecordingTranscriptAssembler.cosineDistance(interval.embedding, $1.embedding)
                      }), RecordingTranscriptAssembler.cosineDistance(interval.embedding, match.embedding) <= 0.35 else { continue }
                evidence[match.speakerID, default: 0] += interval.endTime - interval.startTime
            }
            if let best = evidence.max(by: { $0.value < $1.value }), best.value >= duration * 0.6 {
                result[id] = best.key
            }
        }
        return result
    }

    static func removingLeakage(_ request: LeakageRequest) -> [Track] {
        let tracks = request.tracks
        guard let microphone = tracks.first(where: { $0.source == .microphone }),
              let system = tracks.first(where: { $0.source == .systemAudio }) else { return tracks }
        let micIntervals = request.intervals.filter { RecordingTranscriptAssembler.isMicrophoneSpeaker($0.speakerID) }
        let systemIntervals = request.intervals.filter {
            $0.speakerID.hasPrefix(RecordingTranscriptAssembler.systemSpeakerPrefix)
        }
        let echoIDs = Set(micIntervals.filter { mic in
            let micVoice = mic.embedding
            return systemIntervals.contains { call in
                RecordingTranscriptAssembler.cosineDistance(micVoice, call.embedding) <= 0.35
                    && overlap(.init(left: mic, right: call)) > min(mic.endTime - mic.startTime,
                                                                    call.endTime - call.startTime) * 0.6
            }
        }.map(\.speakerID))
        let nativeIntervals = micIntervals.filter { !echoIDs.contains($0.speakerID) }
        var kept: [RecordingTranscript.SpeechRange] = []
        for range in microphone.windows {
            var cursor = range.startTime
            var start: Double?
            while cursor < range.endTime {
                let end = min(range.endTime, cursor + 0.25)
                let window = RecordingTranscript.SpeechRange(startTime: cursor, endTime: end)
                let native = nativeIntervals.contains { $0.startTime < end && $0.endTime > cursor }
                let callSpeech = system.windows.contains { $0.startTime < end && $0.endTime > cursor }
                let callPower = power(.init(samples: system.samples, range: window))
                let micPower = power(.init(samples: microphone.samples, range: window))
                let leak = !native && callSpeech && callPower >= 0.000064 && callPower >= micPower * 16
                if leak {
                    if let start { kept.append(.init(startTime: start, endTime: cursor)) }
                    start = nil
                } else if start == nil {
                    start = cursor
                }
                cursor = end
            }
            if let start { kept.append(.init(startTime: start, endTime: range.endTime)) }
        }
        return tracks.map { track in
            track.source == .microphone
                ? Track(source: track.source, samples: track.samples, windows: kept.filter { $0.endTime - $0.startTime >= 0.15 })
                : track
        }
    }

    struct SpeakerLimitRequest {
        let count: TranscriptionSpeakerCount
        let tracks: [Track]
        let source: TranscriptWord.Source
    }

    static func speakerLimit(_ request: SpeakerLimitRequest) -> Int? {
        guard request.count == .two else { return nil }
        let sources = Set(request.tracks.filter { !$0.windows.isEmpty }.map(\.source))
        return request.source != .mixed && sources.contains(.microphone) && sources.contains(.systemAudio) ? 1 : 2
    }

    private struct OverlapRequest {
        let left: DiarizedInterval
        let right: DiarizedInterval
    }

    private static func overlap(_ request: OverlapRequest) -> Double {
        max(0, min(request.left.endTime, request.right.endTime) - max(request.left.startTime, request.right.startTime))
    }

    struct PowerRequest {
        let samples: [Float]
        let range: RecordingTranscript.SpeechRange
    }

    static func power(_ request: PowerRequest) -> Double {
        let start = max(0, min(request.samples.count, Int(request.range.startTime * 16_000)))
        let end = max(start, min(request.samples.count, Int(request.range.endTime * 16_000)))
        guard end > start else { return 0 }
        var sumSquares: Float = 0
        request.samples.withUnsafeBufferPointer { pointer in
            guard let base = pointer.baseAddress else { return }
            vDSP_svesq(base.advanced(by: start), 1, &sumSquares, vDSP_Length(end - start))
        }
        return Double(sumSquares) / Double(end - start)
    }

    static func readSamples(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard file.processingFormat.sampleRate == 16_000, file.processingFormat.channelCount == 1,
              let buffer = file.readAllFrames(),
              let channel = buffer.floatChannelData?[0] else {
            throw RecorderError.speechUnavailable
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    struct SampleWrite {
        let samples: [Float]
        let url: URL
    }

    static func writeSamples(_ request: SampleWrite) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(request.samples.count)),
              let channel = buffer.floatChannelData?[0] else { throw RecorderError.speechUnavailable }
        buffer.frameLength = AVAudioFrameCount(request.samples.count)
        request.samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
        let file = try AVAudioFile(forWriting: request.url, settings: format.settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }

    static func removingMicrophoneBleed(_ tracks: [PreparedTranscriptionTrack]) throws {
        guard let microphone = tracks.first(where: { $0.source == .microphone }),
              let system = tracks.first(where: { $0.source == .systemAudio }) else { return }
        let result = MicrophoneBleed.removed(.init(
            microphone: try readSamples(microphone.audioURL), system: try readSamples(system.audioURL)
        ))
        guard result.removedSeconds > 0 else { return }
        try writeSamples(.init(samples: result.microphone, url: microphone.audioURL))
    }
}
