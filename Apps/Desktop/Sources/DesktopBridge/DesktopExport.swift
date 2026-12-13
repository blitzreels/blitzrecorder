import BlitzRecorderDomain
import Foundation

struct DesktopExport {
    let width: Int
    let height: Int
    let fps: Int
    let preset: String
    let quality: String
    let format: String
    let audioQuality: String

    let playbackRate: Double

    static func profile(_ value: Any?) -> String {
        guard let candidate = value as? String, ["compact", "web", "maximum", "proRes"].contains(candidate)
        else { return "high" }
        return candidate
    }

    var codec: String {
        quality == "proRes" ? "prores" : quality == "compact" ? "hevc" : "h264"
    }

    var audioBitrate: Int {
        if quality == "proRes" { return 320_000 }
        if quality == "compact" { return 96_000 }
        switch audioQuality {
        case "studio": return 320_000
        case "high": return 256_000
        default: return 192_000
        }
    }
    let targetMB: Double?
    let configuredBitrate: Int?
    let duration: Double

    init(width: Int, height: Int, fps: Int, settings: Fields, duration: Double) {
        self.width = width
        self.height = height
        self.fps = fps
        let speed = settings["playbackRate"] as? Double ?? 1
        playbackRate = Double(TimelineTimeMap.clampedRateTenths(min(2, max(1, speed)))) / 10
        self.duration = duration / playbackRate
        quality = Self.profile(settings["quality"])
        let container = settings["format"] as? String ?? "mp4"
        format = quality == "proRes" ? "mov" : ["mov", "m4v"].contains(container) ? container : "mp4"
        let sound = settings["audioQuality"] as? String ?? "standard"
        audioQuality = ["high", "studio"].contains(sound) ? sound : "standard"
        let preset = settings["preset"] as? String ?? "custom"
        self.preset = ["fast", "balanced", "maximum"].contains(preset) ? preset : "custom"
        if let value = settings["videoBitrate"] as? Int, (2_000_000...80_000_000).contains(value) {
            configuredBitrate = value
        } else {
            configuredBitrate = nil
        }
        if quality != "proRes", let value = settings["targetMB"] as? Double, (0.1...100_000).contains(value) {
            targetMB = value
        } else {
            targetMB = nil
        }
    }

    var layout: String {
        if width == height { return "Square 1:1" }
        return width > height ? "YouTube 16:9" : "Shorts 9:16"
    }

    var resolution: String {
        let edge = min(width, height)
        return edge == 2160 ? "4K" : "\(edge)p"
    }

    var bitrate: Int {
        if quality == "proRes" {
            return Int((147_000_000 * Double(width) * Double(height) * Double(fps) / (1920 * 1080 * 30)).rounded())
        }
        if let targetMB, duration > 0 {
            let video = targetMB * 8_000_000 * 0.985 / duration - Double(audioBitrate)
            return Int(min(80_000_000, max(400_000, video)))
        }
        if let configuredBitrate { return configuredBitrate }
        let base: Int
        switch min(width, height) {
        case ...719:
            base = max(640_000, width * height * fps / 6)
        case ...720:
            base = fps > 30 ? 7_500_000 : 5_000_000
        case ...1080:
            base = fps > 30 ? 12_000_000 : 8_000_000
        case ...1440:
            base = fps > 30 ? 20_000_000 : 14_000_000
        default:
            base = fps > 30 ? 35_000_000 : 24_000_000
        }
        if quality == "compact" { return min(80_000_000, max(400_000, base * 5 / 16)) }
        if quality == "web" { return min(80_000_000, max(400_000, base * 5 / 8)) }
        return min(width * height <= 1440 * 2560 ? 20_000_000 : 80_000_000, base * 2)
    }

    static func estimates(_ request: Fields) throws -> Fields {
        guard let duration = request["duration"] as? Double, (0...31_536_000).contains(duration),
              let choices = request["choices"] as? [Fields], (1...12).contains(choices.count) else {
            throw DesktopError.invalid("Choose a recording to export.")
        }
        let audio = request["hasAudio"] as? Bool ?? true
        let profiles: [Fields] = try choices.map { choice in
            guard let width = choice["width"] as? Int, (2...8192).contains(width),
                  let height = choice["height"] as? Int, (2...8192).contains(height),
                  let fps = choice["fps"] as? Int, [24, 30, 60].contains(fps),
                  let settings = choice["settings"] as? Fields else {
                throw DesktopError.invalid("Choose a supported resolution and frame rate.")
            }
            let profile = DesktopExport(width: width, height: height, fps: fps, settings: settings, duration: duration)
            var summary = profile.summary
            let rate = profile.bitrate + (audio ? profile.audioBitrate : 0)
            summary["bytes"] = Int64(Double(rate) * profile.duration / 8)
            summary["duration"] = profile.duration
            return summary
        }
        return ["profiles": profiles]
    }

    var recipe: Fields {
        var data: Fields = ["preset": preset, "format": format, "resolution": resolution, "audioQuality": audioQuality,
                            "framesPerSecond": fps, "quality": quality, "playbackRate": playbackRate]
        if let targetMB { data["targetFileSize"] = Int64(targetMB * 1_000_000) }
        return data
    }

    var summary: Fields {
        ["width": width, "height": height, "videoBitrate": bitrate, "resolution": resolution,
         "audioBitrate": audioBitrate, "outputFormat": format, "videoCodec": codec, "playbackRate": playbackRate,
         "estimateMB": Double(bitrate + audioBitrate) * duration / 8_000_000]
    }
}

extension DesktopProject {
    func recordExport(_ request: Fields) throws -> Fields {
        let asset = try DesktopHosting.Export(request)
        guard let width = request["width"] as? Int, (2...8192).contains(width),
              let height = request["height"] as? Int, (2...8192).contains(height),
              let fps = request["framesPerSecond"] as? Int, [24, 30, 60].contains(fps),
              let duration = request["duration"] as? Double, duration > 0 else {
            throw DesktopError.invalid("Could not verify the exported video.")
        }
        let settings = request["settings"] as? Fields ?? [:]
        let profile = DesktopExport(width: width, height: height, fps: fps, settings: settings, duration: duration)
        guard profile.format == asset.url.pathExtension else {
            throw DesktopError.invalid("The video does not match the requested export format.")
        }
        var record = profile.recipe
        if let rendered = request["renderedRevision"] as? Int, rendered == revision {
            record["editRevision"] = rendered
        }
        record["audioBitrate"] = profile.audioBitrate
        record["videoCodec"] = profile.codec
        record["path"] = asset.url.path
        record["name"] = asset.url.lastPathComponent
        record["id"] = UUID().uuidString
        record["createdAt"] = ISO8601DateFormatter().string(from: asset.modified)
        record["fileSizeBytes"] = asset.bytes
        record["width"] = width
        record["height"] = height
        record["duration"] = duration
        record["layout"] = profile.layout
        record["videoBitrate"] = request["videoBitrate"] as? Int ?? profile.bitrate
        var root = state
        var records = root["exports"] as? [Fields] ?? []
        records.removeAll { $0["path"] as? String == asset.url.path }
        records.append(record)
        root["exports"] = records
        _ = try write(root)
        return record
    }
}
