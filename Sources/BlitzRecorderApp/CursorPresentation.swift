import AppKit
import CoreImage

enum CursorInk: String, Codable, CaseIterable, Sendable {
    case graphite, snow, mint

    var fill: CGColor {
        switch self {
        case .graphite: CGColor(gray: 0.06, alpha: 1)
        case .snow: CGColor(gray: 1, alpha: 1)
        case .mint: CGColor(red: 0.32, green: 1, blue: 0.76, alpha: 1)
        }
    }
}

enum CursorClickEffect: String, Codable, CaseIterable, Sendable {
    case ring, ripple, halo

    var detail: String {
        switch self {
        case .ring: "Mark the target with a fine ring."
        case .ripple: "Send two soft waves from the target."
        case .halo: "Light up the area around the click."
        }
    }
}

struct CursorPresentationStyle: Codable, Equatable, Sendable {
    var smoothed = true
    var scale = 1.5
    var emphasizesClicks = true
    var ink = CursorInk.graphite
    var effect = CursorClickEffect.ring

    static let standard = CursorPresentationStyle()
}

extension CursorPresentationStyle {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        smoothed = try values.decode(Bool.self, forKey: .smoothed)
        scale = try values.decode(Double.self, forKey: .scale)
        emphasizesClicks = try values.decode(Bool.self, forKey: .emphasizesClicks)
        ink = try values.decodeIfPresent(CursorInk.self, forKey: .ink) ?? .graphite
        effect = try values.decodeIfPresent(CursorClickEffect.self, forKey: .effect) ?? .ring
    }
}

struct CursorPresentationSample: Equatable, Sendable {
    let position: CGPoint
    let clickAge: Double
    let rotation: Double
    var clickPosition: CGPoint?
    var velocity: CGPoint = .zero
}

private extension RecordingCursorSample {
    func connects(to other: Self) -> Bool {
        isOnScreen && other.isOnScreen && rendered && other.rendered && segment == other.segment
            && abs(time - other.time) < 0.15 && time != other.time
    }
}

struct CursorPresentationTrack: Sendable {
    private let samples: [RecordingCursorSample]
    private let positions: [CGPoint]
    let interactions: CameraInteractionTrack
    private let latestClicks: [Int?]
    private let trimOffset: Double
    let isEmpty: Bool

    struct Request {
        let track: RecordingCursorTrack
        let trimOffset: Double
    }

    static let empty = CursorPresentationTrack(.init(track: .init(version: 2, samples: []), trimOffset: 0))

    init(_ request: Request) {
        trimOffset = request.trimOffset
        let ordered = request.track.samples.filter {
            $0.time.isFinite && $0.x.isFinite && $0.y.isFinite
        }.sorted { $0.time < $1.time }
        interactions = CameraInteractionTrack(.init(samples: ordered, trimOffset: request.trimOffset))
        let samples = request.track.version == 2 ? ordered : []
        var smoothed: [CGPoint] = []
        var clicks: [Int?] = []
        var lastClick: Int?
        smoothed.reserveCapacity(samples.count)
        clicks.reserveCapacity(samples.count)
        for index in samples.indices {
            if index.isMultiple(of: 1_024), Task.isCancelled {
                self.samples = []
                positions = []
                latestClicks = []
                isEmpty = true
                return
            }
            let sample = samples[index]
            if index > 0, !sample.connects(to: samples[index - 1]) { lastClick = nil }
            if !sample.isOnScreen || !sample.rendered { lastClick = nil }
            else if sample.clicked { lastClick = index }
            clicks.append(lastClick)
            let position = CGPoint(x: sample.x, y: sample.y)
            guard sample.isOnScreen, sample.rendered, !sample.clicked else {
                smoothed.append(position)
                continue
            }
            var weighted = position
            var total = 1.0
            var pin: RecordingCursorSample?
            for direction in [-1, 1] {
                var previous = sample
                for step in 1...8 {
                    let i = index + direction * step
                    guard samples.indices.contains(i) else { break }
                    let neighbor = samples[i]
                    let delta = abs(neighbor.time - sample.time)
                    guard delta < 0.115, previous.connects(to: neighbor) else { break }
                    let weight = exp(-0.5 * pow(delta / 0.039, 2))
                    weighted.x += neighbor.x * weight
                    weighted.y += neighbor.y * weight
                    total += weight
                    if neighbor.clicked {
                        if delta < abs((pin?.time ?? .infinity) - sample.time) { pin = neighbor }
                        break
                    }
                    previous = neighbor
                }
            }
            var point = CGPoint(x: weighted.x / total, y: weighted.y / total)
            if let pin {
                let strength = 1 - ScreenZoomEasing.easeInOut.progress(abs(pin.time - sample.time) / 0.092)
                point.x += (pin.x - point.x) * strength
                point.y += (pin.y - point.y) * strength
            }
            smoothed.append(point)
        }
        self.samples = samples
        isEmpty = !samples.contains(where: \.rendered)
        positions = smoothed
        latestClicks = clicks
    }

