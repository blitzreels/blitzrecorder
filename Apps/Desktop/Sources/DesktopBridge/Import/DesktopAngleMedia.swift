import Foundation

struct DesktopAngleMedia {
    let source: URL
    let duration: Double

    struct Output {
        let file: URL
        let offset: Double
        let length: Double
        let drift: Double
    }

    private func convert(_ arguments: [String]) throws {
        let task = Process()
        task.executableURL = PhoneMonitor.decoder
        task.arguments = ["-n", "-nostdin", "-v", "error", "-protocol_whitelist", "file",
                          "-f", "mov", "-i", source.path, "-map_metadata", "-1", "-sn", "-dn"] + arguments
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in finished.signal() }
        try task.run()
        if finished.wait(timeout: .now() + min(604800, max(120, duration * 8))) == .timedOut {
            if task.isRunning { task.terminate() }
            throw DesktopError.invalid("Syncing these recordings took too long.")
        }
        guard task.terminationStatus == 0 else {
            throw DesktopError.invalid("Could not align this camera with the other recordings.")
        }
    }

    func measure() throws -> DesktopAngleSync.Onsets {
        let pcm = source.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".s16")
        defer { try? FileManager.default.removeItem(at: pcm) }
        try convert(["-map", "0:a:0", "-vn", "-t", "86400", "-ar", "8000", "-ac", "1",
                     "-c:a", "pcm_s16le", "-f", "s16le", pcm.path])
        let file = try FileHandle(forReadingFrom: pcm)
        defer { try? file.close() }
        var values = [Float]()
        var pending = Data()
        while let block = try file.read(upToCount: 160 * 1024), !block.isEmpty {
            pending.append(block)
            let steps = pending.count / 160
            pending.withUnsafeBytes { bytes in
                for index in 0..<steps {
                    var squares: Float = 0
                    for frame in 0..<80 {
                        let sample = bytes.loadUnaligned(fromByteOffset: index * 160 + frame * 2, as: Int16.self)
                        let value = Float(Int16(littleEndian: sample)) / 32768
                        squares += value * value
                    }
                    values.append(sqrt(squares / 80))
                }
            }
            pending.removeFirst(steps * 160)
        }
        return DesktopAngleSync.onsets(loudness: values)
    }

    func alignedVideo(_ output: Output) throws {
        if output.offset < 0.001 && abs(duration - output.length) < 0.001 && output.drift == 0 {
            try copy(to: output.file)
            return
        }
        let tail = max(0, output.length - duration * (1 + output.drift) - output.offset) + 0.16
        let filters = ["setpts=(PTS-STARTPTS)*\(1 + output.drift)",
                       "tpad=start_duration=\(output.offset):stop_duration=\(tail):stop_mode=clone",
                       "trim=duration=\(output.length)"]
        var arguments = ["-map", "0:v:0", "-an", "-vf", filters.joined(separator: ",")]
        #if os(Windows)
        arguments += ["-pix_fmt", "nv12", "-c:v", "h264_mf", "-b:v", "32000000"]
        #else
        arguments += ["-pix_fmt", "yuv420p", "-c:v", "libx264", "-preset", "veryfast", "-crf", "15"]
        #endif
        try convert(arguments + ["-movflags", "+faststart", "-f", "mp4", output.file.path])
        guard let size = try LibraryMetrics.movieSeconds(at: output.file),
              abs(output.length - size) <= 0.15 else { throw DesktopError.invalid("Camera timing did not match.") }
    }

    func alignedAudio(_ output: Output) throws {
        if output.offset < 0.001 && abs(duration - output.length) < 0.001 && output.drift == 0 {
            try copy(to: output.file)
            return
        }
        var filters = [String]()
        if output.drift != 0 { filters.append("atempo=\(1 / (1 + output.drift))") }
        filters += ["asetpts=PTS-STARTPTS+\(output.offset)/TB", "aresample=48000:first_pts=0",
                    "apad=whole_dur=\(output.length)", "atrim=duration=\(output.length)"]
        try convert(["-map", "0:a:0", "-vn", "-af", filters.joined(separator: ","),
                     "-ac", "2", "-c:a", "aac", "-b:a", "192k", "-f", "ipod", output.file.path])
    }

    func copy(to target: URL) throws {
        guard !DesktopProject.linkMedia((source, target)) else { return }
        try FileManager.default.copyItem(at: source, to: target)
    }
}
