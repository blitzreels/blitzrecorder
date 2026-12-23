import Accelerate
import AVFoundation
import Foundation

enum TranscriptionMediaSource: Equatable, Sendable {
    case project(URL)
    case recording(URL)

    var key: String {
        switch self {
        case .project(let url):
            return url.path
        case .recording(let url):
            return url.path
        }
    }
}

struct PreparedTranscriptionTrack: Sendable {
    let source: RecordingTranscriptAssembler.WordSource
    let audioURL: URL
    let duration: TimeInterval
}

struct PreparedTranscriptionAudio: Sendable {
    let mediaPath: String
    let tracks: [PreparedTranscriptionTrack]
    let duration: TimeInterval
    let artifactLocations: TranscriptArtifactStore.Locations
}

struct TranscriptionAudioPreparer {
    private struct AudioInput {
        let source: RecordingTranscriptAssembler.WordSource
        let url: URL
        let trackIndex: Int
        let sourceStart: CMTime
        let timelineStart: CMTime
        let volume: Float
    }

    private struct ExportRequest {
        let inputs: [AudioInput]
        let outputURL: URL
    }

    private let fileStore = TakeFileStore()
    private let artifactStore = TranscriptArtifactStore()

    func prepare(_ source: TranscriptionMediaSource) async throws -> PreparedTranscriptionAudio {
        switch source {
        case .project(let projectURL):
            let project = try fileStore.loadRecordingProject(at: projectURL)
            let inputs = projectAudioInputs(project)
            guard !inputs.isEmpty else {
                throw RecorderError.speechUnavailable
            }
            let tracks = try await exportTracks(inputs)
            return PreparedTranscriptionAudio(
                mediaPath: project.finalVideoPath ?? project.projectPath,
                tracks: tracks,
                duration: tracks.map(\.duration).max() ?? 0,
                artifactLocations: artifactStore.locations(for: project)
            )
        case .recording(let recordingURL):
            let inputs = try await recordingAudioInputs(recordingURL)
            guard !inputs.isEmpty else {
                throw RecorderError.speechUnavailable
            }
            let tracks = try await exportTracks(inputs)
            return PreparedTranscriptionAudio(
                mediaPath: recordingURL.path,
                tracks: tracks,
                duration: tracks.map(\.duration).max() ?? 0,
                artifactLocations: artifactStore.locations(for: recordingURL)
            )
        }
    }

    private func exportTracks(_ inputs: [AudioInput]) async throws -> [PreparedTranscriptionTrack] {
        guard inputs.count > 1 else {
            guard let input = inputs.first else { return [] }
            let outputURL = try temporaryAudioURL()
            try await export(ExportRequest(inputs: [input], outputURL: outputURL))
            return [PreparedTranscriptionTrack(
                source: input.source,
                audioURL: outputURL,
                duration: try audioDuration(outputURL)
            )]
        }
        return try await withThrowingTaskGroup(of: (Int, PreparedTranscriptionTrack).self) { group in
            for (index, input) in inputs.enumerated() {
                group.addTask {
                    let outputURL = try temporaryAudioURL()
                    try await export(ExportRequest(inputs: [input], outputURL: outputURL))
                    let track = PreparedTranscriptionTrack(
                        source: input.source,
                        audioURL: outputURL,
                        duration: try audioDuration(outputURL)
                    )
                    return (index, track)
                }
            }
            var tracks = [PreparedTranscriptionTrack?](repeating: nil, count: inputs.count)
            do {
                for try await (index, track) in group {
                    tracks[index] = track
                }
            } catch {
                group.cancelAll()
                for track in tracks.compactMap({ $0 }) {
                    try? FileManager.default.removeItem(at: track.audioURL)
                }
                throw error
            }
            return tracks.compactMap { $0 }
        }
    }

