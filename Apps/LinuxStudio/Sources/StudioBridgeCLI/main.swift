import BlitzRecorderDomain
import BlitzRecorderEngine
import Foundation
import DesktopBridge

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--finalize" {
    let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    func exists(_ file: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(file).path)
    }
    guard exists(TakeFolderLayout.screenName), !exists(TakeFolderLayout.projectName),
          !exists(TakeFolderLayout.takeManifestName) else { exit(1) }
    let project = PortableProject.screenAndAudio(
        hasMicrophone: exists(TakeFolderLayout.microphoneName),
        hasSystemAudio: exists(TakeFolderLayout.systemAudioName),
        hasCamera: exists(TakeFolderLayout.cameraName)
    )
    try TakeJSON.write(TakeManifest(), to: directory.appendingPathComponent(TakeFolderLayout.takeManifestName))
    try TakeJSON.write(project, to: directory.appendingPathComponent(TakeFolderLayout.projectName))
} else {
    while let line = readLine() {
        FileHandle.standardOutput.write(Data((DesktopBridge.handleJSON(line) + "\n").utf8))
    }
}
