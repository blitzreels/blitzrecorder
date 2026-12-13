import BlitzRecorderDomain
import BlitzRecorderEngine
import Foundation
import DesktopBridge

func agentMedia(_ job: (executable: String, arguments: [String])) throws -> Data {
    let process = Process()
    #if os(macOS)
    let bin = "/opt/homebrew/bin/"
    #else
    let bin = "/usr/bin/"
    #endif
    process.executableURL = URL(fileURLWithPath: bin + job.executable)
    process.arguments = ["-v", "error"] + job.arguments
    let stdout = Pipe()
    process.standardOutput = stdout
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    let bytes = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? bytes : Data()
}

func readSpeakerSample(_ sample: DesktopVoiceSample) throws -> Data {
    try agentMedia(("ffmpeg", ["-nostdin", "-ss", String(sample.start), "-protocol_whitelist", "file",
                               "-i", sample.path, "-t", String(sample.duration), "-vn", "-ar", "16000",
                               "-ac", "1", "-c:a", "pcm_s16le", "-f", "wav", "-"]))
}

func agentInput(_ path: String) -> [String] {
    ["-protocol_whitelist", "file", "-f", "mov", "-i", path]
}

func readFrame(_ frame: DesktopAgent.Frame) throws -> Data {
    try agentMedia(("ffmpeg", ["-nostdin", "-ss", String(frame.seconds)] + agentInput(frame.path) + [
        "-frames:v", "1", "-vf", "scale=1280:1280:force_original_aspect_ratio=decrease:force_divisible_by=2",
        "-f", "image2pipe", "-vcodec", "mjpeg", "-"
    ]))
}

func agentDuration(_ path: String) throws -> Double {
    let bytes = try agentMedia(("ffprobe", agentInput(path) + [
        "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1"
    ]))
    return Double(String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
}

func agentLevels(_ path: String) throws -> [Double] {
    let key = "lavfi.astats.Overall.RMS_level"
    let filter = "aformat=sample_rates=48000:channel_layouts=stereo,asetnsamples=n=2400:p=0,"
        + "astats=metadata=1:reset=1:measure_perchannel=none:measure_overall=RMS_level,"
        + "ametadata=mode=print:key=\(key):file=-"
    let bytes = try agentMedia(("ffmpeg", ["-nostdin"] + agentInput(path) + [
        "-t", "86401", "-vn", "-af", filter, "-f", "null", "-"
    ]))
    var levels: [Double] = []
    String(decoding: bytes, as: UTF8.self).enumerateLines { line, _ in
        if line.hasPrefix(key + "="), let db = Double(line.dropFirst(key.count + 1)) {
            levels.append(max(-90, min(db, 0)))
        }
    }
    return levels
}

if DesktopAgent.serveIfRequested((frame: readFrame, editor: (duration: agentDuration, levels: agentLevels))) {
    exit(0)
}

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--finalize" {
    let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    func exists(_ file: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(file).path)
    }
    guard exists(TakeFolderLayout.screenName), !exists(TakeFolderLayout.projectName),
          !exists(TakeFolderLayout.takeManifestName) else { exit(1) }
    var project = PortableProject.screenAndAudio(
        hasMicrophone: exists(TakeFolderLayout.microphoneName),
        hasSystemAudio: exists(TakeFolderLayout.systemAudioName),
        hasCamera: exists(TakeFolderLayout.cameraName)
    )
    for (prefix, first, suffix) in [("microphone", 1, "m4a"), ("camera", 2, "mp4")] {
        var index = first
        while exists("\(prefix)-\(index).\(suffix)") {
            let role = "\(prefix)-\(index)"
            project.sources.append(.init(role: role, path: "\(role).\(suffix)"))
            index += 1
        }
    }
    try TakeJSON.write(TakeManifest(), to: directory.appendingPathComponent(TakeFolderLayout.takeManifestName))
    try TakeJSON.write(project, to: directory.appendingPathComponent(TakeFolderLayout.projectName))
} else {
    while let line = readLine() {
        FileHandle.standardOutput.write(Data((DesktopBridge.handleJSON(.init(input: line, readSample: readSpeakerSample)) + "\n").utf8))
    }
}
