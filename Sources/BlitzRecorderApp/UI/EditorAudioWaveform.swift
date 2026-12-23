import AVFoundation
import Accelerate
import Foundation

final class EditorAudioWaveform: Sendable {
    struct Request {
        let peaks: [Float]
    }

    struct ColumnRequest {
        let index: Int
        let count: Int
    }

    let levels: [[Float]]

    init(_ request: Request) {
        var peaks = request.peaks.map { $0.isFinite ? max(0, $0) : 0 }
        if let maximum = peaks.max(), maximum > 0, maximum != 1 {
            for index in peaks.indices { peaks[index] /= maximum }
        }
        levels = Self.makeLevels(peaks)
    }

    init?(cachedPeaks: [Float]) {
        guard cachedPeaks.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) else { return nil }
        levels = Self.makeLevels(cachedPeaks)
    }

    private static func makeLevels(_ initial: [Float]) -> [[Float]] {
        var peaks = initial
        var levels = [peaks]
        while peaks.count > 1 {
            var reduced = [Float](repeating: 0, count: (peaks.count + 1) / 2)
            peaks.withUnsafeBufferPointer { source in
                reduced.withUnsafeMutableBufferPointer { destination in
                    vDSP_vmax(source.baseAddress!, 2, source.baseAddress!.advanced(by: 1), 2,
                              destination.baseAddress!, 1, vDSP_Length(peaks.count / 2))
                }
            }
            if !peaks.count.isMultiple(of: 2) { reduced[reduced.count - 1] = peaks[peaks.count - 1] }
            peaks = reduced
            levels.append(peaks)
        }
        return levels
    }

    var overview: [Float] {
        levels.first { $0.count <= 4_096 } ?? []
    }

    func amplitude(_ request: ColumnRequest) -> Float {
        let sampleCount = levels[0].count
        guard sampleCount > 0, request.count > 0, request.index >= 0, request.index < request.count else { return 0 }
        let first = request.index * sampleCount / request.count
        return peak(.init(start: first, end: max(first + 1, (request.index + 1) * sampleCount / request.count)))
    }

    struct RangeRequest {
        let start: Double
        let end: Double
    }

    func amplitude(_ request: RangeRequest) -> Float {
        let count = levels[0].count
        guard count > 0, request.start.isFinite, request.end.isFinite, request.end > request.start else { return 0 }
        let first = Int(floor(min(1, max(0, request.start)) * Double(count)))
        let end = Int(ceil(min(1, max(0, request.end)) * Double(count)))
        return peak(.init(start: first, end: max(first, end)))
    }

    private struct PeakRequest {
        let start: Int
        let end: Int
    }

    private func peak(_ request: PeakRequest) -> Float {
        var first = request.start
        var end = request.end
        var level = 0
        var peak: Float = 0
        while first < end {
            if first % 2 == 1 {
                peak = max(peak, levels[level][first])
                first += 1
            }
            if end % 2 == 1 {
                end -= 1
                peak = max(peak, levels[level][end])
            }
            first /= 2
            end /= 2
            level += 1
        }
        return peak
    }

    struct LoadRequest {
        let asset: AVURLAsset
        let duration: Double
    }

    private static let minimumPartSeconds = 30.0

    static func load(_ request: LoadRequest) async -> EditorAudioWaveform? {
        guard !Task.isCancelled, request.duration.isFinite, request.duration > 0 else { return nil }
        let cacheKey = MediaFileFingerprint(url: request.asset.url).map {
            EditorWaveformCache.Key(file: $0, duration: request.duration)
        }
        if let cacheKey, let waveform = await EditorWaveformCache.shared.load(cacheKey) { return waveform }
        let peaks: [Float]?
        if let direct = await loadDirectAudioPeaks(url: request.asset.url, duration: request.duration) {
            peaks = direct
        } else {
            peaks = await loadAssetReaderPeaks(asset: request.asset, duration: request.duration)
        }
        guard let peaks, !Task.isCancelled else { return nil }
        let waveform = EditorAudioWaveform(.init(peaks: peaks))
        if let cacheKey { await EditorWaveformCache.shared.save(.init(key: cacheKey, waveform: waveform)) }
        return waveform
    }

    /// Standalone audio files (`.m4a`, `.wav`, `.caf`) decode directly in parallel parts via `AVAudioFile`,
    /// avoiding single-threaded `AVAssetReader` bottlenecks on hour-long recordings.
    private static func loadDirectAudioPeaks(url: URL, duration: Double) async -> [Float]? {
        guard let probe = try? AVAudioFile(forReading: url) else { return nil }
        let format = probe.processingFormat
        let sampleRate = format.sampleRate
        let totalFrames = Int(probe.length)
        let channels = Int(format.channelCount)
        guard sampleRate.isFinite, sampleRate > 0, totalFrames > 0, channels > 0,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else { return nil }
        let bucketCount = EditorAudioPeakAccumulator.bucketCount(for: duration)
        let parts = max(1, min(min(8, ProcessInfo.processInfo.activeProcessorCount),
                               Int(duration / minimumPartSeconds)))
        let framesPerPart = (totalFrames + parts - 1) / parts
        return await withTaskGroup(of: (Int, [Float])?.self) { group in
            for part in 0..<parts {
                let startFrame = part * framesPerPart
                let endFrame = min(totalFrames, startFrame + framesPerPart)
                guard endFrame > startFrame else { continue }
                group.addTask {
                    decodeAudioFilePart(
                        url: url, startFrame: startFrame, endFrame: endFrame,
                        duration: duration, bucketCount: bucketCount
                    )
                }
            }
            var combined = [Float](repeating: 0, count: bucketCount)
            for await slice in group {
                guard !Task.isCancelled, let (firstBucket, values) = slice else { return nil }
                for offset in values.indices {
                    let index = firstBucket + offset
                    if index < bucketCount { combined[index] = max(combined[index], values[offset]) }
                }
            }
            return combined
        }
    }

    private static func decodeAudioFilePart(
        url: URL, startFrame: Int, endFrame: Int, duration: Double, bucketCount: Int
    ) -> (Int, [Float])? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        let channels = Int(format.channelCount)
        let chunk = 65_536
        guard sampleRate > 0, channels > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk)) else {
            return nil
        }
        let firstBucket = min(bucketCount - 1, max(0, Int(floor((Double(startFrame) / sampleRate) / duration * Double(bucketCount)))))
        let lastBucket = min(bucketCount - 1, max(firstBucket, Int(floor((Double(max(startFrame, endFrame - 1)) / sampleRate) / duration * Double(bucketCount)))))
        var peaks = [Float](repeating: 0, count: lastBucket - firstBucket + 1)
        file.framePosition = AVAudioFramePosition(startFrame)
        while Int(file.framePosition) < endFrame {
            guard !Task.isCancelled else { return nil }
            let currentFrame = Int(file.framePosition)
            let count = AVAudioFrameCount(min(chunk, endFrame - currentFrame))
            guard (try? file.read(into: buffer, frameCount: count)) != nil else { return nil }
            let read = Int(buffer.frameLength)
            guard read > 0, let channelData = buffer.floatChannelData else { break }
            let chunkStartTime = Double(currentFrame) / sampleRate
            var frame = 0
            while frame < read {
                let time = chunkStartTime + Double(frame) / sampleRate
                guard time < duration else { break }
                let bucket = min(lastBucket, max(firstBucket, Int(floor(time / duration * Double(bucketCount) + 0.000_000_1))))
                let boundary = Double(bucket + 1) * duration / Double(bucketCount)
                let boundaryFrame = ceil((boundary - chunkStartTime) * sampleRate - 0.000_001)
                let end = max(frame + 1, Int(min(Double(read), max(0, boundaryFrame))))
                let sliceLength = vDSP_Length(end - frame)
                var bucketPeak = peaks[bucket - firstBucket]
                for channel in 0..<channels {
                    var peak: Float = 0
                    vDSP_maxmgv(channelData[channel].advanced(by: frame), 1, &peak, sliceLength)
                    if peak.isFinite { bucketPeak = max(bucketPeak, peak) }
                }
                peaks[bucket - firstBucket] = bucketPeak
                frame = end
            }
        }
        return (firstBucket, peaks)
    }

    private static func loadAssetReaderPeaks(asset: AVURLAsset, duration: Double) async -> [Float]? {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let bucketCount = EditorAudioPeakAccumulator.bucketCount(for: duration)
        let parts = max(1, min(min(6, ProcessInfo.processInfo.activeProcessorCount),
                               Int(duration / minimumPartSeconds)))
        if parts == 1 {
            return readAssetReaderPart(
                asset: asset, track: track, timeRange: nil,
                duration: duration, bucketRange: 0..<bucketCount, totalBuckets: bucketCount
            )
        }
        let url = asset.url
        let secondsPerPart = duration / Double(parts)
        return await withTaskGroup(of: (Int, [Float])?.self) { group in
            for part in 0..<parts {
                let start = Double(part) * secondsPerPart
                let end = part == parts - 1 ? duration : Double(part + 1) * secondsPerPart
                let firstBucket = min(bucketCount - 1, max(0, Int(floor(start / duration * Double(bucketCount)))))
                let endBucket = min(bucketCount, max(firstBucket + 1, Int(ceil(end / duration * Double(bucketCount)))))
                let range = CMTimeRange(
                    start: CMTime(seconds: start, preferredTimescale: 48_000),
                    end: CMTime(seconds: end, preferredTimescale: 48_000)
                )
                group.addTask {
                    let partAsset = AVURLAsset(url: url)
                    guard let partTrack = try? await partAsset.loadTracks(withMediaType: .audio).first,
                          let slice = readAssetReaderPart(
                            asset: partAsset, track: partTrack, timeRange: range,
                            duration: duration, bucketRange: firstBucket..<endBucket, totalBuckets: bucketCount
                          ) else { return nil }
                    return (firstBucket, slice)
                }
            }
            var combined = [Float](repeating: 0, count: bucketCount)
            for await slice in group {
                guard !Task.isCancelled, let (firstBucket, values) = slice else { return nil }
                for offset in values.indices {
                    let index = firstBucket + offset
                    if index < bucketCount { combined[index] = max(combined[index], values[offset]) }
                }
            }
            return combined
        }
    }

    private static func readAssetReaderPart(
        asset: AVURLAsset,
        track: AVAssetTrack,
        timeRange: CMTimeRange?,
        duration: Double,
        bucketRange: Range<Int>,
        totalBuckets: Int
    ) -> [Float]? {
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        if let timeRange { reader.timeRange = timeRange }
        guard reader.startReading() else { return nil }
        var accumulator = EditorAudioPeakAccumulator(duration: duration, bucketRange: bucketRange, totalBuckets: totalBuckets)
        var scratch: [Float] = []
        while reader.status == .reading, let buffer = output.copyNextSampleBuffer() {
            if Task.isCancelled {
                reader.cancelReading()
                return nil
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer),
                let format = CMSampleBufferGetFormatDescription(buffer),
                let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
            else { continue }
            let byteCount = CMBlockBufferGetDataLength(block)
            let sampleCount = byteCount / MemoryLayout<Float>.size
            guard sampleCount > 0 else { continue }
            if scratch.count < sampleCount { scratch = [Float](repeating: 0, count: sampleCount) }
            let status = scratch.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: byteCount, destination: $0.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { continue }
            scratch.withUnsafeBufferPointer {
                accumulator.append(
                    .init(
                        samples: UnsafeBufferPointer(start: $0.baseAddress, count: sampleCount),
                        startTime: CMSampleBufferGetPresentationTimeStamp(buffer).seconds,
                        sampleRate: description.mSampleRate,
                        channelCount: Int(description.mChannelsPerFrame)
                    ))
            }
        }
        guard reader.status == .completed, !Task.isCancelled else { return nil }
        return accumulator.peaks
    }
}

