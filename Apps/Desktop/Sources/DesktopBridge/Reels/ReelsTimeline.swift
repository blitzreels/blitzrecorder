import Foundation

struct ReelsTimeline {
    struct Slice {
        let start: Double
        let end: Double
        let output: Double

        func split(at times: [Double]) -> [Slice] {
            let points = [start] + Set(times).filter { $0 > start + 0.0001 && $0 < end - 0.0001 }.sorted() + [end]
            return zip(points, points.dropFirst()).map { .init(start: $0.0, end: $0.1, output: output + $0.0 - start) }
        }
    }

    let style: Fields
    let width: Int
    let height: Int
    let tracks: Set<String>
    let offsets: [String: Double]
    let trim: Double
    let ranges: [Slice]

    init(style: Fields, tracks: Set<String>, state: Fields, ranges: [Fields]) throws {
        guard let width = style["canvasWidth"] as? Int, (16...7680).contains(width),
              let height = style["canvasHeight"] as? Int, (16...7680).contains(height),
              !ranges.isEmpty, ranges.count <= 2000 else {
            throw DesktopError.invalid("Choose a smaller canvas or fewer clips to send an editable project.")
        }
        self.style = style
        self.width = width
        self.height = height
        self.tracks = tracks
        offsets = state["sourceTimelineOffsetSeconds"] as? [String: Double] ?? [:]
        trim = state["timelineTrimOffsetSeconds"] as? Double ?? 0
        var lastEnd = 0.0
        var cursor = 0.0
        self.ranges = try ranges.map { item in
            guard let start = item["takeStart"] as? Double, start >= lastEnd,
                  let end = item["takeEnd"] as? Double, end > start, end <= 864000 else {
                throw DesktopError.invalid("Check the recording’s cuts before sending.")
            }
            defer { lastEnd = end; cursor += end - start }
            return Slice(start: start, end: end, output: cursor)
        }
    }

    var canvas: Fields {
        ["width": width, "height": height, "fps": style["exportFps"] as? Int ?? 30,
         "aspect_ratio": width == height ? "1:1" : width > height ? "16:9" : "9:16"]
    }

    func sourceTime(role: String, time: Double) -> Double { time + trim - (offsets[role] ?? 0) }

    private func zoom(in part: Slice) throws -> [Fields] {
        let keys = style["zoomKeyframes"] as? [Fields] ?? []
        let events = style["zoomEvents"] as? [Fields] ?? []
        var times = keys.compactMap { $0["time"] as? Double }
        if keys.isEmpty {
            times = events.flatMap { event in
                ["startTime", "peakStart", "peakEnd", "endTime"].compactMap { event[$0] as? Double }
            }
        }
        if times.isEmpty && (style["zoomScale"] as? Double ?? 1) <= 1 { return [] }
        let points = Set(times.filter { $0 > part.start && $0 < part.end } + [part.start, part.end]).sorted()
        guard points.count <= 2000 else { throw DesktopError.invalid("This scene contains too many zoom points.") }
        return points.map { time in
            var scale = style["zoomScale"] as? Double ?? 1
            var x = 2 * (style["zoomCenterX"] as? Double ?? 0.5) - 1
            var y = 2 * (style["zoomCenterY"] as? Double ?? 0.5) - 1
            var easing = "easeInOut"
            if let value = DesktopGeometry.sample(keys: keys, time: time) {
                scale = 1 / max(0.125, 1 - value.amount)
                x = value.x
                y = value.y
                if ["linear", "easeIn", "easeOut", "easeInOut"].contains(value.easing) { easing = value.easing }
            } else if !events.isEmpty {
                scale = 1
                x = 0
                y = 0
                if let event = events.last(where: { ($0["startTime"] as? Double ?? 0) <= time }),
                   let start = event["startTime"] as? Double, let end = event["endTime"] as? Double, time < end,
                   let peak = event["peakStart"] as? Double, let release = event["peakEnd"] as? Double {
                    let t = min(1, max(0, min((time - start) / max(0.001, peak - start), (end - time) / max(0.001, end - release))))
                    let amount = 1 - 1 / max(1, event["targetScale"] as? Double ?? 1)
                    scale = 1 / max(0.125, 1 - amount * t * t * (3 - 2 * t))
                    x = (2 * (event["centerX"] as? Double ?? 0.5) - 1) / max(0.001, amount)
                    y = (2 * (event["centerY"] as? Double ?? 0.5) - 1) / max(0.001, amount)
                }
            }
            return ["time_offset_seconds": time - part.start, "scale": min(8, max(1, scale)),
                    "focus_x": min(1, max(-1, x)), "focus_y": min(1, max(-1, y)), "easing": easing]
        }
    }

