import Accelerate
import AVFoundation

struct SilenceDetectionRequest: Sendable {
    let audioURL: URL
    let takeDuration: Double
    let sourceOffset: Double
    let minimumSilence: Double
    let thresholdDB: Double
    let previousCuts: [TimelineCut]
    var paddingBefore: Double = 0.18
    var paddingAfter: Double = 0.18
    var minimumAudio: Double = 0
    var overrides: [SilenceOverride] = []
    var speechRanges: [RecordingTranscript.SpeechRange] = []
    /// Tells a breath from a word. Nil when several people talk, where a quiet voice is not a breath.
    var levels: SpeechLevels? = nil
    var onProgress: (@Sendable (Double) -> Void)? = nil
}

struct SilenceWindow: Equatable, Sendable {
    let start: Double
    let end: Double
    let decibels: Double
}

enum SilenceDetection {
    /// 20 ms of sound at the 16 kHz the audio is read at.
    private static let windowSamples = 320

    static func detect(_ request: SilenceDetectionRequest) async throws -> [TimelineCut] {
        cuts(.init(windows: try await windows(request), configuration: request))
    }

    /// Loudness of the audio in 20 ms windows on a fixed grid. Audio files are decoded directly, in several parts
    /// at once; anything that reader cannot open (the sound of a video file) goes through the asset reader.
    static func windows(_ request: SilenceDetectionRequest) async throws -> [SilenceWindow] {
        if let layout = try? FileLayout(url: request.audioURL) {
            return try await fileWindows(.init(request: request, layout: layout))
        }
        let asset = AVURLAsset(url: request.audioURL)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw SilenceDetectionError.noAudio
        }
        let range = try await track.load(.timeRange)
        guard range.start.seconds.isFinite, range.duration.seconds.isFinite, range.duration.seconds > 0 else {
            throw SilenceDetectionError.noAudio
        }
        let first = Int(floor(range.start.seconds * windowsPerSecond))
        let count = max(1, Int(ceil(range.end.seconds * windowsPerSecond)) - first)
        let parts = max(1, min(min(6, ProcessInfo.processInfo.activeProcessorCount), count / shortestPart))
        if parts == 1 {
            return try await readPart(.init(
                url: request.audioURL, windows: first..<(first + count), sourceOffset: request.sourceOffset,
                onProgress: request.onProgress ?? { _ in }
            ))
        }
        let perPart = (count + parts - 1) / parts
        let progress = ScanProgress(.init(parts: parts, report: request.onProgress))
        let url = request.audioURL
        let sourceOffset = request.sourceOffset
        let read: [[SilenceWindow]] = try await withThrowingTaskGroup(of: (Int, [SilenceWindow]).self) { group in
            for part in 0..<parts {
                let lower = first + part * perPart
                let upper = min(first + count, lower + perPart)
                guard upper > lower else { continue }
                group.addTask {
                    let windows = try await readPart(.init(
                        url: url, windows: lower..<upper, sourceOffset: sourceOffset,
                        onProgress: { progress.update(.init(part: part, fraction: $0)) }
                    ))
                    return (part, windows)
                }
            }
            var result = [[SilenceWindow]](repeating: [], count: parts)
            for try await (part, windows) in group { result[part] = windows }
            return result
        }
        return read.flatMap { $0 }
    }

    /// What the direct decoder needs to know about a file before it is split into parts.
    private struct FileLayout: Sendable {
        let sampleRate: Double
        let frames: Int
        /// Frames in one 20 ms window.
        let windowFrames: Int

        init(url: URL) throws {
            let file = try AVAudioFile(forReading: url)
            sampleRate = file.processingFormat.sampleRate
            frames = Int(file.length)
            windowFrames = Int(sampleRate / windowsPerSecond)
            guard frames > 0, windowFrames > 0, Double(windowFrames) * windowsPerSecond == sampleRate,
                  file.processingFormat.commonFormat == .pcmFormatFloat32, !file.processingFormat.isInterleaved
            else { throw SilenceDetectionError.noAudio }
        }
    }

    private struct FileScan {
        let request: SilenceDetectionRequest
        let layout: FileLayout
    }

    private static func fileWindows(_ scan: FileScan) async throws -> [SilenceWindow] {
        let layout = scan.layout
        let count = (layout.frames + layout.windowFrames - 1) / layout.windowFrames
        let parts = max(1, min(min(8, ProcessInfo.processInfo.activeProcessorCount), count / shortestPart))
        let perPart = (count + parts - 1) / parts
        let progress = ScanProgress(.init(parts: parts, report: scan.request.onProgress))
        let url = scan.request.audioURL
        let sourceOffset = scan.request.sourceOffset
        let read: [[SilenceWindow]] = try await withThrowingTaskGroup(of: (Int, [SilenceWindow]).self) { group in
            for part in 0..<parts {
                let lower = part * perPart
                let upper = min(count, lower + perPart)
                guard upper > lower else { continue }
                group.addTask {
                    let windows = try decodePart(.init(
                        url: url, windows: lower..<upper, sourceOffset: sourceOffset,
                        onProgress: { progress.update(.init(part: part, fraction: $0)) }
                    ))
                    return (part, windows)
                }
            }
            var result = [[SilenceWindow]](repeating: [], count: parts)
            for try await (part, windows) in group { result[part] = windows }
            return result
        }
        return read.flatMap { $0 }
    }

    /// Keeps what is below 7.5 kHz, like the 16 kHz audio the levels were first measured on, so a recording with
    /// hiss reads the same as before.
    private static func lowpass(sampleRate: Double) -> [Float] {
        guard sampleRate > 16_000 else { return [] }
        let taps = 47
        let cutoff = 7_500 / sampleRate
        let middle = Double(taps - 1) / 2
        let shape = (0..<taps).map { tap -> Double in
            let x = Double(tap) - middle
            let sinc = x == 0 ? 2 * cutoff : sin(2 * .pi * cutoff * x) / (.pi * x)
            return sinc * (0.54 - 0.46 * cos(2 * .pi * Double(tap) / Double(taps - 1)))
        }
        let gain = shape.reduce(0, +)
        return shape.map { Float($0 / gain) }
    }

    /// One part of an audio file: decoded at its own sample rate, mixed to one channel at equal power, filtered,
    /// then summed into the grid windows it covers. It starts a filter length early so the part before it and
    /// this one agree at the seam.
    private static func decodePart(_ part: Part) throws -> [SilenceWindow] {
        let file = try AVAudioFile(forReading: part.url)
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        let windowFrames = Int(format.sampleRate / windowsPerSecond)
        let filter = lowpass(sampleRate: format.sampleRate)
        let lead = max(0, filter.count - 1)
        let chunk = 65_536
        guard channels > 0, windowFrames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk)) else {
            throw SilenceDetectionError.noAudio
        }
        let mono = UnsafeMutablePointer<Float>.allocate(capacity: lead + chunk)
        let filtered = UnsafeMutablePointer<Float>.allocate(capacity: chunk)
        defer {
            mono.deallocate()
            filtered.deallocate()
        }
        let total = part.windows.count
        var sums = [Double](repeating: 0, count: total)
        var counts = [Int32](repeating: 0, count: total)
        let firstFrame = part.windows.lowerBound * windowFrames
        let startFrame = max(0, firstFrame - lead)
        let endFrame = min(Int(file.length), part.windows.upperBound * windowFrames)
        var skipped = firstFrame - startFrame
        var position = 0
        var carried = 0
        var reported = 0.0
        file.framePosition = AVAudioFramePosition(startFrame)
        while Int(file.framePosition) < endFrame {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(chunk, endFrame - Int(file.framePosition))))
            let read = Int(buffer.frameLength)
            guard read > 0, let data = buffer.floatChannelData else { break }
            let incoming = mono + carried
            incoming.update(from: data[0], count: read)
            for channel in 1..<max(1, channels) {
                vDSP_vadd(incoming, 1, data[channel], 1, incoming, 1, vDSP_Length(read))
            }
            if channels > 1 {
                var equalPower = Float(1 / Double(channels).squareRoot())
                vDSP_vsmul(incoming, 1, &equalPower, incoming, 1, vDSP_Length(read))
            }
            var produced = read
            if lead > 0 {
                let available = carried + read
                produced = max(0, available - lead)
                if produced > 0 {
                    filter.withUnsafeBufferPointer {
                        vDSP_conv(mono, 1, $0.baseAddress!, 1, filtered, 1, vDSP_Length(produced), vDSP_Length(filter.count))
                    }
                    mono.update(from: mono + produced, count: available - produced)
                }
                carried = available - produced
            } else {
                filtered.update(from: mono, count: read)
            }
            var index = 0
            if skipped > 0 {
                index = min(skipped, produced)
                skipped -= index
            }
            while index < produced {
                let window = position / windowFrames
                guard window < total else { break }
                let taken = min(windowFrames - position % windowFrames, produced - index)
                var squares: Float = 0
                vDSP_svesq(filtered + index, 1, &squares, vDSP_Length(taken))
                sums[window] += Double(squares)
                counts[window] += Int32(taken)
                index += taken
                position += taken
            }
            let fraction = min(1, Double(position) / Double(max(1, total * windowFrames)))
            if fraction - reported >= 0.05 {
                reported = fraction
                part.onProgress(fraction)
            }
        }
        part.onProgress(1)
        return gridWindows(.init(part: part, sums: sums, counts: counts))
    }

    private struct Levels {
        let part: Part
        let sums: [Double]
        let counts: [Int32]
    }

    private static func gridWindows(_ levels: Levels) -> [SilenceWindow] {
        var windows: [SilenceWindow] = []
        windows.reserveCapacity(levels.counts.count)
        for index in levels.counts.indices where levels.counts[index] > 0 {
            let start = Double(levels.part.windows.lowerBound + index) / windowsPerSecond + levels.part.sourceOffset
            windows.append(.init(
                start: start, end: start + 1 / windowsPerSecond,
                decibels: 10 * log10(max(1e-12, levels.sums[index] / Double(levels.counts[index])))
            ))
        }
        return windows
    }

    private static let windowsPerSecond = 50.0
    /// A part shorter than 30 seconds is not worth its own reader.
    private static let shortestPart = 1_500

    private struct Part: Sendable {
        let url: URL
        /// The grid windows this part fills, counted from the start of the file.
        let windows: Range<Int>
        let sourceOffset: Double
        let onProgress: @Sendable (Double) -> Void
    }

    /// Every sample lands in the grid window its timestamp falls in, so the result does not depend on where the
    /// reader starts or how it slices its buffers.
    private static func readPart(_ part: Part) async throws -> [SilenceWindow] {
        let asset = AVURLAsset(url: part.url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw SilenceDetectionError.noAudio
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        let startSeconds = Double(part.windows.lowerBound) / windowsPerSecond
        let endSeconds = Double(part.windows.upperBound) / windowsPerSecond
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: max(0, startSeconds), preferredTimescale: 48_000),
            end: CMTime(seconds: endSeconds, preferredTimescale: 48_000)
        )
        guard reader.startReading() else { throw reader.error ?? SilenceDetectionError.noAudio }
        defer { reader.cancelReading() }
        let total = part.windows.count
        let firstSample = part.windows.lowerBound * windowSamples
        var sums = [Double](repeating: 0, count: total)
        var counts = [Int32](repeating: 0, count: total)
        var samples: [Float] = []
        var reported = 0.0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let buffer = CMSampleBufferGetDataBuffer(sample) else { continue }
            let sampleCount = CMBlockBufferGetDataLength(buffer) / MemoryLayout<Float>.size
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard sampleCount > 0, time.isFinite else { continue }
            if samples.count < sampleCount { samples = [Float](repeating: 0, count: sampleCount) }
            let copied = samples.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(buffer, atOffset: 0, dataLength: sampleCount * MemoryLayout<Float>.size,
                                           destination: $0.baseAddress!)
            }
            guard copied == kCMBlockBufferNoErr else { throw SilenceDetectionError.noAudio }
            var position = Int((time * 16_000).rounded()) - firstSample
            samples.withUnsafeBufferPointer { values in
                var index = 0
                if position < 0 {
                    index = min(sampleCount, -position)
                    position += index
                }
                while index < sampleCount {
                    let window = position / windowSamples
                    guard window < total else { break }
                    let taken = min(windowSamples - position % windowSamples, sampleCount - index)
                    var squares: Float = 0
                    vDSP_svesq(values.baseAddress! + index, 1, &squares, vDSP_Length(taken))
                    sums[window] += Double(squares)
                    counts[window] += Int32(taken)
                    index += taken
                    position += taken
                }
            }
            let fraction = min(1, max(0, Double(position) / Double(total * windowSamples)))
            if fraction - reported >= 0.02 {
                reported = fraction
                part.onProgress(fraction)
            }
        }
        if reader.status == .failed { throw reader.error ?? SilenceDetectionError.noAudio }
        part.onProgress(1)
        return gridWindows(.init(part: part, sums: sums, counts: counts))
    }

    /// How far a scan read in several parts is, as one fraction.
    private final class ScanProgress: @unchecked Sendable {
        struct Setup {
            let parts: Int
            let report: (@Sendable (Double) -> Void)?
        }

        struct Step {
            let part: Int
            let fraction: Double
        }

        private let lock = NSLock()
        private var fractions: [Double]
        private var reported = 0.0
        private let report: (@Sendable (Double) -> Void)?

        init(_ setup: Setup) {
            fractions = [Double](repeating: 0, count: setup.parts)
            report = setup.report
        }

        func update(_ step: Step) {
            guard let report else { return }
            lock.lock()
            fractions[step.part] = step.fraction
            let total = fractions.reduce(0, +) / Double(fractions.count)
            let isNews = total - reported >= 0.01
            if isNews { reported = total }
            lock.unlock()
            if isNews { report(total) }
        }
    }

    static func combinedWindows(_ tracks: [[SilenceWindow]]) -> [SilenceWindow] {
        guard tracks.count > 1 else { return tracks.first ?? [] }
        var levels: [Int: Double] = [:]
        for track in tracks {
            for window in track {
                let first = Int(floor(window.start * 50))
                let last = max(first, Int(ceil(window.end * 50 - 0.00001)) - 1)
                for index in first...last { levels[index] = max(levels[index] ?? -120, window.decibels) }
            }
        }
        return levels.keys.sorted().map { index in
            .init(start: Double(index) / 50, end: Double(index + 1) / 50, decibels: levels[index]!)
        }
    }

    static func suggestedThreshold(_ windows: [SilenceWindow]) -> Double {
        let levels = windows.map(\.decibels).filter { $0.isFinite }.sorted()
        guard !levels.isEmpty else { return -42 }
        let noise = levels[Int(Double(levels.count - 1) * 0.15)]
        let speech = levels[Int(Double(levels.count - 1) * 0.85)]
        return min(-25, max(-60, min(noise + 8, speech - 12)))
    }

    struct CutRequest {
        let windows: [SilenceWindow]
        let configuration: SilenceDetectionRequest
    }

    static func cuts(_ request: CutRequest) -> [TimelineCut] {
        let config = request.configuration
        var ranges: [(Double, Double)] = []
        var start: Double?
        var end = 0.0
        for window in coveringTimeline(request.windows, duration: config.takeDuration) {
            let threshold = start == nil ? config.thresholdDB : config.thresholdDB + 3
            if window.decibels < threshold {
                if start == nil { start = window.start }
                end = window.end
            } else if let from = start {
                ranges.append((from, end))
                start = nil
            }
        }
        if let start { ranges.append((start, end)) }
        if config.minimumAudio > 0, ranges.count > 1 {
            ranges = mergingQuietInterruptions(.init(
                ranges: ranges, windows: request.windows, configuration: config
            ))
        }
        let sortedOverrides = config.overrides
            .filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
            .sorted { $0.start < $1.start }
        let restoredCuts = config.previousCuts
            .filter { cut in
                cut.source == .automatic && !cut.isEnabled && cut.start.isFinite && cut.end.isFinite && cut.end > cut.start
                    && !sortedOverrides.contains { $0.start <= cut.start && $0.end >= cut.end }
            }
            .sorted { $0.start < $1.start }
        var restoredIndex = 0
        let detected = ranges.compactMap { range -> TimelineCut? in
            let tick = 1.0 / 600
            let startsAtOrigin = range.0 <= tick
            let endsAtTake = range.1 >= config.takeDuration - tick
            let from = max(0, startsAtOrigin ? range.0 : range.0 + config.paddingAfter)
            let to = min(config.takeDuration, endsAtTake ? range.1 : range.1 - config.paddingBefore)
            let shortest = max(SilenceRemovalSettings.minimumDurationRange.lowerBound, config.minimumSilence)
            guard range.1 - range.0 >= shortest, to - from > 0.02 else { return nil }
            while restoredIndex < restoredCuts.count, restoredCuts[restoredIndex].end <= from { restoredIndex += 1 }
            var check = restoredIndex
            var wasRestored = false
            while check < restoredCuts.count, restoredCuts[check].start < to {
                if restoredCuts[check].end > from {
                    wasRestored = true
                    break
                }
                check += 1
            }
            return TimelineCut(start: from, end: to, kind: .silence, source: .automatic, isEnabled: !wasRestored)
        }
        return applyingOverrides(.init(
            cuts: config.previousCuts.filter { $0.source == .user } + detected,
            overrides: config.overrides
        ))
    }

    private struct MergeRequest {
        let ranges: [(Double, Double)]
        let windows: [SilenceWindow]
        let configuration: SilenceDetectionRequest
    }

    private static func mergingQuietInterruptions(_ request: MergeRequest) -> [(Double, Double)] {
        let config = request.configuration
        let speech = config.speechRanges.filter {
            $0.startTime.isFinite && $0.endTime.isFinite && $0.endTime > $0.startTime
        }.sorted { $0.startTime < $1.startTime }
        let kept = (config.previousCuts.filter { !$0.isEnabled }.map { ($0.start, $0.end) }
            + config.overrides.filter { $0.classification == .sound }.map { ($0.start, $0.end) })
            .sorted { $0.0 < $1.0 }
        let quietLimit = min(-30, config.thresholdDB + 12)
        let tick = 1.0 / 600
        var merged: [(Double, Double)] = []
        var speechIndex = 0
        var keptIndex = 0
        var windowIndex = 0
        for range in request.ranges {
            guard let last = merged.last, range.0 - last.1 <= config.minimumAudio + tick else {
                merged.append(range)
                continue
            }
            while speechIndex < speech.count, speech[speechIndex].endTime <= last.1 { speechIndex += 1 }
            let containsSpeech = speechIndex < speech.count && speech[speechIndex].startTime < range.0
            while keptIndex < kept.count, kept[keptIndex].1 <= last.0 { keptIndex += 1 }
            var keptCheck = keptIndex
            var containsKeptRange = false
            while keptCheck < kept.count, kept[keptCheck].0 < range.1 {
                if kept[keptCheck].1 > last.0 {
                    containsKeptRange = true
                    break
                }
                keptCheck += 1
            }
            while windowIndex < request.windows.count, request.windows[windowIndex].end <= last.1 { windowIndex += 1 }
            var index = windowIndex
            var coveredUntil = last.1
            var isQuiet = true
            while index < request.windows.count, request.windows[index].start < range.0 {
                let window = request.windows[index]
                if !window.decibels.isFinite || window.decibels > quietLimit || window.start > coveredUntil + tick {
                    isQuiet = false
                    break
                }
                coveredUntil = max(coveredUntil, window.end)
                index += 1
            }
            let isWordless = config.levels.map { !$0.hasVoice(.init(start: last.1, end: range.0)) } ?? false
            if !containsKeptRange, isWordless || (!containsSpeech && isQuiet), coveredUntil >= range.0 - tick {
                merged[merged.count - 1] = (last.0, range.1)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    private static func coveringTimeline(_ windows: [SilenceWindow], duration: Double) -> [SilenceWindow] {
        guard duration.isFinite, duration > 0, !windows.isEmpty else { return windows }
        var result = windows
        if let first = result.first, first.start > 0 {
            result.insert(.init(start: 0, end: first.start, decibels: -120), at: 0)
        }
        if let last = result.last, last.end < duration {
            result.append(.init(start: last.end, end: duration, decibels: -120))
        }
        return result
    }

    struct OverrideRequest {
        let cuts: [TimelineCut]
        let overrides: [SilenceOverride]
    }

    static func applyingOverrides(_ request: OverrideRequest) -> [TimelineCut] {
        guard !request.overrides.isEmpty else { return request.cuts }
        var cuts = request.cuts
        for override in request.overrides {
            guard override.start.isFinite, override.end.isFinite, override.end > override.start else { continue }
            cuts = cuts.flatMap { cut -> [TimelineCut] in
                guard cut.kind == .silence, cut.start < override.end, cut.end > override.start else { return [cut] }
                var pieces: [TimelineCut] = []
                if cut.start < override.start {
                    var before = cut
                    before.end = override.start
                    pieces.append(before)
                }
                if cut.end > override.end {
                    pieces.append(.init(
                        start: override.end, end: cut.end, kind: cut.kind,
                        source: cut.source, isEnabled: cut.isEnabled
                    ))
                }
                return pieces
            }
            cuts.append(.init(
                id: override.id, start: override.start, end: override.end, kind: .silence,
                source: .user, isEnabled: override.classification == .silence
            ))
        }
        return cuts.sorted { $0.start < $1.start }
    }

    struct ClassificationRequest {
        let range: EditorTimeRange
        let classification: SilenceClassification
        let edits: TimelineEdits
        let duration: Double
    }

    static func classifying(_ request: ClassificationRequest) -> TimelineEdits? {
        guard let range = EditorTimeRange.resolve(.init(
            anchor: request.range.start, head: request.range.end, duration: request.duration
        )), range.canCut else { return nil }
        var edits = request.edits
        edits.silenceOverrides = edits.silenceOverrides.flatMap { override -> [SilenceOverride] in
            guard override.start < range.end, override.end > range.start else { return [override] }
            var pieces: [SilenceOverride] = []
            if override.start < range.start {
                var before = override
                before.end = range.start
                pieces.append(before)
            }
            if override.end > range.end {
                pieces.append(.init(
                    id: UUID(), start: range.end, end: override.end, classification: override.classification
                ))
            }
            return pieces
        }
        edits.silenceOverrides.append(.init(
            id: UUID(), start: range.start, end: range.end, classification: request.classification
        ))
        edits.silenceOverrides.sort { $0.start < $1.start }
        if request.classification == .sound {
            var silenceEdits = edits
            silenceEdits.cuts = edits.cuts.filter { $0.kind == .silence }
            if let restored = EditorTimeRange.restoring(.init(
                range: range, edits: silenceEdits, takeDuration: request.duration
            )) {
                edits.cuts = edits.cuts.filter { $0.kind != .silence } + restored.cuts
            }
        }
        if request.edits.silenceRemovalApplied || request.edits.enabledCuts.contains(where: { $0.kind == .silence }) {
            edits.silenceRemovalApplied = true
            edits.cuts = applyingOverrides(.init(cuts: edits.cuts, overrides: edits.silenceOverrides))
            let map = TimelineTimeMap(takeDuration: TimelineTimeMap.time(request.duration), cuts: edits.cuts)
            guard map.outputDuration.seconds >= 0.1 else { return nil }
        }
        return edits
    }
}

enum SilenceDetectionError: LocalizedError {
    case noAudio
    var errorDescription: String? { "No readable audio was found. Select a take with a microphone or audio track." }
}

actor SilenceWindowCache {
    typealias Configuration = DiskCacheConfiguration

    struct Key: Sendable {
        let file: MediaFileFingerprint
        let sourceOffset: Double

        var id: String { "\(file.cacheKey)-\(sourceOffset.bitPattern)" }
    }

    struct SaveRequest {
        let key: Key
        let windows: [SilenceWindow]
    }

    static let shared = SilenceWindowCache(.init(
        directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BlitzRecorder/SilenceWindows-v1", isDirectory: true),
        byteLimit: 128 * 1_024 * 1_024
    ))

    private static let maximumWindows = 2_000_000
    private let configuration: Configuration
    private let header = Data("BRSW0001".utf8)

    init(_ configuration: Configuration) {
        self.configuration = configuration
    }

    func load(_ key: Key) -> [SilenceWindow]? {
        let url = fileURL(key)
        guard !Task.isCancelled,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count >= 16, data.prefix(8) == header else { return nil }
        let count = data.withUnsafeBytes { Int(UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self))) }
        let stride = 3 * MemoryLayout<Double>.size
        guard count > 0, count <= Self.maximumWindows, data.count == 16 + count * stride else { return nil }
        let windows = data.withUnsafeBytes { bytes in
            (0..<count).map { index in
                let offset = 16 + index * stride
                return SilenceWindow(
                    start: bytes.loadUnaligned(fromByteOffset: offset, as: Double.self),
                    end: bytes.loadUnaligned(fromByteOffset: offset + 8, as: Double.self),
                    decibels: bytes.loadUnaligned(fromByteOffset: offset + 16, as: Double.self)
                )
            }
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return windows
    }

    func save(_ request: SaveRequest) {
        guard !Task.isCancelled, !request.windows.isEmpty, request.windows.count <= Self.maximumWindows else { return }
        var data = header
        data.reserveCapacity(16 + request.windows.count * 24)
        var count = UInt64(request.windows.count).littleEndian
        withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }
        for window in request.windows {
            for value in [window.start, window.end, window.decibels] {
                withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
            }
        }
        configuration.write(.init(data: data, url: fileURL(request.key)))
    }

    private func fileURL(_ key: Key) -> URL {
        configuration.directory.appendingPathComponent("\(key.id).brsw")
    }
}

