import Foundation

/// Portable cursor sample matching macOS `cursor-track.json` schema (`RecordingCursorSample`).
public struct PortableCursorSample: Codable, Equatable, Sendable {
    public let time: Double
    public let x: Double
    public let y: Double
    public let clicked: Bool
    public var visible: Bool
    public var rendered: Bool
    public var segment: Int

    public init(
        time: Double,
        x: Double,
        y: Double,
        clicked: Bool,
        visible: Bool = true,
        rendered: Bool = false,
        segment: Int = 0
    ) {
        self.time = time
        self.x = x
        self.y = y
        self.clicked = clicked
        self.visible = visible
        self.rendered = rendered
        self.segment = segment
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        time = try c.decode(Double.self, forKey: .time)
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        clicked = try c.decode(Bool.self, forKey: .clicked)
        visible = try c.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        rendered = try c.decodeIfPresent(Bool.self, forKey: .rendered) ?? false
        segment = try c.decodeIfPresent(Int.self, forKey: .segment) ?? 0
    }
}

public struct PortableCursorTrack: Codable, Equatable, Sendable {
    public let version: Int
    public let samples: [PortableCursorSample]

    public init(version: Int = 2, samples: [PortableCursorSample]) {
        self.version = version
        self.samples = samples
    }
}

public struct PortableZoomState: Codable, Equatable, Sendable {
    public let scale: Double
    public let centerX: Double
    public let centerY: Double

    public static let identity = PortableZoomState(scale: 1.0, centerX: 0.5, centerY: 0.5)

    public init(scale: Double, centerX: Double, centerY: Double) {
        self.scale = scale
        self.centerX = centerX
        self.centerY = centerY
    }
}

public struct PortableZoomEvent: Codable, Equatable, Sendable {
    public let startTime: Double
    public let peakStart: Double
    public let peakEnd: Double
    public let endTime: Double
    public let targetScale: Double
    public let centerX: Double
    public let centerY: Double
}

/// Pure-Swift click-driven smooth zoom evaluator compatible with both Mac and Windows `cursor-track.json`.
public enum PortableCursorZoomEvaluator: Sendable {
    public static func buildEvents(
        from track: PortableCursorTrack,
        targetScale: Double = 1.65,
        easeDuration: Double = 0.40,
        holdDuration: Double = 1.40
    ) -> [PortableZoomEvent] {
        let clicks = track.samples.filter { $0.clicked && $0.time.isFinite }.sorted { $0.time < $1.time }
        guard !clicks.isEmpty else { return [] }
        let clampedScale = min(2.5, max(1.05, targetScale))
        var events: [PortableZoomEvent] = []
        for sample in clicks {
            let cx = min(0.95, max(0.05, sample.x))
            let cy = min(0.95, max(0.05, sample.y))
            if let last = events.last, sample.time <= last.endTime + 0.35 {
                // Extend active zoom window and smoothly shift focus toward the latest click.
                events[events.count - 1] = PortableZoomEvent(
                    startTime: last.startTime,
                    peakStart: last.peakStart,
                    peakEnd: max(last.peakEnd, sample.time + holdDuration),
                    endTime: max(last.endTime, sample.time + holdDuration + easeDuration),
                    targetScale: clampedScale,
                    centerX: (last.centerX + cx) * 0.5,
                    centerY: (last.centerY + cy) * 0.5
                )
            } else {
                let start = max(0, sample.time - easeDuration * 0.35)
                let peakStart = start + easeDuration
                let peakEnd = peakStart + holdDuration
                let end = peakEnd + easeDuration
                events.append(
                    PortableZoomEvent(
                        startTime: start,
                        peakStart: peakStart,
                        peakEnd: peakEnd,
                        endTime: end,
                        targetScale: clampedScale,
                        centerX: cx,
                        centerY: cy
                    )
                )
            }
        }
        return events
    }

    public static func evaluate(events: [PortableZoomEvent], at time: Double) -> PortableZoomState {
        for ev in events {
            if time < ev.startTime || time > ev.endTime { continue }
            let weight: Double
            if time < ev.peakStart {
                weight = smoothstep((time - ev.startTime) / max(0.001, ev.peakStart - ev.startTime))
            } else if time <= ev.peakEnd {
                weight = 1.0
            } else {
                weight = 1.0 - smoothstep((time - ev.peakEnd) / max(0.001, ev.endTime - ev.peakEnd))
            }
            let scale = 1.0 + (ev.targetScale - 1.0) * weight
            let cx = 0.5 + (ev.centerX - 0.5) * weight
            let cy = 0.5 + (ev.centerY - 0.5) * weight
            return PortableZoomState(scale: scale, centerX: cx, centerY: cy)
        }
        return .identity
    }

    private static func smoothstep(_ t: Double) -> Double {
        let x = min(1.0, max(0.0, t))
        return x * x * (3.0 - 2.0 * x)
    }
}

/// Pure-Swift camera color grade parameters matching Mac's `CameraColorGrade` JSON schema.
public struct PortableColorGrade: Codable, Equatable, Sendable {
    public var exposure: Double
    public var contrast: Double
    public var saturation: Double
    public var warmth: Double
    public var tint: Double

    public static let neutral = PortableColorGrade()

    public init(
        exposure: Double = 0,
        contrast: Double = 0,
        saturation: Double = 0,
        warmth: Double = 0,
        tint: Double = 0
    ) {
        self.exposure = exposure
        self.contrast = contrast
        self.saturation = saturation
        self.warmth = warmth
        self.tint = tint
    }
}
