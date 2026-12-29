import Accelerate
import AVFoundation
import CryptoKit
import Foundation

/// How the voice is cleaned: a filter that learns the room's steady noise, or Apple's voice isolation model, which
/// keeps only the voice nearest the microphone.
enum VoiceCleanupMethod: String, Codable, Sendable {
    case noiseFilter
    case voiceIsolation
}

struct VoiceCleanupSettings: Codable, Equatable, Sendable {
    var isEnabled = false
    var strength = VoiceCleanupLevel.medium.strength
    var normalizesSpeech = true
    var ducksMusic = false
    var method = VoiceCleanupMethod.noiseFilter
    var enhancesVoice = false
    static let disabled = Self()

    enum CodingKeys: String, CodingKey {
        case isEnabled, strength, normalizesSpeech, ducksMusic, method, enhancesVoice
    }

    init() {}

    /// Projects saved before voice isolation existed used the noise filter.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        strength = try container.decode(Double.self, forKey: .strength)
        normalizesSpeech = try container.decode(Bool.self, forKey: .normalizesSpeech)
        ducksMusic = try container.decode(Bool.self, forKey: .ducksMusic)
        method = try container.decodeIfPresent(VoiceCleanupMethod.self, forKey: .method) ?? .noiseFilter
        enhancesVoice = try container.decodeIfPresent(Bool.self, forKey: .enhancesVoice) ?? false
    }
}

/// Fixed levels, so each one is processed once and switching between them is instant afterwards.
enum VoiceCleanupLevel: CaseIterable {
    case off, light, medium, strong, voiceOnly

    /// The levels this Mac can run: Voice only needs Apple's voice isolation model.
    static var available: [Self] {
        VoiceIsolation.isAvailable ? allCases : allCases.filter { $0 != .voiceOnly }
    }

    var strength: Double {
        switch self {
        case .off: 0
        case .light: 0.35
        case .medium: 0.65
        case .strong, .voiceOnly: 0.9
        }
    }

    var title: String {
        switch self {
        case .off: "Off"
        case .light: "Light"
        case .medium: "Medium"
        case .strong: "Strong"
        case .voiceOnly: "Voice only"
        }
    }

    var detail: String {
        switch self {
        case .off: "Leaves the background as it is. Right for quiet rooms."
        case .light: "Takes the edge off hum and hiss. Your voice stays fully natural."
        case .medium: "Removes most steady background noise. Right for most rooms."
        case .strong: "For loud fans or air conditioning. Speech can sound a little thin."
        case .voiceOnly: "For crowds, music or traffic. Keeps only the nearest voice."
        }
    }

    /// Settings saved before levels existed snap to the closest filter level.
    init(settings: VoiceCleanupSettings) {
        if settings.method == .voiceIsolation {
            self = .voiceOnly
            return
        }
        self = [Self.off, .light, .medium, .strong].min {
            abs($0.strength - settings.strength) < abs($1.strength - settings.strength)
        } ?? .medium
    }

    func applied(to settings: VoiceCleanupSettings) -> VoiceCleanupSettings {
        var applied = settings
        applied.strength = strength
        applied.method = self == .voiceOnly ? .voiceIsolation : .noiseFilter
        return applied
    }
}

/// How much noise reduction a recording needs, judged by how far its quiet moments sit under its loudest speech.
enum RoomNoise {
    /// From this many dB under the voice, the room stays unheard once the voice is brought to full volume.
    static let quietGap = 45.0
    private static let longestListen = 300.0

    static func suggestedLevel(for url: URL) throws -> VoiceCleanupLevel {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let step = AVAudioFrameCount(format.sampleRate / 10)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: step) else {
            throw RecorderError.mediaWriteFailed("Cannot allocate voice cleanup buffers.")
        }
        let end = min(file.length, AVAudioFramePosition(format.sampleRate * longestListen))
        var levels: [Double] = []
        while file.framePosition < end {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: step)
            guard buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
            var total: Float = 0
            for channel in 0..<Int(format.channelCount) {
                var power: Float = 0
                vDSP_measqv(data[channel], 1, &power, vDSP_Length(buffer.frameLength))
                total += power
            }
            levels.append(VoiceEnhancer.decibels(total / Float(format.channelCount)))
        }
        guard !levels.isEmpty else { return .medium }
        levels.sort()
        let gap = levels[levels.count * 99 / 100] - levels[levels.count / 10]
        return gap >= quietGap ? .off : .medium
    }
}