struct EditorAudioPeakAccumulator {
    struct Request {
        let samples: UnsafeBufferPointer<Float>
        let startTime: Double
        let sampleRate: Double
        let channelCount: Int
    }

    let duration: Double
    let totalBuckets: Int
    let bucketOffset: Int
    private(set) var peaks: [Float]

    static func bucketCount(for duration: Double) -> Int {
        let clean = duration.isFinite ? max(0, duration) : 0
        return max(1, Int(min(8_000_000, ceil(clean * 1_000))))
    }

    init(duration: Double) {
        let count = Self.bucketCount(for: duration)
        self.init(duration: duration, bucketRange: 0..<count, totalBuckets: count)
    }

    init(duration: Double, bucketRange: Range<Int>, totalBuckets: Int) {
        self.duration = duration.isFinite ? max(0, duration) : 0
        self.totalBuckets = max(1, totalBuckets)
        self.bucketOffset = bucketRange.lowerBound
        peaks = [Float](repeating: 0, count: max(1, bucketRange.count))
    }

    mutating func append(_ request: Request) {
        guard duration > 0, request.startTime.isFinite,
            request.sampleRate.isFinite, request.sampleRate > 0,
            request.channelCount > 0, let samples = request.samples.baseAddress
        else { return }
        let frameCount = request.samples.count / request.channelCount
        let framesBeforeStart = max(0, ceil(-request.startTime * request.sampleRate))
        var frame = Int(min(Double(frameCount), framesBeforeStart))
        let lastBucket = bucketOffset + peaks.count - 1
        while frame < frameCount {
            let time = request.startTime + Double(frame) / request.sampleRate
            guard time < duration else { break }
            let bucket = min(totalBuckets - 1, max(0, Int(floor(time / duration * Double(totalBuckets) + 0.000_000_1))))
            let boundary = Double(bucket + 1) * duration / Double(totalBuckets)
            let boundaryFrame = ceil((boundary - request.startTime) * request.sampleRate - 0.000_001)
            let end = max(frame + 1, Int(min(Double(frameCount), max(0, boundaryFrame))))
            if bucket >= bucketOffset && bucket <= lastBucket {
                var peak: Float = 0
                vDSP_maxmgv(
                    samples.advanced(by: frame * request.channelCount), 1, &peak,
                    vDSP_Length((end - frame) * request.channelCount)
                )
                if peak.isFinite { peaks[bucket - bucketOffset] = max(peaks[bucket - bucketOffset], peak) }
            }
            frame = end
        }
    }
}
