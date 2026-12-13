import Foundation

struct PhoneMovie {
    let recording: PhoneRecording
    let tool: URL

    func filter() throws -> String {
        guard !recording.sections.isEmpty, recording.sections.count < 240 else {
            throw DesktopError.invalid("Keep the full iPhone file and open the preview to edit this recording.")
        }
        var keep = [String](), offsets = [String]()
        var previous: Double?
        func seconds(_ time: Double) -> String {
            String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), time)
        }
        for item in recording.sections {
            guard item.start.isFinite, item.start >= 0, item.start >= previous ?? 0 else {
                throw DesktopError.invalid("The iPhone timeline is invalid.")
            }
            if let previous {
                offsets.append("\(seconds(item.start - previous))*gte(T,\(seconds(item.start)))")
            }
            var part = "gte(t,\(seconds(item.start)))"
            if let end = item.end {
                guard end.isFinite, end >= item.start else { throw DesktopError.invalid("Invalid camera pause.") }
                part += "*lt(t,\(seconds(end)))"
            }
            previous = item.end
            keep.append(part)
        }
        let offset = offsets.isEmpty ? "" : "-(" + offsets.joined(separator: "+") + ")/TB"
        return ["setpts=PTS-STARTPTS", "select='\(keep.joined(separator: "+"))'",
                "setpts='PTS\(offset)'", "setpts=PTS-STARTPTS", "fps=\(recording.fps)",
                "scale='min(iw,3840)':'min(ih,3840)':force_original_aspect_ratio=decrease:force_divisible_by=2",
                "setsar=1", "tpad=stop_mode=clone:stop_duration=0.65"].joined(separator: ",")
    }

    private func render(_ request: (target: URL, duration: Double)) throws {
        var arguments = ["-n", "-nostdin", "-v", "error", "-protocol_whitelist", "file",
                         "-f", "mov", "-i", recording.original.path, "-map", "0:v:0", "-an", "-sn", "-dn",
                         "-vf", try filter() + ",trim=duration=" + String(request.duration), "-map_metadata", "-1"]
        #if os(Windows)
        arguments += ["-pix_fmt", "nv12", "-c:v", "h264_mf", "-b:v", recording.fps >= 60 ? "48000000" : "32000000"]
        #else
        arguments += ["-pix_fmt", "yuv420p", "-c:v", "libx264", "-preset", "veryfast", "-crf", "15"]
        #endif
        arguments += ["-movflags", "+faststart", "-f", "mp4", request.target.path]
        try run((arguments, max(120, request.duration * 6)))
    }

    private func durationOfPreview() throws -> Double? {
        if let length = try LibraryMetrics.movieSeconds(at: recording.proxy) { return length }
        let temp = recording.original.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: temp) }
        let arguments = ["-n", "-nostdin", "-v", "error", "-protocol_whitelist", "file",
                         "-f", "mov", "-i", recording.proxy.path, "-map", "0:v:0", "-map_metadata", "-1",
                         "-c:v", "copy", "-f", "mp4", temp.path]
        try run((arguments, 600))
        return try LibraryMetrics.movieSeconds(at: temp)
    }

    private func run(_ value: (arguments: [String], timeout: Double)) throws {
        let task = Process()
        task.executableURL = tool
        task.arguments = value.arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in finished.signal() }
        try task.run()
        if finished.wait(timeout: .now() + min(604800, value.timeout)) == .timedOut {
            if task.isRunning { task.terminate() }
            throw DesktopError.invalid("The iPhone clip took too long to prepare. The original is saved.")
        }
        guard task.terminationStatus == 0 else {
            throw DesktopError.invalid("Could not prepare the iPhone video. Both the original and the preview are saved.")
        }
    }

    func apply() throws {
        try recording.validate()
        guard PhoneRecording.regular(recording.proxy), PhoneRecording.regular(recording.original),
              let duration = try durationOfPreview(), duration > 0 else {
            throw DesktopError.invalid("The iPhone live preview is missing. Both tracks must be available to align the clip.")
        }
        let output = recording.original.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: output) }
        try render((output, duration))
        let result = try LibraryMetrics.movieSeconds(at: output) ?? 0
        guard abs(result - duration) <= max(0.10, 2 / Double(recording.fps)) else {
            throw DesktopError.invalid("Camera timing did not match (\(result)s for \(duration)s). Kept the preview and original iPhone video.")
        }
        try recording.install(output)
    }
}