actor VoiceCleanupProcessor {
    static let shared = VoiceCleanupProcessor()

    struct Request {
        let url: URL
        let settings: VoiceCleanupSettings
        /// 0…1 while the file is processed; not called when a cached result exists.
        let progress: @Sendable (Double) -> Void
    }

    func processed(_ request: Request) async throws -> URL {
        guard request.settings.isEnabled else { return request.url }
        guard let fingerprint = MediaFileFingerprint(url: request.url) else {
            throw RecorderError.mediaWriteFailed("The microphone source is unavailable for voice cleanup.")
        }
        let isolates = request.settings.method == .voiceIsolation
        let filters = !isolates && (request.settings.strength > 0 || request.settings.normalizesSpeech)
        guard isolates || filters || request.settings.enhancesVoice else { return request.url }
        let key = fingerprint.cacheKey + "-voice-v1-\(request.settings.strength)-\(request.settings.normalizesSpeech)"
            + (isolates ? "-isolated-v1" : "") + (request.settings.enhancesVoice ? "-studio-v1" : "")
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dev.blitzreels.blitzrecorder/VoiceCleanup", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(name + ".m4a")
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        let scratch = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        var finished = request.url
        let pcm = scratch.appendingPathComponent("processed.caf")
        let share = request.settings.enhancesVoice ? 0.6 / 0.9 : 1
        if isolates {
            let isolated = scratch.appendingPathComponent("isolated.caf")
            try VoiceIsolation.process(.init(source: request.url, destination: isolated,
                                             progress: { request.progress(share * 0.6 * $0) }))
            if request.settings.normalizesSpeech {
                // The filter at zero strength removes nothing and only evens out the isolated voice's volume.
                var leveling = request.settings
                leveling.strength = 0
                try Self.processPCM(.init(source: isolated, destination: pcm, settings: leveling,
                                          progress: { request.progress(share * (0.6 + 0.3 * $0)) }))
            } else {
                try FileManager.default.moveItem(at: isolated, to: pcm)
            }
            finished = pcm
        } else if filters {
            try Self.processPCM(.init(source: request.url, destination: pcm, settings: request.settings,
                                      progress: { request.progress(share * 0.9 * $0) }))
            finished = pcm
        }
        try Task.checkCancellation()
        if request.settings.enhancesVoice {
            let studio = scratch.appendingPathComponent("studio.caf")
            try VoiceEnhancer.process(.init(source: finished, destination: studio,
                                            progress: { request.progress(0.6 + 0.3 * $0) }))
            finished = studio
            try Task.checkCancellation()
        }
        guard let exporter = AVAssetExportSession(asset: AVURLAsset(url: finished), presetName: AVAssetExportPresetAppleM4A) else {
            throw RecorderError.mediaWriteFailed("Cannot encode cleaned microphone audio.")
        }
        let encoded = scratch.appendingPathComponent("processed.m4a")
        try await exporter.export(to: encoded, as: .m4a)
        request.progress(1)
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        try FileManager.default.moveItem(at: encoded, to: destination)
        return destination
    }

    struct PCMRequest {
        let source: URL
        let destination: URL
        let settings: VoiceCleanupSettings
        let progress: (Double) -> Void
    }

    static func processPCM(_ request: PCMRequest) throws {
        let file = try AVAudioFile(forReading: request.source, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        let length = Int(file.length)
        guard channels > 0, length > 0 else {
            throw RecorderError.mediaWriteFailed("The microphone source has no readable samples.")
        }
        let noise = try VoiceNoiseProfile(file: file)
        file.framePosition = 0
        let output = try AVAudioFile(forWriting: request.destination, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let hop = VoiceSpectralFilter.hop
        guard let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(hop)),
              let result = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(hop)) else {
            throw RecorderError.mediaWriteFailed("Cannot allocate voice cleanup buffers.")
        }
        let strength = Float(min(1, max(0, request.settings.strength)))
        let filters = try (0..<channels).map { _ in try VoiceSpectralFilter(noise: noise.power, strength: strength) }
        var first = true
        var written = 0
        var gain: Float = 1
        while written < length {
            try Task.checkCancellation()
            input.frameLength = 0
            if file.framePosition < file.length { try file.read(into: input, frameCount: AVAudioFrameCount(hop)) }
            guard let samples = input.floatChannelData, let destination = result.floatChannelData else { break }
            for channel in 0..<channels {
                filters[channel].process(.init(input: samples[channel], count: Int(input.frameLength),
                                               output: destination[channel]))
            }
            if first { first = false; continue }
            let count = min(hop, length - written)
            var energy: Float = 0
            vDSP_rmsqv(destination[0], 1, &energy, vDSP_Length(count))
            var peak: Float = 0
            for channel in 0..<channels {
                var channelPeak: Float = 0
                vDSP_maxmgv(destination[channel], 1, &channelPeak, vDSP_Length(count))
                peak = max(peak, channelPeak)
            }
            var target = gain
            if request.settings.normalizesSpeech && energy > max(0.003, noise.quietest * 2) {
                target = min(3, max(0.5, 0.125 / max(energy, 0.001)))
            }
            if !request.settings.normalizesSpeech { target = 1 }
            let nextGain = min(gain + (target - gain) * 0.06, 0.97 / max(peak, 0.0001))
            var step = (nextGain - gain) / Float(count)
            var low: Float = -0.98
            var high: Float = 0.98
            result.frameLength = AVAudioFrameCount(count)
            for channel in 0..<channels {
                var start = gain + step
                vDSP_vrampmul(destination[channel], 1, &start, &step, destination[channel], 1, vDSP_Length(count))
                vDSP_vclip(destination[channel], 1, &low, &high, destination[channel], 1, vDSP_Length(count))
            }
            gain = nextGain
            try output.write(from: result)
            written += count
            if written % (hop * 200) < hop { request.progress(Double(written) / Double(length)) }
        }
        guard written == length else { throw RecorderError.mediaWriteFailed("Voice cleanup stopped before the end of the source.") }
    }
}