/// Audio scans in progress. A second request for the same file joins the scan already reading it, so the editor
/// picks up the scan started when the recording stopped instead of reading the sound twice.
actor SilenceWindowScans {
    struct Scan {
        let request: SilenceDetectionRequest
        let key: SilenceWindowCache.Key
    }

    private struct Report {
        let id: String
        let fraction: Double
    }

    static let shared = SilenceWindowScans()

    private var running: [String: Task<[SilenceWindow], Error>] = [:]
    private var observers: [String: [@Sendable (Double) -> Void]] = [:]

    func windows(_ scan: Scan) async throws -> [SilenceWindow] {
        let id = scan.key.id
        if let onProgress = scan.request.onProgress { observers[id, default: []].append(onProgress) }
        let task = running[id] ?? start(scan)
        return try await task.value
    }

    private func start(_ scan: Scan) -> Task<[SilenceWindow], Error> {
        let id = scan.key.id
        let key = scan.key
        var request = scan.request
        request.onProgress = { [weak self] fraction in
            Task { await self?.report(.init(id: id, fraction: fraction)) }
        }
        let task = Task.detached(priority: .userInitiated) { [request] in
            if let cached = await SilenceWindowCache.shared.load(key) { return cached }
            let computed = try await SilenceDetection.windows(request)
            await SilenceWindowCache.shared.save(.init(key: key, windows: computed))
            return computed
        }
        running[id] = task
        Task {
            _ = try? await task.value
            finish(id)
        }
        return task
    }

    private func report(_ report: Report) {
        for observer in observers[report.id] ?? [] { observer(report.fraction) }
    }

    private func finish(_ id: String) {
        running[id] = nil
        observers[id] = nil
    }
}

