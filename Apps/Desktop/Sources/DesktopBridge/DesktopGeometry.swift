import Foundation

enum DesktopGeometry {
    private struct Rect {
        var x = 0.0
        var y = 0.0
        var width = 1.0
        var height = 1.0

        var numbers: [String: Double] {
            ["x": x, "y": y, "width": width, "height": height]
        }

        func applying(_ zoom: Rect) -> Rect {
            Rect(x: x + zoom.x * width, y: y + zoom.y * height,
                 width: width * zoom.width, height: height * zoom.height)
        }

        static func crop(amount: Double, centerX: Double, centerY: Double) -> Rect {
            let removed = min(0.75, max(0, amount))
            let half = (1 - removed) * 0.5
            return Rect(x: min(removed, max(0, centerX - half)),
                        y: min(removed, max(0, centerY - half)),
                        width: 1 - removed, height: 1 - removed)
        }
    }

    struct ZoomSample {
        let amount: Double
        let x: Double
        let y: Double
        let easing: String
    }

    static func sample(keys: [Fields], time: Double) -> ZoomSample? {
        guard let first = keys.first, let last = keys.last else { return nil }
        let from = keys.last { ($0["time"] as? Double ?? 0) <= time } ?? first
        let to = keys.first { ($0["time"] as? Double ?? 0) > time } ?? last
        let start = from["time"] as? Double ?? 0
        let span = (to["time"] as? Double ?? start) - start
        let t = span <= 0.0001 ? 1 : min(1, max(0, (time - start) / span))
        let weight = to["easing"] as? String == "linear" ? t : t * t * (3 - 2 * t)
        func mix(_ a: Any?, _ b: Any?) -> Double {
            (a as? Double ?? 0) * (1 - weight) + (b as? Double ?? 0) * weight
        }
        let amount = mix(from["amount"], to["amount"])
        let a = from["position"] as? Fields
        let b = to["position"] as? Fields
        let easing = abs(time - start) < 0.00001 ? from["easing"] : to["easing"]
        return .init(amount: amount, x: mix(a?["x"], b?["x"]), y: mix(a?["y"], b?["y"]),
                     easing: easing as? String ?? "easeInOut")
    }

    static func layers(_ request: Fields) throws -> Fields {
        guard let time = request["time"] as? Double, time >= 0 else {
            throw DesktopError.invalid("Choose a frame in this recording.")
        }
        let base = try DesktopScene.resolve(request)
        let segments = base["segments"] as? [Fields] ?? []
        let section = segments.last { ($0["time"] as? Double ?? 0) <= time }
        let style = try section.map { try DesktopTransition.style(at: time, in: $0) } ?? base
        let events = base["zoomEvents"] as? [Fields] ?? []
        let keys = base["zoomKeyframes"] as? [Fields] ?? []
        var crop = Rect()
        var travel = 0.0
        if let event = events.last(where: { ($0["startTime"] as? Double ?? 0) <= time }),
           let start = event["startTime"] as? Double, let end = event["endTime"] as? Double, time < end,
           let peak = event["peakStart"] as? Double, let release = event["peakEnd"] as? Double,
           let x = event["centerX"] as? Double, let y = event["centerY"] as? Double,
           let scale = event["targetScale"] as? Double {
            let t = min(1, max(0, min((time - start) / max(0.001, peak - start), (end - time) / max(0.001, end - release))))
            let weight = t * t * (3 - 2 * t)
            crop = .crop(amount: (1 - 1 / max(1, scale)) * weight, centerX: 0.5 + (x - 0.5) * weight,
                         centerY: 0.5 + (y - 0.5) * weight)
            if base["smartCamera"] as? Bool == true, style["screenEnabled"] as? Bool == true,
               (style["screenW"] as? Double ?? 0) >= 0.7,
               let cameraX = style["cameraX"] as? Double, let width = style["cameraW"] as? Double,
               width < 0.5, (cameraX + width / 2 > 0.5) == (x >= 0.5) {
                travel = (1 - width - 2 * cameraX) * weight
            }
        } else if events.isEmpty {
            let scale = max(1, base["zoomScale"] as? Double ?? 1)
            crop = .crop(amount: 1 - 1 / scale, centerX: base["zoomCenterX"] as? Double ?? 0.5,
                         centerY: base["zoomCenterY"] as? Double ?? 0.5)
        }
        if let keyed = sample(keys: keys, time: time) {
            crop = .crop(amount: keyed.amount, centerX: 0.5 + keyed.x * keyed.amount * 0.5,
                         centerY: 0.5 + keyed.y * keyed.amount * 0.5)
        }
        var result: [Fields] = []
        for key in style["layerOrder"] as? [String] ?? [] {
            guard style[key + "Enabled"] as? Bool == true, (style[key + "Opacity"] as? Double ?? 1) > 0.001,
                  let x = style[key + "X"] as? Double, let y = style[key + "Y"] as? Double,
                  let w = style[key + "W"] as? Double, let h = style[key + "H"] as? Double, w > 0, h > 0,
                  let uv = style[key + "UV"] as? [String: Double] else { continue }
            let frame = Rect(x: x + (key == "camera" ? travel : 0), y: y, width: w, height: h)
            let source = Rect(x: uv["x"] ?? 0, y: uv["y"] ?? 0, width: uv["width"] ?? 1, height: uv["height"] ?? 1)
            result.append(["id": key, "source": key == "screen" ? "screen" : "camera",
                           "frame": frame.numbers, "uv": (key == "screen" ? source.applying(crop) : source).numbers,
                           "circle": key == "camera" && style["cameraShape"] as? Int == 1])
        }
        return ["layers": result]
    }
}