/// The room's steady noise, learned from the quietest moments of the first 45 seconds.
private struct VoiceNoiseProfile {
    /// Average power of the noise at each frequency.
    let power: [Float]
    /// RMS of the quietest moment.
    let quietest: Float

    private struct Moment {
        let energy: Float
        let samples: [Float]
    }

    init(file: AVAudioFile) throws {
        let format = file.processingFormat
        let size = VoiceSpectrum.size
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(size)) else {
            throw RecorderError.mediaWriteFailed("Cannot allocate voice cleanup buffers.")
        }
        var share = 1 / Float(format.channelCount)
        var moments: [Moment] = []
        var loudest: Float = 0
        let end = min(file.length, AVAudioFramePosition(format.sampleRate * 45))
        while file.framePosition < end {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: AVAudioFrameCount(size))
            guard buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
            var mono = [Float](repeating: 0, count: size)
            for channel in 0..<Int(format.channelCount) {
                vDSP_vsma(data[channel], 1, &share, mono, 1, &mono, 1, vDSP_Length(buffer.frameLength))
            }
            var energy: Float = 0
            vDSP_rmsqv(mono, 1, &energy, vDSP_Length(size))
            loudest = max(loudest, energy)
            guard energy > 0.00001, moments.count < 24 || energy < (moments.last?.energy ?? 0) else { continue }
            moments.insert(.init(energy: energy, samples: mono),
                           at: moments.firstIndex { $0.energy > energy } ?? moments.count)
            if moments.count > 24 { moments.removeLast() }
        }
        let spectrum = try VoiceSpectrum()
        var total = [Float](repeating: 0, count: size)
        for moment in moments {
            spectrum.forward(moment.samples)
            vDSP_vadd(total, 1, spectrum.power(), 1, &total, 1, vDSP_Length(size))
        }
        quietest = moments.first?.energy ?? 0
        // Someone talking from start to end leaves no quiet moment, so the voice itself is not taken for noise.
        var scale = (quietest > loudest * 0.7 ? 0.25 : 1) / Float(max(1, moments.count))
        vDSP_vsmul(total, 1, &scale, &total, 1, vDSP_Length(size))
        power = total
    }
}

/// Turns down the frequencies of one channel that are no louder than the room's noise. Works in overlapping halves,
/// so each call returns the audio given to the call before it. Everything per sample runs in Accelerate: the same
/// loops written in Swift take 35 times longer in a debug build.
private final class VoiceSpectralFilter {
    static let hop = VoiceSpectrum.size / 2

    struct Block {
        let input: UnsafePointer<Float>
        /// How many samples `input` holds, up to `hop`; the rest counts as silence.
        let count: Int
        let output: UnsafeMutablePointer<Float>
    }

    private let spectrum: VoiceSpectrum
    private let scaledNoise: [Float]
    private let strength: Float
    private var frame = [Float](repeating: 0, count: VoiceSpectrum.size)
    private var overlap = [Float](repeating: 0, count: VoiceSpectralFilter.hop)
    private var amount = [Float](repeating: 0, count: VoiceSpectrum.size)