    struct LoadRequest: Sendable {
        let directory: URL
        let trimOffset: Double
    }

    static func load(_ request: LoadRequest) -> Self {
        let url = request.directory.appendingPathComponent("cursor-track.json")
        guard !Task.isCancelled, let data = try? Data(contentsOf: url),
              let track = try? JSONDecoder().decode(RecordingCursorTrack.self, from: data),
              !Task.isCancelled else { return .empty }
        return Self(.init(track: track, trimOffset: request.trimOffset))
    }

    struct SampleRequest {
        let time: Double
        let style: CursorPresentationStyle
        var timeMap: TimelineTimeMap?
    }

    private func tangent(at i: Int) -> CGPoint {
        guard i > 0, i + 1 < samples.count, !samples[i].clicked,
              samples[i].connects(to: samples[i - 1]), samples[i].connects(to: samples[i + 1]) else { return .zero }
        func speed(_ axis: KeyPath<CGPoint, CGFloat>) -> CGFloat {
            let left = (positions[i][keyPath: axis] - positions[i-1][keyPath: axis]) / (samples[i].time - samples[i-1].time)
            let right = (positions[i+1][keyPath: axis] - positions[i][keyPath: axis]) / (samples[i+1].time - samples[i].time)
            return left * right > 0 ? 2 * left * right / (left + right) : 0
        }
        return CGPoint(x: speed(\.x), y: speed(\.y))
    }

    func sample(_ request: SampleRequest) -> CursorPresentationSample? {
        let time = request.time + trimOffset
        guard time.isFinite, let first = samples.first, let last = samples.last,
              time >= first.time, time <= last.time + 0.15 else { return nil }
        var lower = 0
        var upper = samples.count
        while lower + 1 < upper {
            let middle = (lower + upper) / 2
            if samples[middle].time <= time { lower = middle } else { upper = middle }
        }
        let from = samples[lower]
        guard from.isOnScreen, from.rendered, time - from.time < 0.15 else { return nil }
        let next = min(lower + 1, samples.count - 1)
        let to = samples[next]
        let span = to.time - from.time
        let range = request.timeMap?.motionRange(at: request.time)
        let start = (range?.takeStart.seconds ?? 0) + trimOffset
        let end = (range?.takeEnd.seconds ?? .infinity) + trimOffset
        guard from.time >= start, request.timeMap == nil || range != nil else { return nil }
        let continuous = from.connects(to: to) && span > 0 && to.time < end
        let t = continuous ? min(1, max(0, (time - from.time) / span)) : 0
        var position = CGPoint(x: from.x, y: from.y)
        var velocity = CGPoint.zero
        let edge = min(start > 0 ? time - start : .infinity, end - time)
        if request.style.smoothed {
            position = positions[lower]
            if continuous {
                let incoming = tangent(at: lower)
                let outgoing = tangent(at: next)
                let d = CGPoint(x: positions[next].x - position.x, y: positions[next].y - position.y)
                let a = t * (1 - t) * (1 - t)
                let b = t * t * (t - 1)
                let eased = t * t * (3 - 2 * t)
                let rate = 6 * t * (1 - t) / span
                let da = (1 - t) * (1 - 3 * t)
                let db = t * (3 * t - 2)
                position.x += d.x * eased + span * (a * incoming.x + b * outgoing.x)
                position.y += d.y * eased + span * (a * incoming.y + b * outgoing.y)
                velocity = CGPoint(x: d.x * rate + da * incoming.x + db * outgoing.x,
                                   y: d.y * rate + da * incoming.y + db * outgoing.y)
            }
        } else {
            position.x += (to.x - from.x) * t
            position.y += (to.y - from.y) * t
        }
        if request.style.smoothed, edge < 0.23 {
            let blend = ScreenZoomEasing.easeInOut.progress((edge - 0.115) / 0.115)
            let raw = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
            position.x = raw.x + (position.x - raw.x) * blend
            position.y = raw.y + (position.y - raw.y) * blend
            velocity.x *= blend
            velocity.y *= blend
        }
        let click = latestClicks[lower].flatMap { samples[$0].time >= start ? samples[$0] : nil }
        return .init(position: position, clickAge: click.map { time - $0.time } ?? .infinity,
                     rotation: 0.115 * tanh(velocity.x * 0.68),
                     clickPosition: click.map { CGPoint(x: $0.x, y: $0.y) }, velocity: velocity)
    }
}

