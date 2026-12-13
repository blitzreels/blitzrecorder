import Foundation

struct DesktopTransition {
    let curve: String
    let duration: Double

    init?(_ value: Any?) throws {
        guard let value else { return nil }
        guard let info = value as? Fields,
              let seconds = info["duration"] as? Double, (0...60).contains(seconds),
              let kind = info["curve"] as? String, ["linear", "quick", "easeInOut", "glide"].contains(kind) else {
            throw DesktopError.invalid("Unsupported scene transition.")
        }
        guard seconds > 0 else { return nil }
        duration = seconds
        curve = kind
    }

    func progress(_ elapsed: Double) -> Double {
        let t = min(1, max(0, elapsed / duration))
        switch curve {
        case "easeInOut": return t * t * (3 - 2 * t)
        case "quick": return t * t * (6 - 8 * t + 3 * t * t)
        case "glide": return t * t * t * (10 + t * (6 * t - 15))
        default: return t
        }
    }

    private static let channels = ["screen", "camera", "secondCamera"]
    private static let geometry = ["X", "Y", "W", "H", "CornerRadius", "Opacity"]
    private static let attributes = geometry + ["Enabled", "UV", "ShadowEnabled"]
    private static let keys = channels.flatMap { channel in attributes.map { channel + $0 } } +
        ["backgroundStyle", "backgroundImage", "backgroundBlur", "cameraShape", "cameraHeadroom", "cameraAngle", "secondCameraAngle", "cameraLook", "secondCameraLook", "layerOrder"]

    private static func properties(_ style: Fields) -> Fields {
        var result: Fields = [:]
        for key in keys { result[key] = style[key] }
        return result
    }

    func plan(from source: Fields, to target: Fields) -> Fields {
        var start = Self.properties(source)
        var end = Self.properties(target)
        let before = source["layerOrder"] as? [String] ?? []
        let after = target["layerOrder"] as? [String] ?? []
        let leavingFront = before.last.map { !after.contains($0) } ?? false
        let order = leavingFront ? before + after.filter { !before.contains($0) }
                                 : after + before.filter { !after.contains($0) }
        start["layerOrder"] = order
        end["layerOrder"] = order
        for key in Self.channels where before.contains(key) != after.contains(key) {
            let entering = after.contains(key)
            var hidden = entering ? start : end
            let visible = entering ? end : start
            let anchorVisible = (entering ? before : after).contains("camera")
            let anchor = key == "secondCamera" && anchorVisible ? "camera" : key
            for suffix in Self.attributes {
                let copyFrame = key != anchor && ["X", "Y", "W", "H", "CornerRadius", "UV"].contains(suffix)
                hidden[key + suffix] = copyFrame ? hidden[anchor + suffix] : visible[key + suffix]
            }
            if key != "screen" { hidden[key + "Look"] = visible[key + "Look"] }
            if key == "secondCamera" { hidden["secondCameraAngle"] = visible["secondCameraAngle"] }
            if key == anchor {
                if key == "camera" {
                    hidden["cameraAngle"] = visible["cameraAngle"]
                    hidden["cameraShape"] = visible["cameraShape"]
                    hidden["cameraHeadroom"] = visible["cameraHeadroom"]
                }
                hidden[key + "Opacity"] = 0.0
            }
            if entering { start = hidden } else { end = hidden }
        }
        if (start["cameraShape"] as? Int ?? 0) != (end["cameraShape"] as? Int ?? 0) {
            start["cameraShape"] = 0
            end["cameraShape"] = 0
        }
        return ["duration": duration, "curve": curve, "from": start, "to": end]
    }

    static func style(at time: Double, in segment: Fields) throws -> Fields {
        let target = segment["style"] as? Fields ?? [:]
        guard let plan = segment["transition"] as? Fields, let transition = try DesktopTransition(plan),
              let start = plan["from"] as? Fields, let end = plan["to"] as? Fields else { return target }
        let weight = transition.progress(time - (segment["time"] as? Double ?? 0))
        guard weight < 1 else { return target }
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * weight }
        var result = weight < 0.5 ? start : end
        for key in channels {
            for axis in geometry {
                if let a = start[key + axis] as? Double, let b = end[key + axis] as? Double {
                    result[key + axis] = mix(a, b)
                }
            }
            if let a = start[key + "UV"] as? [String: Double], let b = end[key + "UV"] as? [String: Double] {
                result[key + "UV"] = a.merging(b, uniquingKeysWith: mix)
            }
        }
        return result
    }
}