    private func projectAudioInputs(_ project: RecordingProject) -> [AudioInput] {
        project.sources.compactMap { source in
            guard source.exists,
                  source.role == "microphone"
                    || source.role == "systemAudio" else {
                return nil
            }
            let url = URL(fileURLWithPath: source.path)
            guard FileManager.default.fileExists(atPath: url.path) else {
                return nil
            }
            let sourceTimelineOffset = project.sourceOffset(forRole: source.role)
            let sourceStart = max(
                0,
                project.timelineTrimOffsetSeconds - sourceTimelineOffset
            )
            let volume: Float
            if source.role == "microphone" {
                volume = Float(project.settings.microphoneGain ?? 1)
            } else {
                volume = Float(project.settings.systemAudioGain ?? 1)
            }
            return AudioInput(
                source: source.role == "microphone" ? .microphone : .systemAudio,
                url: url,
                trackIndex: 0,
                sourceStart: CMTime(seconds: sourceStart, preferredTimescale: 600),
                timelineStart: CMTime(seconds: max(0, sourceTimelineOffset - project.timelineTrimOffsetSeconds),
                                     preferredTimescale: 600),
                volume: max(0, min(2, volume))
            )
        }
    }

    private func recordingAudioInputs(_ url: URL) async throws -> [AudioInput] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        var inputs: [AudioInput] = []
        for (index, track) in tracks.enumerated() {
            let timeRange = try await track.load(.timeRange)
            inputs.append(AudioInput(
                source: .mixed,
                url: url,
                trackIndex: index,
                sourceStart: timeRange.start,
                timelineStart: timeRange.start,
                volume: 1
            ))
        }
        return inputs
    }

    private func export(_ request: ExportRequest) async throws {
        if request.inputs.count == 1, let input = request.inputs.first, input.trackIndex == 0,
           try await exportDirectAudioFile(input: input, outputURL: request.outputURL) {
            return
        }
        let composition = AVMutableComposition()
        var mixParameters: [AVMutableAudioMixInputParameters] = []

        for input in request.inputs {
            let asset = AVURLAsset(url: input.url)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            let duration = try await asset.load(.duration)
            let sourceDuration = CMTimeSubtract(duration, input.sourceStart)
            guard tracks.indices.contains(input.trackIndex),
                  CMTimeCompare(sourceDuration, .zero) > 0,
                  let compositionTrack = composition.addMutableTrack(
                    withMediaType: .audio,
                    preferredTrackID: kCMPersistentTrackID_Invalid
                  ) else {
                continue
            }
            let sourceTrack = tracks[input.trackIndex]
            try compositionTrack.insertTimeRange(
                CMTimeRange(start: input.sourceStart, duration: sourceDuration),
                of: sourceTrack,
                at: input.timelineStart
            )
            let parameters = AVMutableAudioMixInputParameters(track: compositionTrack)
            let headroom = max(1, request.inputs.reduce(Float.zero) { $0 + $1.volume })
            parameters.setVolume(input.volume / headroom, at: .zero)
            mixParameters.append(parameters)
        }

        let tracks = composition.tracks(withMediaType: .audio)
        guard !tracks.isEmpty else {
            throw RecorderError.speechUnavailable
        }
        try TranscriptionScratch.requireSpace(seconds: composition.duration.seconds)
        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = mixParameters
        let reader = try AVAssetReader(asset: composition)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        output.audioMix = audioMix
        guard reader.canAdd(output) else { throw RecorderError.speechUnavailable }
        reader.add(output)
        guard reader.startReading(), let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else {
            throw reader.error ?? RecorderError.speechUnavailable
        }
        defer { reader.cancelReading() }
        do {
            let file = try AVAudioFile(forWriting: request.outputURL, settings: settings,
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            var scratchBuffer: AVAudioPCMBuffer?
            let silenceCapacity: AVAudioFrameCount = 16_384
            guard let silenceBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: silenceCapacity) else {
                throw RecorderError.speechUnavailable
            }
            silenceBuffer.floatChannelData?[0].initialize(repeating: 0, count: Int(silenceCapacity))
            while let sample = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let data = CMSampleBufferGetDataBuffer(sample) else { throw RecorderError.speechUnavailable }
                let count = CMBlockBufferGetDataLength(data) / MemoryLayout<Float>.size
                guard count > 0 else { continue }
                let needed = AVAudioFrameCount(count)
                if scratchBuffer == nil || (scratchBuffer?.frameCapacity ?? 0) < needed {
                    scratchBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(needed, 16_384))
                }
                guard let buffer = scratchBuffer,
                      let samples = buffer.floatChannelData?[0] else { throw RecorderError.speechUnavailable }
                buffer.frameLength = needed
                let status = CMBlockBufferCopyDataBytes(data, atOffset: 0,
                    dataLength: count * MemoryLayout<Float>.size, destination: samples)
                guard status == kCMBlockBufferNoErr else { throw RecorderError.speechUnavailable }
                let sampleTime = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard sampleTime.isFinite, sampleTime >= 0 else { throw RecorderError.speechUnavailable }
                let targetFrame = AVAudioFramePosition((sampleTime * 16_000).rounded())
                while file.framePosition < targetFrame {
                    let gap = AVAudioFrameCount(min(Int64(silenceCapacity), targetFrame - file.framePosition))
                    silenceBuffer.frameLength = gap
                    try file.write(from: silenceBuffer)
                }
                try file.write(from: buffer)
            }
            guard reader.status == .completed else { throw reader.error ?? RecorderError.speechUnavailable }
        } catch {
            try? FileManager.default.removeItem(at: request.outputURL)
            throw error
        }
    }

    /// Fast parallel decode & resample for standalone audio files (`.m4a`, `.wav`, `.caf`), avoiding
    /// single-threaded `AVAssetReaderAudioMixOutput` and per-packet buffer allocations on hour-long files.
    private func exportDirectAudioFile(input: AudioInput, outputURL: URL) async throws -> Bool {
        guard let probe = try? AVAudioFile(forReading: input.url) else { return false }
        let inputFormat = probe.processingFormat
        let sampleRate = inputFormat.sampleRate
        let channels = Int(inputFormat.channelCount)
        let totalFileFrames = Int(probe.length)
        guard sampleRate.isFinite, sampleRate > 0, channels > 0, totalFileFrames > 0,
              inputFormat.commonFormat == .pcmFormatFloat32, !inputFormat.isInterleaved else {
            return false
        }
        let sourceStartSeconds = input.sourceStart.seconds.isFinite ? max(0, input.sourceStart.seconds) : 0
        let timelineStartSeconds = input.timelineStart.seconds.isFinite ? max(0, input.timelineStart.seconds) : 0
        let startFrame = Int((sourceStartSeconds * sampleRate).rounded())
        guard startFrame < totalFileFrames else { return false }
        let sourceFrames = totalFileFrames - startFrame
        let leadingSilence = Int((timelineStartSeconds * 16_000).rounded())
        let expectedOutputFrames = Int((Double(sourceFrames) / sampleRate * 16_000).rounded())
        try TranscriptionScratch.requireSpace(seconds: Double(leadingSilence + expectedOutputFrames) / 16_000)

        let gain = input.volume / max(1, input.volume)
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1
        ]
        guard let outputFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else {
            return false
        }

        // Fast exact copy when already 16 kHz mono Float32.
        if sampleRate == 16_000 && channels == 1 {
            do {
                let outputFile = try AVAudioFile(forWriting: outputURL, settings: outputSettings,
                                                 commonFormat: .pcmFormatFloat32, interleaved: false)
                try writeLeadingSilence(frames: leadingSilence, to: outputFile, format: outputFormat)
                let chunkSize = 262_144
                guard let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(chunkSize)) else {
                    return false
                }
                probe.framePosition = AVAudioFramePosition(startFrame)
                var scale = gain
                while Int(probe.framePosition) < totalFileFrames {
                    try Task.checkCancellation()
                    let remaining = totalFileFrames - Int(probe.framePosition)
                    try probe.read(into: buffer, frameCount: AVAudioFrameCount(min(chunkSize, remaining)))
                    let read = Int(buffer.frameLength)
                    guard read > 0 else { break }
                    if scale != 1, let channel = buffer.floatChannelData?[0] {
                        vDSP_vsmul(channel, 1, &scale, channel, 1, vDSP_Length(read))
                    }
                    try outputFile.write(from: buffer)
                }
                return true
            } catch {
                try? FileManager.default.removeItem(at: outputURL)
                throw error
            }
        }

        // Parallel decode + resample across cores for long non-16kHz audio files (e.g. 48 kHz `.m4a`).
        let durationSeconds = Double(sourceFrames) / sampleRate
        let parts = max(1, min(min(8, ProcessInfo.processInfo.activeProcessorCount), Int(durationSeconds / 30)))
        let framesPerPart = (sourceFrames + parts - 1) / parts
        let url = input.url
        let slices: [[Float]] = try await withThrowingTaskGroup(of: (Int, [Float]).self) { group in
            for part in 0..<parts {
                let partStart = startFrame + part * framesPerPart
                let partEnd = min(totalFileFrames, partStart + framesPerPart)
                guard partEnd > partStart else { continue }
                group.addTask {
                    let samples = try Self.resampleDirectPart(
                        url: url, startFrame: partStart, endFrame: partEnd, gain: gain
                    )
                    return (part, samples)
                }
            }
            var ordered = [[Float]](repeating: [], count: parts)
            for try await (part, samples) in group { ordered[part] = samples }
            return ordered
        }
        do {
            let outputFile = try AVAudioFile(forWriting: outputURL, settings: outputSettings,
                                             commonFormat: .pcmFormatFloat32, interleaved: false)
            try writeLeadingSilence(frames: leadingSilence, to: outputFile, format: outputFormat)
            let writeChunk = 262_144
            guard let writeBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(writeChunk)),
                  let destination = writeBuffer.floatChannelData?[0] else { return false }
            for slice in slices where !slice.isEmpty {
                var offset = 0
                while offset < slice.count {
                    try Task.checkCancellation()
                    let count = min(writeChunk, slice.count - offset)
                    slice.withUnsafeBufferPointer { source in
                        destination.update(from: source.baseAddress!.advanced(by: offset), count: count)
                    }
                    writeBuffer.frameLength = AVAudioFrameCount(count)
                    try outputFile.write(from: writeBuffer)
                    offset += count
                }
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
    }

    private func writeLeadingSilence(frames: Int, to file: AVAudioFile, format: AVAudioFormat) throws {
        guard frames > 0 else { return }
        let chunk = min(frames, 65_536)
        guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk)) else {
            throw RecorderError.speechUnavailable
        }
        silence.floatChannelData?[0].initialize(repeating: 0, count: chunk)
        var remaining = frames
        while remaining > 0 {
            let count = min(chunk, remaining)
            silence.frameLength = AVAudioFrameCount(count)
            try file.write(from: silence)
            remaining -= count
        }
    }

    private static func resampleDirectPart(
        url: URL, startFrame: Int, endFrame: Int, gain: Float
    ) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let inputFormat = file.processingFormat
        let sampleRate = inputFormat.sampleRate
        guard let outputFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw RecorderError.speechUnavailable
        }
        // Small lead-in lets the resampler filter settle cleanly at parallel part boundaries.
        let leadSource = min(startFrame, max(0, Int((sampleRate * 0.01).rounded())))
        let readStart = startFrame - leadSource
        let readTotal = endFrame - readStart
        let targetOutputCount = max(0, Int((Double(endFrame - startFrame) / sampleRate * 16_000).rounded()))
        let leadOutput = Int((Double(leadSource) / sampleRate * 16_000).rounded())
        file.framePosition = AVAudioFramePosition(readStart)

        let readChunk = 65_536
        let outChunk = max(16_384, Int(ceil(Double(readChunk) * 16_000 / sampleRate)) + 1024)
        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(readChunk)),
              let outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(outChunk)) else {
            throw RecorderError.speechUnavailable
        }
        var collected: [Float] = []
        collected.reserveCapacity(leadOutput + targetOutputCount + 1024)
        var remainingSource = readTotal
        var readError: Error?

        while true {
            try Task.checkCancellation()
            var conversionError: NSError?
            outputBuffer.frameLength = 0
            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                guard remainingSource > 0 else {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                let toRead = AVAudioFrameCount(min(readChunk, remainingSource))
                do {
                    try file.read(into: inputBuffer, frameCount: toRead)
                } catch {
                    readError = error
                    outStatus.pointee = .endOfStream
                    return nil
                }
                let got = Int(inputBuffer.frameLength)
                guard got > 0 else {
                    remainingSource = 0
                    outStatus.pointee = .endOfStream
                    return nil
                }
                remainingSource -= got
                outStatus.pointee = .haveData
                return inputBuffer
            }
            if let readError { throw readError }
            if let conversionError { throw conversionError }
            let produced = Int(outputBuffer.frameLength)
            if produced > 0, let data = outputBuffer.floatChannelData?[0] {
                collected.append(contentsOf: UnsafeBufferPointer(start: data, count: produced))
            }
            if status == .endOfStream || status == .error { break }
        }

        let sliceStart = min(collected.count, leadOutput)
        let sliceEnd = min(collected.count, sliceStart + targetOutputCount)
        var result = Array(collected[sliceStart..<sliceEnd])
        if gain != 1, !result.isEmpty {
            var scale = gain
            result.withUnsafeMutableBufferPointer { buffer in
                vDSP_vsmul(buffer.baseAddress!, 1, &scale, buffer.baseAddress!, 1, vDSP_Length(buffer.count))
            }
        }
        return result
    }

    private func audioDuration(_ url: URL) throws -> TimeInterval {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.processingFormat.sampleRate
    }

    private func temporaryAudioURL() throws -> URL {
        let directory = TranscriptionScratch.directory
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        return directory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("caf")
    }
}