enum CursorPresentationRenderer {
    private static let images: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 256
        cache.totalCostLimit = 16 * 1_024 * 1_024
        return cache
    }()

    struct Request {
        let sample: CursorPresentationSample
        let style: CursorPresentationStyle
        let sourceFrame: CGRect
    }

    struct Sprite {
        let image: CGImage
        let frame: CGRect

        func lowerLeftFrame(in source: CGRect) -> CGRect {
            CGRect(x: source.minX + frame.minX, y: source.maxY - frame.maxY,
                   width: frame.width, height: frame.height)
        }
    }

    private static let rotationStep = 0.01
    private static let clickAgeStep = 1.0 / 120

    private struct Streak {
        let x: Int
        let y: Int

        init(_ request: Request) {
            let v = request.sample.velocity
            let extent = request.sourceFrame
            let scale = request.style.scale.isFinite ? min(3, max(0.75, request.style.scale)) : 1.5
            let dx = v.x * extent.width / max(1, extent.height)
            let speed = hypot(dx, v.y)
            guard request.style.smoothed, speed.isFinite, speed > 0.32 else {
                x = 0
                y = 0
                return
            }
            let length = min(14, (speed - 0.32) * 11 / scale)
            x = Int((length * dx / speed / 2).rounded()) * 2
            y = Int((length * v.y / speed / 2).rounded()) * 2
        }
    }

    private enum Artwork {
        case pointer(ink: CursorInk, rotation: Double, age: Double, streak: Streak)
        case click(effect: CursorClickEffect, progress: Double)

        var key: NSString {
            switch self {
            case let .pointer(ink, rotation, age, streak): "\(ink.rawValue)|\(rotation.bitPattern)|\(age.bitPattern)|\(streak.x),\(streak.y)" as NSString
            case let .click(effect, progress): "\(effect.rawValue)|\(progress.bitPattern)" as NSString
            }
        }
    }

    static func sprite(_ request: Request) -> Sprite? {
        let age = request.sample.clickAge
        let animatedAge = request.style.emphasizesClicks && age >= 0 && age < 0.36
            ? (age / clickAgeStep).rounded(.down) * clickAgeStep : -1
        let rotation = (request.sample.rotation / rotationStep).rounded() * rotationStep
        guard let image = image(.pointer(ink: request.style.ink, rotation: rotation, age: animatedAge, streak: Streak(request))) else { return nil }
        return .init(image: image, frame: frame(.init(request: request, position: request.sample.position)))
    }

    static func clickSprite(_ request: Request) -> Sprite? {
        let age = request.sample.clickAge
        let duration = request.style.effect == .ripple ? 0.55 : 0.4
        guard request.style.emphasizesClicks, age >= 0, age < duration else { return nil }
        let progress = (age / clickAgeStep).rounded(.down) * clickAgeStep / duration
        guard let image = image(.click(effect: request.style.effect, progress: progress)) else { return nil }
        let position = request.sample.clickPosition ?? request.sample.position
        return .init(image: image, frame: frame(.init(request: request, position: position)))
    }

    private struct Placement {
        let request: Request
        let position: CGPoint
    }

    private static func frame(_ placement: Placement) -> CGRect {
        let request = placement.request
        let scale = request.style.scale.isFinite ? min(3, max(0.75, request.style.scale)) : 1.5
        let size = request.sourceFrame.height * 0.065 * scale
        return CGRect(x: request.sourceFrame.minX + placement.position.x * request.sourceFrame.width - size / 2,
                      y: request.sourceFrame.minY + placement.position.y * request.sourceFrame.height - size / 2,
                      width: size, height: size)
    }

    private static func image(_ artwork: Artwork) -> CGImage? {
        let key = artwork.key
        if let cached = images.object(forKey: key) { return cached }
        let pixelSize = 256
        guard let context = CGContext(data: nil, width: pixelSize, height: pixelSize, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 128, y: 128)
        context.scaleBy(x: 2, y: -2)
        switch artwork {
        case let .click(effect, progress):
            drawClick(.init(context: context, effect: effect, progress: progress))
        case let .pointer(ink, rotation, age, streak):
            let bounce = pressScale(at: age)
            let steps = streak.x == 0 && streak.y == 0 ? 0 : 7
            for index in stride(from: steps, through: 0, by: -1) {
                context.saveGState()
                let fraction = CGFloat(index) / 7
                context.translateBy(x: -CGFloat(streak.x) * fraction, y: -CGFloat(streak.y) * fraction)
                context.rotate(by: rotation)
                context.scaleBy(x: bounce, y: bounce)
                if index > 0 { context.setAlpha(0.11 * (1 - 0.8 * fraction)) }
                drawPointer(.init(context: context, ink: ink, castsShadow: index == 0))
                context.restoreGState()
            }
        }
        guard let image = context.makeImage() else { return nil }
        images.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    static func pressScale(at age: Double) -> Double {
        guard age >= 0, age < 0.36 else { return 1 }
        if age < 0.075 { return 1 - 0.17 * ScreenZoomEasing.easeInOut.progress(age / 0.075) }
        if age < 0.19 { return 0.83 + 0.215 * ScreenZoomEasing.easeInOut.progress((age - 0.075) / 0.115) }
        return 1.045 - 0.045 * ScreenZoomEasing.easeInOut.progress((age - 0.19) / 0.17)
    }

    private struct Click {
        let context: CGContext
        let effect: CursorClickEffect
        let progress: CGFloat
    }

    private static func drawClick(_ click: Click) {
        let context = click.context
        let t = click.progress
        let mint = CGColor(red: 0.36, green: 0.96, blue: 0.79, alpha: 1)
        if click.effect == .halo {
            let radius = 30 + 28 * (1 - pow(1 - t, 3))
            let colors = [0.14, 0.52, 0].map { mint.copy(alpha: $0 * (1 - t)) ?? mint }
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: colors as CFArray, locations: [0, 0.55, 1]) {
                context.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0,
                                           endCenter: .zero, endRadius: radius, options: [])
            }
            return
        }
        for delay: CGFloat in click.effect == .ripple ? [0, 0.22] : [0] where t >= delay {
            let phase = (t - delay) / (1 - delay)
            let wave = 1 - pow(1 - phase, 2)
            let radius = click.effect == .ring ? 7 + wave * 37 : 7 + wave * (delay == 0 ? 48 : 34)
            let bounds = CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
            let opacity = (1 - phase * phase) * (delay == 0 ? 0.89 : 0.56)
            if delay == 0 {
                context.setFillColor(mint.copy(alpha: 0.17 * pow(1 - phase, 3)) ?? mint)
                context.fillEllipse(in: bounds)
            }
            context.setShadow(offset: .zero, blur: 5, color: CGColor(gray: 0, alpha: 0.48))
            context.setStrokeColor(mint.copy(alpha: opacity) ?? mint)
            context.setLineWidth(click.effect == .ring ? 1 + 2.5 * (1 - wave) : 1.5 + 3 * (1 - phase))
            context.strokeEllipse(in: bounds)
        }
    }

    private struct Pointer {
        let context: CGContext
        let ink: CursorInk
        let castsShadow: Bool
    }

    private static func drawPointer(_ pointer: Pointer) {
        let context = pointer.context
        let arrow = CGMutablePath()
        arrow.move(to: .zero)
        for point in [CGPoint(x: 0, y: 31), CGPoint(x: 8, y: 24), CGPoint(x: 14, y: 38),
                      CGPoint(x: 20, y: 35), CGPoint(x: 14, y: 22), CGPoint(x: 25, y: 22)] {
            arrow.addLine(to: point)
        }
        arrow.closeSubpath()
        if pointer.castsShadow {
            context.setShadow(offset: CGSize(width: 0, height: 2), blur: 3, color: CGColor(gray: 0, alpha: 0.4))
        }
        context.setFillColor(pointer.ink.fill)
        context.setStrokeColor(CGColor(gray: pointer.ink == .graphite ? 1 : 0.07, alpha: 1))
        context.setLineWidth(2.6)
        context.setLineJoin(.round)
        context.addPath(arrow)
        context.drawPath(using: .fillStroke)
    }

    struct CompositeRequest {
        let image: CIImage
        let sample: CursorPresentationSample
        let style: CursorPresentationStyle
    }

    static func composite(_ request: CompositeRequest) -> CIImage {
        let extent = request.image.extent
        let source = Request(sample: request.sample, style: request.style, sourceFrame: CGRect(origin: .zero, size: extent.size))
        var result = request.image
        for sprite in [clickSprite(source), sprite(source)].compactMap({ $0 }) {
            let destination = sprite.lowerLeftFrame(in: extent)
            let image = CIImage(cgImage: sprite.image).transformed(by: CGAffineTransform(
                scaleX: sprite.frame.width / CGFloat(sprite.image.width),
                y: sprite.frame.height / CGFloat(sprite.image.height)))
                .transformed(by: CGAffineTransform(translationX: destination.minX, y: destination.minY))
            result = image.composited(over: result)
        }
        return result.cropped(to: extent)
    }
}

