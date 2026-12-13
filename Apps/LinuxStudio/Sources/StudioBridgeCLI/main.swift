import BlitzRecorderDomain
import BlitzRecorderEngine
import Foundation
import DesktopBridge

func readFrame(_ frame: DesktopAgent.Frame) throws -> Data {
    let process = Process()
    #if os(macOS)
    process.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
    #else
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ffmpeg")
    #endif
    process.arguments = ["-nostdin", "-v", "error", "-ss", String(frame.seconds),
                         "-protocol_whitelist", "file", "-f", "mov", "-i", frame.path, "-frames:v", "1",
                         "-vf", "scale=1280:1280:force_original_aspect_ratio=decrease:force_divisible_by=2",
                         "-f", "image2pipe", "-vcodec", "mjpeg", "-"]
    let stdout = Pipe()
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    try process.run()
    let bytes = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? bytes : Data()
}

if DesktopAgent.serveIfRequested(readFrame) { exit(0) }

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
        FileHandle.standardOutput.write(Data((DesktopBridge.handleJSON(line) + "\n").utf8))
    }
}