enum TranscriptionScratch {
    private static let bytesPerSecond = 16_000 * MemoryLayout<Float>.size
    private static let reserveBytes: Int64 = 1_000_000_000
    private static let staleAge: TimeInterval = 6 * 3_600

    static var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("BlitzRecorderTranscription", isDirectory: true)
    }

    static var directory: URL {
        root.appendingPathComponent(String(ProcessInfo.processInfo.processIdentifier), isDirectory: true)
    }

    static func requireSpace(seconds: Double) throws {
        guard seconds.isFinite, seconds > 0 else { return }
        let needed = Int64(seconds * Double(bytesPerSecond)) + reserveBytes
        let values = try? FileManager.default.temporaryDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let available = values?.volumeAvailableCapacityForImportantUsage else { return }
        if available < needed {
            throw LocalTranscriptionError.notEnoughSpace(needed: needed, available: available)
        }
    }

    static func removeLeftovers() {
        let fileManager = FileManager.default
        let staleBefore = Date().addingTimeInterval(-staleAge)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey]
        for url in (try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: keys)) ?? [] {
            if let pid = pid_t(url.lastPathComponent) {
                if pid != getpid(), !isRunning(pid) { try? fileManager.removeItem(at: url) }
            } else if isStale(url, before: staleBefore) {
                try? fileManager.removeItem(at: url)
            }
        }
        let temporary = fileManager.temporaryDirectory
        for url in (try? fileManager.contentsOfDirectory(at: temporary, includingPropertiesForKeys: keys)) ?? []
        where url.lastPathComponent.hasPrefix("fluidaudio-streaming-") && isStale(url, before: staleBefore) {
            try? fileManager.removeItem(at: url)
        }
    }

    private static func isRunning(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    private static func isStale(_ url: URL, before date: Date) -> Bool {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return (modified ?? .distantPast) < date
    }
}