struct CameraInteractionTrack: Sendable {
    struct Request {
        let samples: [RecordingCursorSample]
        let trimOffset: Double
    }

    struct Click: Sendable {
        let time: Double
        let position: CGPoint
    }

    private let clicks: [Click]
    private let movement: [Double]
    private let sourceChanges: [Double]

    init(_ request: Request) {
        var clicks: [Click] = []
        var movement: [Double] = []
        var sourceChanges: [Double] = []
        var anchor: RecordingCursorSample?
        var segment: Int?
        for (index, sample) in request.samples.enumerated() {
            if index.isMultiple(of: 1_024), Task.isCancelled { break }
            let time = sample.time - request.trimOffset
            if let segment, segment != sample.segment {
                sourceChanges.append(time)
                anchor = nil
            }
            segment = sample.segment
            guard time >= 0, sample.isOnScreen else { continue }
            if sample.clicked {
                clicks.append(.init(time: time, position: CGPoint(x: sample.x, y: sample.y)))
            }
            if sample.clicked || anchor.map({ sample.distance(to: $0) > 0.045 }) == true {
                if time - (movement.last ?? -.infinity) > 0.1 { movement.append(time) }
                anchor = sample
            } else if anchor == nil {
                anchor = sample
            }
        }
        self.clicks = clicks
        self.movement = movement
        self.sourceChanges = sourceChanges
    }

