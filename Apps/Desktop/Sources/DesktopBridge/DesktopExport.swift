import Foundation

struct DesktopExport {
    let width: Int
    let height: Int
    let fps: Int
    let preset: String
    let quality: String
    let format: String
    let audioQuality: String

    var audioBitrate: Int {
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
        self.duration = duration
        let container = settings["format"] as? String ?? "mp4"
        format = ["mov", "m4v"].contains(container) ? container : "mp4"
        let sound = settings["audioQuality"] as? String ?? "standard"
        audioQuality = ["high", "studio"].contains(sound) ? sound : "standard"
        let preset = settings["preset"] as? String ?? "custom"
        self.preset = ["fast", "balanced", "maximum"].contains(preset) ? preset : "custom"
        quality = settings["quality"] as? String == "web" ? "web" : "high"
        if let value = settings["videoBitrate"] as? Int, (2_000_000...80_000_000).contains(value) {
            configuredBitrate = value
        } else {
            configuredBitrate = nil
        }
        if let value = settings["targetMB"] as? Double, (0.1...100_000).contains(value) {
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
        if quality == "web" { return min(80_000_000, max(400_000, base * 5 / 8)) }
        return min(width * height <= 1440 * 2560 ? 20_000_000 : 80_000_000, base * 2)
    }

    var recipe: Fields {
        var data: Fields = ["preset": preset, "format": format, "resolution": resolution, "audioQuality": audioQuality,
                            "framesPerSecond": fps, "quality": quality, "playbackRate": 1.0]
        if let targetMB { data["targetFileSize"] = Int64(targetMB * 1_000_000) }
        return data
    }

    var summary: Fields {
        ["width": width, "height": height, "videoBitrate": bitrate, "resolution": resolution,
         "audioBitrate": audioBitrate, "outputFormat": format,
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
        record["audioBitrate"] = profile.audioBitrate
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