    init(noise: [Float], strength: Float) throws {
        spectrum = try VoiceSpectrum()
        scaledNoise = noise.map { $0 * -1.4 }
        self.strength = strength
    }

    func process(_ block: Block) {
        let hop = Self.hop
        let length = vDSP_Length(VoiceSpectrum.size)
        frame.withUnsafeMutableBufferPointer { frame in
            guard let start = frame.baseAddress else { return }
            start.update(from: start + hop, count: hop)
            (start + hop).update(repeating: 0, count: hop)
            (start + hop).update(from: block.input, count: block.count)
        }
        spectrum.forward(frame)
        var power = spectrum.power()
        var smallest: Float = 0.00000001
        var none: Float = 0
        var whole: Float = 1
        var floor: Float = 0.1
        var size = Int32(VoiceSpectrum.size)
        vDSP_vthr(power, 1, &smallest, &power, 1, length)
        vDSP_vdiv(power, 1, scaledNoise, 1, &amount, 1, length)
        vDSP_vsadd(amount, 1, &whole, &amount, 1, length)
        vDSP_vthr(amount, 1, &none, &amount, 1, length)
        vvsqrtf(&power, amount, &size)
        vDSP_vthr(power, 1, &floor, &power, 1, length)
        var share = strength
        var rest = 1 - strength
        vDSP_vsmsa(power, 1, &share, &rest, &amount, 1, length)
        spectrum.scale(by: amount)
        spectrum.inverse { cleaned in
            vDSP_vadd(cleaned, 1, overlap, 1, block.output, 1, vDSP_Length(hop))
            overlap.withUnsafeMutableBufferPointer { $0.baseAddress?.update(from: cleaned + hop, count: hop) }
        }
    }
}

/// A windowed Fourier transform that keeps its buffers between calls.
private final class VoiceSpectrum {
    static let size = 1024

    private let forwardSetup: vDSP_DFT_Setup
    private let inverseSetup: vDSP_DFT_Setup
    private let window: [Float]
    private let inverseWindow: [Float]
    private let zeros = [Float](repeating: 0, count: VoiceSpectrum.size)
    private var windowed = [Float](repeating: 0, count: VoiceSpectrum.size)
    private var real = [Float](repeating: 0, count: VoiceSpectrum.size)
    private var imaginary = [Float](repeating: 0, count: VoiceSpectrum.size)
    private var samples = [Float](repeating: 0, count: VoiceSpectrum.size)
    private var discarded = [Float](repeating: 0, count: VoiceSpectrum.size)

    init() throws {
        let size = Self.size
        guard let forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .FORWARD),
              let inverse = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .INVERSE) else {
            throw RecorderError.mediaWriteFailed("Voice cleanup is unavailable on this Mac.")
        }
        forwardSetup = forward
        inverseSetup = inverse
        let window = (0..<size).map { sqrt(0.5 - 0.5 * cos(2 * .pi * Float($0) / Float(size))) }
        self.window = window
        inverseWindow = window.map { $0 / Float(size) }
    }

    deinit {
        vDSP_DFT_DestroySetup(forwardSetup)
        vDSP_DFT_DestroySetup(inverseSetup)
    }

    func forward(_ input: [Float]) {
        vDSP_vmul(input, 1, window, 1, &windowed, 1, vDSP_Length(Self.size))
        vDSP_DFT_Execute(forwardSetup, windowed, zeros, &real, &imaginary)
    }

    func power() -> [Float] {
        var power = [Float](repeating: 0, count: Self.size)
        vDSP_vmma(real, 1, real, 1, imaginary, 1, imaginary, 1, &power, 1, vDSP_Length(Self.size))
        return power
    }

    func scale(by amount: [Float]) {
        vDSP_vmul(real, 1, amount, 1, &real, 1, vDSP_Length(Self.size))
        vDSP_vmul(imaginary, 1, amount, 1, &imaginary, 1, vDSP_Length(Self.size))
    }

    func inverse(_ body: (UnsafePointer<Float>) -> Void) {
        vDSP_DFT_Execute(inverseSetup, real, imaginary, &samples, &discarded)
        vDSP_vmul(samples, 1, inverseWindow, 1, &samples, 1, vDSP_Length(Self.size))
        samples.withUnsafeBufferPointer { if let start = $0.baseAddress { body(start) } }
    }
}
