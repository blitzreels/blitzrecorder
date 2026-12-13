import BlitzRecorderEngine
import Foundation

struct LiveAudio {
    struct Packet: Decodable {
        let source: TranscriptWord.Source
        let start: Double
        let pcm: Data
    }

    struct Window: Sendable {
        let source: TranscriptWord.Source
        let start: Double
        let fresh: Double
        let samples: [Int16]

        var duration: Double { Double(samples.count) / 16000 }
        var end: Double { start + duration }
        var audible: Bool {
            samples.contains { abs(Int($0)) >= 40 }
        }
        var wav: Data {
            var bytes = Data("RIFF".utf8)
            func append<T: FixedWidthInteger>(_ number: T) {
                withUnsafeBytes(of: number.littleEndian) { bytes.append(contentsOf: $0) }
            }
            append(UInt32(samples.count * 2 + 36))
            bytes.append(Data("WAVEfmt ".utf8))
            append(UInt32(16))
            append(UInt16(1))
            append(UInt16(1))
            append(UInt32(16000))
            append(UInt32(32000))
            append(UInt16(2))
            append(UInt16(16))
            bytes.append(Data("data".utf8))
            append(UInt32(samples.count * 2))
            samples.withUnsafeBytes { bytes.append(contentsOf: $0) }
            return bytes
        }
    }

    let source: TranscriptWord.Source
    private(set) var start = 0.0
    private(set) var samples = [Int16]()
    private var carry = [Int16]()
    private var prefix = 0
    private var next = 0.0
    private var fresh = 0.0

    init(source: TranscriptWord.Source) {
        self.source = source
    }

    mutating func receive(_ packet: Packet) throws -> [Window] {
        guard packet.source == source, packet.source != .mixed,
              packet.start >= 0, packet.start.isFinite, packet.start < 1e9,
              packet.pcm.count % 4 == 0, packet.pcm.count <= 4_800_000 else {
            throw DesktopError.invalid("Invalid live audio.")
        }
        var result = [Window]()
        if abs(next - packet.start) > 0.12 {
            result += drain()
        }
        if samples.isEmpty && carry.isEmpty {
            start = packet.start
            fresh = start
        }
        next = packet.start + Double(packet.pcm.count) / 192000
        var block = carry
        block.reserveCapacity(block.count + packet.pcm.count / 2)
        packet.pcm.withUnsafeBytes { bytes in
            block.append(contentsOf: bytes.bindMemory(to: Int16.self))
        }
        let count = block.count / 6
        samples.reserveCapacity(samples.count + count)
        for group in 0..<count {
            let at = group * 6
            var sum = 0
            for offset in 0..<6 { sum += Int(block[at + offset]) }
            samples.append(Int16(sum / 6))
        }
        carry = Array(block.dropFirst(count * 6))
        while samples.count - prefix >= 96000 {
            let size = 96000 + prefix
            let window = Window(source: source, start: start, fresh: fresh, samples: Array(samples.prefix(size)))
            if window.audible { result.append(window) }
            prefix = 20000
            samples.removeFirst(size - prefix)
            start = window.end - 1.25
            fresh = window.end
        }
        return result
    }

    mutating func drain() -> [Window] {
        let tail = Window(source: source, start: start, fresh: fresh, samples: samples)
        let meaningful = samples.count - prefix >= 4000 && tail.audible
        self = Self(source: source)
        return meaningful ? [tail] : []
    }
}

struct LiveTranscription: Sendable {
    let root: URL
    let language: String
    let prompt: String

    static func lines(_ data: Data, in window: LiveAudio.Window) throws -> [LiveDocument.Line] {
        let result = try WhisperTranscriptImporter.parse(jsonData: data, mediaPath: "audio.wav", fallbackDuration: window.duration)
        var lines = [LiveDocument.Line]()
        for word in result.words ?? [] {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !["[BLANK_AUDIO]", "[MUSIC]", "[SILENCE]", "(MUSIC)"].contains(text.uppercased()) else { continue }
            let start = min(window.end, max(window.start, window.start + word.startTime))
            let end = min(window.end, max(start, window.start + word.endTime))
            guard (start + end) / 2 >= window.fresh else { continue }
            if let i = lines.indices.last, start < lines[i].end + 1.1,
               !".!?。！？".contains(lines[i].text.last ?? ".") {
                if text.first?.isPunctuation == false { lines[i].text.append(" ") }
                lines[i].text += text
                lines[i].end = max(lines[i].end, end)
            } else {
                lines.append(.init(source: window.source, start: start, end: end, text: text))
            }
        }
        return lines
    }

    func recognize(_ window: LiveAudio.Window) throws -> [LiveDocument.Line] {
        let folder = try LiveTool.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let audio = folder.appendingPathComponent("audio.wav")
        try window.wav.write(to: audio)
        #if os(Windows)
        let tool = root.appendingPathComponent("whisper/whisper-cli.exe")
        #else
        let tool = root.appendingPathComponent("whisper/whisper-cli")
        #endif
        var args = [
            "-m", root.appendingPathComponent("models/ggml-base.bin").path, "-t", "3",
            "-f", audio.path, "-l", language, "-ojf", "-of", audio.path, "-np",
            "--vad", "-vm", root.appendingPathComponent("models/ggml-silero-v6.2.0.bin").path,
            "-vt", "0.35", "-vp", "180"
        ]
        if !prompt.isEmpty { args += ["--prompt", prompt] }
        _ = try LiveTool.run(.init(executable: tool, arguments: args, folder: folder,
                                   input: nil, timeout: 55, progress: nil))
        return try Self.lines(Data(contentsOf: audio.appendingPathExtension("json")), in: window)
    }
}