    struct Window {
        let time: Double
        let map: TimelineTimeMap
    }

    struct Activity {
        var clicks: ArraySlice<Click> = []
        var stillness = 0.0
    }

    func activity(_ window: Window) -> Activity {
        let t = window.time
        guard let range = window.map.motionRange(at: t) else {
            return Activity()
        }
        let change = sourceChanges.motionIndex { $0 > t }
        let start = max(range.takeStart.seconds, change == 0 ? 0 : sourceChanges[change - 1])
        let end = min(range.takeEnd.seconds, change == sourceChanges.count ? .infinity : sourceChanges[change])
        guard t >= start, t < end else { return Activity() }
        let lower = clicks.motionIndex { $0.time >= max(start, t - 2.15) }
        let upper = clicks.motionIndex { $0.time >= min(end, t + 0.66) }
        let next = movement.motionIndex { $0 > t }
        let previousTime = max(start, next == 0 ? start : movement[next - 1])
        let nextTime = min(end, next == movement.count ? end : movement[next])
        let stillness = ScreenZoomEasing.easeInOut.progress((t - previousTime - 1.15) / 0.85)
            * ScreenZoomEasing.easeInOut.progress((nextTime - t) / 0.64)
        return Activity(clicks: clicks[lower..<upper], stillness: stillness)
    }
}