    private func videoLayer(key: String, index: Int, scene: Fields, part: Slice) throws -> Fields? {
        guard scene[key + "Enabled"] as? Bool == true, (scene[key + "Opacity"] as? Double ?? 1) > 0.001,
              let x = scene[key + "X"] as? Double, let y = scene[key + "Y"] as? Double,
              let w = scene[key + "W"] as? Double, let h = scene[key + "H"] as? Double, w > 0, h > 0 else { return nil }
        let angle = scene[key + "Angle"] as? Int ?? (key == "secondCamera" ? 2 : 1)
        let role = key == "screen" ? key : CameraFeed.role(angle)
        guard tracks.contains(role) else { throw DesktopError.invalid("A visible source is missing. Relink it before sending.") }
        let start = max(0, sourceTime(role: role, time: part.start))
        let end = sourceTime(role: role, time: part.end)
        guard end > start else { return nil }
        let rect: Fields = ["x": x * Double(width), "y": y * Double(height),
                            "width": max(1, w * Double(width)), "height": max(1, h * Double(height))]
        let radius = min(4000, max(0, scene[key + "CornerRadius"] as? Double ?? 0))
        let circle = scene[key + "Shape"] as? Int == 1
        var layer: Fields = ["role": role, "source_start_seconds": start, "source_end_seconds": end,
                             "layer_index": index, "canvas_rect": rect, "fit_mode": "cover",
                             "mask_shape": circle ? "circle" : (radius > 0 ? "rounded" : "none"),
                             "mask_radius": radius, "volume": 0.0]
        if let uv = scene[key + "UV"] as? [String: Double] {
            let u = min(0.99999, max(0, uv["x"] ?? 0))
            let v = min(0.99999, max(0, uv["y"] ?? 0))
            layer["source_crop"] = ["x": u, "y": v, "width": min(1-u, max(0.00001, uv["width"] ?? 1)),
                                    "height": min(1-v, max(0.00001, uv["height"] ?? 1))]
        }
        if key == "screen" {
            let points = try zoom(in: part)
            if !points.isEmpty { layer["zoom_keyframes"] = points }
        }
        return layer
    }

    func video() throws -> [Fields] {
        let scenes = style["segments"] as? [Fields] ?? []
        let boundaries = scenes.compactMap { $0["time"] as? Double } + offsets.values.map { $0 - trim }
        var result: [Fields] = []
        for range in ranges {
            for part in range.split(at: boundaries) {
                let item = scenes.last { ($0["time"] as? Double ?? 0) <= part.start }
                let scene = item?["style"] as? Fields ?? style
                let order = (scene["layerOrder"] as? [String] ?? []).reversed()
                let layers = try order.enumerated().compactMap { try videoLayer(key: $0.element, index: $0.offset, scene: scene, part: part) }
                if layers.isEmpty { continue }
                result.append(["output_start_seconds": part.output, "output_duration_seconds": part.end - part.start, "layers": layers])
            }
        }
        guard !result.isEmpty, result.count <= 2000 else { throw DesktopError.invalid("Send a finished video for this set of scenes.") }
        return result
    }

    func audio() throws -> [Fields] {
        var result: [Fields] = []
        let regions = style["audioRegions"] as? [Fields] ?? []
        for role in ["microphone", "systemAudio"] where tracks.contains(role) {
            let volume = style[role + "Volume"] as? Double ?? 1
            guard volume > 0 else { continue }
            let name = role == "microphone" ? "Microphone" : "System Audio"
            let levels = regions.filter { $0["source"] as? String == name }
            let changes = levels.flatMap { row in ["start", "end"].compactMap { row[$0] as? Double } }
            for range in ranges {
                for part in range.split(at: changes) {
                    let region = levels.first { ($0["start"] as? Double ?? 0) <= part.start && ($0["end"] as? Double ?? 0) > part.start }
                    let level = volume * (region?["volume"] as? Double ?? 1)
                    let start = sourceTime(role: role, time: part.start)
                    let end = sourceTime(role: role, time: part.end)
                    guard end > max(0, start), level > 0 else { continue }
                    result.append(["role": role, "output_start_seconds": part.output + max(0, -start),
                                   "output_duration_seconds": end - max(0, start), "source_start_seconds": max(0, start),
                                   "source_end_seconds": end, "volume": min(2, level)])
                }
            }
        }
        guard result.count <= 4000 else { throw DesktopError.invalid("Send a finished video for this audio edit.") }
        return result
    }
}
