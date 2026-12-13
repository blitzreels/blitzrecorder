import BlitzRecorderEngine
import Foundation

extension DesktopProject {
    func previewSilence(_ request: Fields) throws -> Fields {
        guard let levels = request["rmsDb"] as? [Double], !levels.isEmpty,
              levels.count <= 1_728_000, levels.allSatisfy(\.isFinite),
              let duration = request["duration"] as? Double, duration > 0 else {
            throw DesktopError.invalid("Could not read the recording’s audio levels.")
        }
        let audio = Array(levels.prefix(Int(min(1_728_000, duration * 20).rounded(.down))))
        guard !audio.isEmpty else { return ["pauses": []] }
        let settings: SilenceRemovalSettings = try DesktopBridge.decode(request["settings"])
        if settings.automaticThreshold {
            let sorted = audio.sorted()
            guard sorted[sorted.count * 85 / 100] - sorted[sorted.count * 15 / 100] >= 6 else {
                return ["pauses": []]
            }
        }
        let transcript = try StudioBridge.openTake(at: directory).transcript
        let pauses = PortableSilenceDetector.detect(
            rmsDb: audio, frameDuration: 0.05, settings: settings,
            protectedRanges: transcript?.silenceProtectedRanges ?? []
        )
        return ["pauses": try DesktopBridge.object(pauses)]
    }
}