/// One track silence is measured on, placed on the take's timeline.
struct SilenceAudioSource: Equatable, Sendable {
    let url: URL
    let role: String
    let offset: Double
}

extension RecordingProject {
    /// The microphone and Mac audio, or the recording's own sound when neither was recorded.
    var silenceAudioSources: [SilenceAudioSource] {
        let audio = sources.filter { ["microphone", "systemAudio"].contains($0.role) && $0.exists }
        let fallback = sources.first { ["screen", "camera"].contains($0.role) && $0.exists }
        return (audio.isEmpty ? fallback.map { [$0] } ?? [] : audio).map {
            .init(url: URL(fileURLWithPath: $0.path), role: $0.role,
                  offset: sourceOffset(forRole: $0.role) - timelineTrimOffsetSeconds)
        }
    }
}

extension SilenceDetection {
    static func cachedWindows(_ request: SilenceDetectionRequest) async throws -> [SilenceWindow] {
        guard let file = MediaFileFingerprint(url: request.audioURL) else { return try await windows(request) }
        return try await SilenceWindowScans.shared.windows(.init(
            request: request, key: .init(file: file, sourceOffset: request.sourceOffset)
        ))
    }

    /// Reads a new take's sound in the background, so its silences are found by the time the editor shows it.
    /// Only the file and its offset decide what is read; the cut settings are applied later, in the editor.
    static func prewarm(_ project: RecordingProject) {
        let settings = SilenceRemovalSettings.standard
        for source in project.silenceAudioSources {
            Task.detached(priority: .userInitiated) {
                _ = try? await cachedWindows(.init(
                    audioURL: source.url, takeDuration: 0, sourceOffset: source.offset,
                    minimumSilence: settings.minimumDuration, thresholdDB: settings.threshold, previousCuts: []
                ))
            }
        }
    }
}