private extension TimelineTimeMap {
    func motionRange(at time: Double) -> KeptRange? {
        let index = keptRanges.motionIndex { $0.takeEnd.seconds > time }
        guard keptRanges.indices.contains(index), keptRanges[index].takeStart.seconds <= time else { return nil }
        return keptRanges[index]
    }
}

private extension Array {
    func motionIndex(where matches: (Element) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let mid = (low + high) / 2
            if matches(self[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}

struct CameraSpeech: Equatable, Codable, Sendable {
    let start: Double
    var end: Double

    static func phrases(_ transcript: RecordingTranscript?) -> [Self] {
        guard let transcript else { return [] }
        var phrases: [Self] = []
        let ranges = transcript.silenceProtectedRanges.filter {
            $0.startTime.isFinite && $0.endTime.isFinite && $0.endTime > $0.startTime
        }
        for segment in ranges.sorted(by: { $0.startTime < $1.startTime }) {
            if let last = phrases.last, segment.startTime <= last.end + 0.85 {
                phrases[phrases.count - 1].end = max(last.end, segment.endTime)
            } else {
                phrases.append(.init(start: segment.startTime, end: segment.endTime))
            }
        }
        return phrases.filter { $0.end - $0.start > 1.6 }
    }
}

struct CameraMotionContext {
    let interactions: CameraInteractionTrack
    let timeMap: TimelineTimeMap
    let canvas: CGSize
    let screenAspect: CGFloat?
}

enum CameraZoomMotion {
    struct Request {
        let scene: RecordingScene
        let zoom: ScreenZoomSample
        let intensity: Double
        var direction: Direction?
    }

    struct Direction {
        let context: CameraMotionContext
        let edits: TimelineEdits
        let time: Double
    }

    static func scene(_ request: Request) -> RecordingScene {
        var scene = request.scene
        let frame = scene.sceneLayout.cameraFrame
        let screen = scene.sceneLayout.screenFrame.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard scene.enabledSources.contains(.screen), scene.enabledSources.contains(.camera),
              scene.sceneLayout.secondCameraFrame == nil, scene.pauseMessage == nil,
              scene.sceneLayout.layerOrder.last == .camera, screen.contains(frame),
              frame.width > 0, frame.height > 0, frame.width * frame.height < screen.width * screen.height * 0.5
        else { return scene }
        let fullAmount = ScreenZoomTrack.amount(forMagnification: request.intensity)
        let zoom = fullAmount > 0 ? min(1, max(0, request.zoom.amount / fullAmount)) : 0
        var emphasis = 0.0
        var dodge = 0.0
        var horizontalRisk = 0.0
        var verticalRisk = 0.0
        var detail = zoom
        let left = frame.midX < screen.midX
        let bottom = frame.midY < screen.midY
        let gapX = min(screen.width * 0.05, frame.minX - screen.minX, screen.maxX - frame.maxX)
        let gapY = min(screen.height * 0.05, frame.minY - screen.minY, screen.maxY - frame.maxY)
        let oppositeX = left ? screen.maxX - gapX - frame.width : screen.minX + gapX
        let oppositeY = bottom ? screen.maxY - gapY - frame.height : screen.minY + gapY
        if let direction = request.direction {
            let context = direction.context
            let time = direction.time
            let activity = context.interactions.activity(.init(time: time, map: context.timeMap))
            let speech = direction.edits.cameraSpeech
            let index = speech.motionIndex { $0.end > time }
            if index < speech.count {
                let phrase = speech[index]
                emphasis = activity.stillness * ScreenZoomEasing.easeInOut.progress((time - phrase.start) / 0.65)
                    * ScreenZoomEasing.easeInOut.progress((phrase.end - time) / 0.55)
            }
            if !activity.clicks.isEmpty {
                let geometry = SceneRenderGeometry(canvas: CGRect(origin: .zero, size: context.canvas), scene: scene, origin: .upperLeft)
                let margin = min(context.canvas.width, context.canvas.height) * 0.04
                func exclusionZone(_ origin: CGPoint) -> CGRect {
                    var candidate = scene
                    candidate.sceneLayout.cameraFrame.origin = origin
                    return SceneRenderGeometry(canvas: geometry.canvas, scene: candidate, origin: .upperLeft)
                        .targetRect(for: .camera).insetBy(dx: -margin, dy: -margin)
                }
                let protected = exclusionZone(frame.origin)
                let horizontal = exclusionZone(CGPoint(x: oppositeX, y: frame.minY))
                let vertical = exclusionZone(CGPoint(x: frame.minX, y: oppositeY))
                let aspect = context.screenAspect ?? scene.screenSourceGeometry.aspectRatio()
                for click in activity.clicks {
                    let age = time - click.time
                    let weight = ScreenZoomEasing.easeInOut.progress((age + 0.66) / 0.59)
                        * ScreenZoomEasing.easeInOut.progress((2.15 - age) / 0.81)
                    detail = max(detail, weight * 0.56)
                    let sample = direction.edits.zoom.sample(at: click.time)
                    let amount = direction.edits.zoom.isActive ? CGPoint(x: sample.amount, y: sample.amount) : scene.screenCropAmount
                    let position = direction.edits.zoom.isActive
                        ? SceneCanvasOrigin.upperLeft.cropPosition(sample.position) : scene.screenCropPosition
                    let source = geometry.sourceFrame(for: .screen, sourceAspectRatio: aspect,
                                                      sourceCropAmount: amount, sourceCropPosition: position)
                    let point = CGPoint(x: source.minX + click.position.x * source.width,
                                        y: source.minY + click.position.y * source.height)
                    if protected.contains(point) { dodge = max(dodge, weight) }
                    if horizontal.contains(point) { horizontalRisk = max(horizontalRisk, weight) }
                    if vertical.contains(point) { verticalRisk = max(verticalRisk, weight) }
                }
            }
        }
        guard detail > 0 || emphasis > 0 else { return scene }
        let scale = min(1 - 0.25 * detail + 0.22 * emphasis * (1 - detail),
                        screen.width / frame.width, screen.height / frame.height)
        let width = frame.width * scale
        let height = frame.height * scale
        let x = min(screen.maxX - width, max(screen.minX, frame.midX < screen.midX ? frame.minX : frame.maxX - width))
        let y = min(screen.maxY - height, max(screen.minY, frame.midY < screen.midY ? frame.minY : frame.maxY - height))
        let alternateX = oppositeX + (left ? frame.width - width : 0)
        let alternateY = oppositeY + (bottom ? frame.height - height : 0)
        let sideways = abs(oppositeX - frame.minX) / frame.width >= abs(oppositeY - frame.minY) / frame.height
        let moveX = sideways ? 1 - horizontalRisk * (1 - verticalRisk) : verticalRisk
        let moveY = sideways ? horizontalRisk : 1 - verticalRisk * (1 - horizontalRisk)
        scene.sceneLayout.cameraFrame = CGRect(
            x: x + (alternateX - x) * dodge * moveX,
            y: y + (alternateY - y) * dodge * moveY,
            width: width, height: height)
        return scene
    }
}
