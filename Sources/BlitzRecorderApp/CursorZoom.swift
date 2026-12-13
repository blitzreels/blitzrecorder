import AppKit
import ScreenCaptureKit

struct RecordingCursorSample: Codable, Sendable {
    let time: Double
    let x: Double
    let y: Double
    let clicked: Bool
    var visible: Bool = true
    var rendered: Bool = false
    var segment: Int = 0
}

extension RecordingCursorSample {
    var isOnScreen: Bool { visible && (0...1).contains(x) && (0...1).contains(y) }

    func distance(to other: Self) -> Double {
        hypot(x - other.x, y - other.y)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        time = try values.decode(Double.self, forKey: .time)
        x = try values.decode(Double.self, forKey: .x)
        y = try values.decode(Double.self, forKey: .y)
        clicked = try values.decode(Bool.self, forKey: .clicked)
        visible = try values.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        rendered = try values.decodeIfPresent(Bool.self, forKey: .rendered) ?? false
        segment = try values.decodeIfPresent(Int.self, forKey: .segment) ?? 0
    }
}

struct RecordingCursorTrack: Codable, Sendable {
    let version: Int
    let samples: [RecordingCursorSample]

    var supportsPresentation: Bool { version == 2 && samples.contains(where: \.rendered) }
}

enum CursorCapturePolicy {
    struct Request {
        let settings: RecordingSettings
        let filter: SCContentFilter?
    }

    static func rendersCursor(_ request: Request) -> Bool {
        guard request.settings.savesSourceFiles, request.settings.includeCursor else { return false }
        if let filter = request.filter {
            if #available(macOS 15.2, *) { return filter.style == .display }
            return false
        }
        return request.settings.screenSourceBinding == nil || request.settings.screenSourceBinding?.kind == .display
    }
}

@MainActor
final class RecordingCursorTracker {
    struct Configuration {
        let settings: RecordingSettings
        let filter: SCContentFilter?
    }
    private var configuration: Configuration?
    private var samples: [RecordingCursorSample] = []
    private var privacySignals: [RecordingPrivacySignal] = []
    private var chrome = ChromePrivacy()
    var chromeTrack: ChromePrivacy? { chrome.samples.contains { $0.height > 0 } ? chrome : nil }
    private var tick = 0
    private var timer: Timer?
    private var directory: URL?
    private var wasPressed = false
    private var segment = 0
    private var captureFrameProvider: (@MainActor () -> CGRect?)?
    /// A recorded window's position, asked of WindowServer ten times a second instead of on every sample.
    private var cachedWindowFrame: (checkedAt: CFTimeInterval, frame: CGRect?)?
    private var isScanningWindows = false
    private var generation = 0
    private static let windowFrameRefreshInterval: CFTimeInterval = 0.1
    private static let windowScanQueue = DispatchQueue(label: "blitzrecorder.privacy-window-scan", qos: .utility)

    struct StartRequest {
        let directory: URL
        let configuration: Configuration
        let captureFrame: @MainActor () -> CGRect?
        let time: @MainActor () -> Double?
    }
    func start(_ request: StartRequest) {
        stop()
        directory = request.directory
        configuration = request.configuration
        captureFrameProvider = request.captureFrame
        chrome = ChromePrivacy(options: request.configuration.settings.chromePrivacy)
        recordToolbar(at: 0)
        samples = []
        privacySignals = []
        tick = 0
        segment = 0
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let time = request.time() else { return }
                self.sample(time)
            }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
    }
    func update(_ configuration: Configuration) {
        self.configuration = configuration
        segment += 1
        cachedWindowFrame = nil
    }
    /// Stops sampling at once and writes the cursor and privacy files off the main thread: a long take holds
    /// hundreds of thousands of samples. Await the returned task before reading those files.
    @discardableResult
    func stop() -> Task<Void, Never> {
        timer?.invalidate()
        timer = nil
        generation += 1
        let directory = directory
        let samples = samples
        let privacySignals = privacySignals
        self.directory = nil
        self.samples = []
        self.privacySignals = []
        wasPressed = false
        captureFrameProvider = nil
        cachedWindowFrame = nil
        isScanningWindows = false
        guard let directory, !samples.isEmpty || !privacySignals.isEmpty else { return Task {} }
        return Task.detached(priority: .userInitiated) {
            Self.write(.init(directory: directory, samples: samples, privacySignals: privacySignals))
        }
    }

    private struct TrackFiles: Sendable {
        let directory: URL
        let samples: [RecordingCursorSample]
        let privacySignals: [RecordingPrivacySignal]
    }

    nonisolated private static func write(_ files: TrackFiles) {
        guard FileManager.default.fileExists(atPath: files.directory.path) else { return }
        if !files.samples.isEmpty {
            try? JSONEncoder().encode(RecordingCursorTrack(version: 2, samples: files.samples))
                .write(to: files.directory.appendingPathComponent("cursor-track.json"), options: .atomic)
        }
        if !files.privacySignals.isEmpty {
            try? JSONEncoder().encode(RecordingPrivacySignalTrack(version: 1, signals: files.privacySignals))
                .write(to: files.directory.appendingPathComponent(RecordingPrivacySignalTrack.fileName), options: .atomic)
        }
    }
    private func recordToolbar(at time: Double) {
        guard let config = configuration else { return }
        let settings = config.settings
        guard settings.enabledSources.contains(.screen), settings.screenSourceBinding?.isChromeWindow == true else {
            chrome.record(.init(time: time, height: 0, crop: ChromePrivacy.fullFrame))
            return
        }
        let size = cachedCaptureFrame(config)?.size ?? config.filter.map { SCShareableContent.info(for: $0).contentRect.size }
        let previous = chrome.samples.last
        if let size, size.width > 0, size.height > 0 {
            chrome.record(.init(time: time, height: size.height, crop: settings.screenCrop ?? ChromePrivacy.fullFrame,
                                width: size.width))
        } else {
            chrome.record(.init(time: time, height: previous.flatMap { $0.height > 0 ? $0.height : nil } ?? 480,
                                crop: settings.screenCrop ?? ChromePrivacy.fullFrame, width: previous?.width))
        }
    }

    private func sample(_ time: Double) {
        recordToolbar(at: time)
        let sourceFrame = captureFrameProvider?()
        guard let config = configuration, config.settings.enabledSources.contains(.screen),
              let frame = sourceFrame ?? cachedCaptureFrame(config), frame.width > 0, frame.height > 0,
              let location = CGEvent(source: nil)?.location else { return }
        let pressed = CGEventSource.buttonState(.combinedSessionState, button: .left)
        defer { wasPressed = pressed }
        let crop = sourceFrame == nil ? ScreenCaptureGeometry.effectiveCrop(for: config.settings)
            ?? CGRect(x: 0, y: 0, width: 1, height: 1) : CGRect(x: 0, y: 0, width: 1, height: 1)
        guard crop.width > 0, crop.height > 0 else { return }
        let x = ((location.x - frame.minX) / frame.width - crop.minX) / crop.width
        let y = ((location.y - frame.minY) / frame.height - crop.minY) / crop.height
        tick += 1
        if tick % 30 == 0 { recordSensitiveWindows(.init(time: time, frame: frame, crop: crop)) }
        let visible = frame.contains(location) && (0...1).contains(x) && (0...1).contains(y)
        samples.append(.init(time: time, x: x, y: y, clicked: visible && pressed && !wasPressed,
            visible: visible && config.settings.includeCursor,
            rendered: CursorCapturePolicy.rendersCursor(.init(settings: config.settings, filter: config.filter)),
            segment: segment))
    }
    private struct SignalRequest {
        let time: Double
        let frame: CGRect
        let crop: CGRect
    }

    /// Lists the windows on screen off the main thread; a scan still running skips the next one.
    private func recordSensitiveWindows(_ request: SignalRequest) {
        guard !isScanningWindows else { return }
        isScanningWindows = true
        let generation = generation
        Self.windowScanQueue.async { [weak self] in
            let windows = SensitiveWindowScanner.visibleWindows()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.isScanningWindows = false
                    self.appendSensitiveWindows(.init(request: request, windows: windows))
                }
            }
        }
    }

    private struct ScannedWindows {
        let request: SignalRequest
        let windows: [SensitiveWindowScanner.Window]
    }

    private func appendSensitiveWindows(_ scanned: ScannedWindows) {
        let request = scanned.request
        for window in scanned.windows {
            let normalized = CGRect(
                x: ((window.bounds.minX - request.frame.minX) / request.frame.width - request.crop.minX) / request.crop.width,
                y: ((window.bounds.minY - request.frame.minY) / request.frame.height - request.crop.minY) / request.crop.height,
                width: window.bounds.width / request.frame.width / request.crop.width,
                height: window.bounds.height / request.frame.height / request.crop.height
            ).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !normalized.isNull, normalized.width > 0.01, normalized.height > 0.01 else { continue }
            privacySignals.append(.init(time: request.time, kind: window.kind, app: window.app,
                                        windowID: window.windowID, frame: normalized))
        }
    }

    private func cachedCaptureFrame(_ config: Configuration) -> CGRect? {
        let now = CACurrentMediaTime()
        if let cached = cachedWindowFrame, now - cached.checkedAt < Self.windowFrameRefreshInterval {
            return cached.frame
        }
        let frame = captureFrame(config)
        cachedWindowFrame = (now, frame)
        return frame
    }

    private func captureFrame(_ config: Configuration) -> CGRect? {
        var windowID = config.settings.screenSourceBinding?.windowID
        if let filter = config.filter {
            if #available(macOS 15.2, *) {
                if filter.style == .window { windowID = filter.includedWindows.first?.windowID }
                else if filter.style == .display { return filter.includedDisplays.first?.frame }
                else { return nil }
            } else if windowID == nil { return nil }
        }
        if let windowID {
            guard let entries = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]],
                  let bounds = entries.first?[kCGWindowBounds as String] as? [String: Any] else { return nil }
            return CGRect(dictionaryRepresentation: bounds as CFDictionary)
        }
        guard config.settings.screenSourceBinding?.kind != .application else { return nil }
        let displayID = config.settings.selectedDisplayID.flatMap(UInt32.init) ?? CGMainDisplayID()
        return CGDisplayBounds(displayID)
    }
}

enum CursorZoomPlanning {
    struct Request {
        let samples: [RecordingCursorSample]
        let duration: Double
        let trimOffset: Double
        let cuts: [TimelineCut]
        let magnification: Double
    }
    struct PositionRequest {
        let sample: RecordingCursorSample
        let amount: Double
    }

    static func position(_ request: PositionRequest) -> CGPoint {
        CGPoint(x: min(1, max(-1, (request.sample.x - 0.5) * 2 / max(0.01, request.amount))),
                y: min(1, max(-1, (request.sample.y - 0.5) * 2 / max(0.01, request.amount))))
    }

    struct ManualZoomRequest {
        let track: ScreenZoomTrack
        let time: Double
        let duration: Double
        let magnification: Double
        let cursorSamples: [RecordingCursorSample]
        let trimOffset: Double
    }

    static let manualZoomLength = 3.0

    static func canAddZoom(_ request: ManualZoomRequest) -> Bool {
        let end = request.time + manualZoomLength
        guard request.time >= 0, end <= request.duration + 0.01 else { return false }
        if request.track.isActive, request.track.sample(at: request.time).amount > 0.01 { return false }
        return !request.track.keyframes.contains { $0.time > request.time - 0.2 && $0.time < end + 0.2 && $0.amount > 0.001 }
    }

    static func addingZoom(_ request: ManualZoomRequest) -> ScreenZoomTrack {
        let amount = ScreenZoomTrack.amount(forMagnification: request.magnification)
        let peak = request.time + 0.4
        let focus = request.cursorSamples
            .filter { $0.visible && $0.x.isFinite && $0.y.isFinite }
            .min { abs($0.time - request.trimOffset - peak) < abs($1.time - request.trimOffset - peak) }
        let position = focus.flatMap { abs($0.time - request.trimOffset - peak) < 2 ? $0 : nil }
            .map { Self.position(.init(sample: $0, amount: amount)) } ?? .zero
        var track = request.track
        let end = request.time + manualZoomLength
        track.keyframes += [
            .init(time: request.time, amount: 0, position: position),
            .init(time: peak, amount: amount, position: position),
            .init(time: end - 0.4, amount: amount, position: position),
            .init(time: end, amount: 0, position: position)
        ]
        track.keyframes.sort { $0.time < $1.time }
        track.isEnabled = true
        if request.track.isEmpty { track.intensity = request.magnification }
        return track
    }

    struct StrengthRequest {
        let track: ScreenZoomTrack
        let magnification: Double
    }

    static func changingStrength(_ request: StrengthRequest) -> ScreenZoomTrack {
        var track = request.track
        let amount = ScreenZoomTrack.amount(forMagnification: request.magnification)
        let previous = ScreenZoomTrack.amount(forMagnification: track.intensity)
        for index in track.keyframes.indices {
            let zoomed = track.keyframes[index].amount > 0.001
            let scale = (zoomed ? track.keyframes[index].amount : previous) / max(0.01, amount)
            let position = track.keyframes[index].position
            if zoomed { track.keyframes[index].amount = amount }
            track.keyframes[index].position = CGPoint(x: min(1, max(-1, position.x * scale)),
                                                      y: min(1, max(-1, position.y * scale)))
        }
        track.intensity = request.magnification
        return track
    }

    private struct Focus {
        let sample: RecordingCursorSample
        let time: Double
        let bounds: Range<Double>
    }

    private static func targets(_ request: Request) -> [Focus] {
        let map = TimelineTimeMap(takeDuration: TimelineTimeMap.time(request.duration), cuts: request.cuts)
        var samples = request.samples.filter { $0.time.isFinite }
        if !zip(samples, samples.dropFirst()).allSatisfy({ $0.time <= $1.time }) {
            samples.sort { $0.time < $1.time }
        }
        var result: [Focus] = []
        var kept = 0
        var start = 0
        while start < samples.count {
            var end = start + 1
            while end < samples.count && samples[end].segment == samples[start].segment { end += 1 }
            let sourceStart = start == 0 ? 0 : samples[start].time - request.trimOffset
            let sourceEnd = end == samples.count ? request.duration : samples[end].time - request.trimOffset
            for index in start..<end where samples[index].clicked {
                let click = samples[index]
                let time = click.time - request.trimOffset
                guard click.isOnScreen, time >= 0 else { continue }
                while kept < map.keptRanges.count && map.keptRanges[kept].takeEnd.seconds <= time { kept += 1 }
                guard kept < map.keptRanges.count else { return result }
                let range = map.keptRanges[kept]
                let lower = max(sourceStart, range.takeStart.seconds)
                let upper = min(sourceEnd, range.takeEnd.seconds)
                guard time >= lower, time < upper - 0.55 else { continue }
                if let previous = result.last, previous.bounds.lowerBound == lower,
                   time - previous.time < 0.34, click.distance(to: previous.sample) < 0.035 { continue }
                var steady = 0
                var observed = 0
                for following in samples[(index + 1)..<end] {
                    guard following.time - click.time <= 0.18, following.time - request.trimOffset < upper,
                          following.isOnScreen else { break }
                    guard following.time - click.time > 0.04 else { continue }
                    observed += 1
                    if following.distance(to: click) < 0.045 { steady += 1 }
                }
                if observed >= 3 && steady == 0 { continue }
                result.append(.init(sample: click, time: time, bounds: lower..<upper))
            }
            start = end
        }
        return result
    }

    static func plan(_ request: Request) -> ScreenZoomTrack {
        let amount = ScreenZoomTrack.amount(forMagnification: request.magnification)
        guard request.duration.isFinite, request.duration > 0, request.trimOffset.isFinite,
              request.magnification.isFinite, amount > 0 else { return .empty }
        let targets = targets(request)
        var rapid = Set<Int>()
        for index in targets.indices.dropFirst() {
            let previous = targets[index - 1]
            let target = targets[index]
            if target.bounds == previous.bounds, target.time - previous.time < 0.37,
               target.sample.distance(to: previous.sample) > (1 - amount) * 0.48 {
                rapid.insert(index - 1)
                rapid.insert(index)
            }
        }
        var keyframes: [ScreenZoomKeyframe] = []
        var index = 0
        while index < targets.count {
            let first = targets[index]
            index += 1
            guard !rapid.contains(index - 1) else { continue }
            let previousEnd = keyframes.last?.time ?? 0
            let settled = rapid.contains(index - 2) ? targets[index - 2].time + 0.35 : 0
            let start = max(first.bounds.lowerBound, first.time - 0.62, previousEnd, settled)
            guard first.time - start >= 0.22 else { continue }
            var focus = position(.init(sample: first.sample, amount: amount))
            var last = first
            let peak = first.time + 0.035
            keyframes.append(.init(time: start, amount: 0, position: focus))
            keyframes.append(.init(time: peak, amount: amount, position: focus))
            while index < targets.count {
                let next = targets[index]
                guard !rapid.contains(index), next.bounds == first.bounds, next.time - last.time <= 2.45,
                      next.time - first.time < 6.5 else { break }
                index += 1
                let center = CGPoint(x: 0.5 + focus.x * amount / 2, y: 0.5 + focus.y * amount / 2)
                let distance = max(abs(next.sample.x - center.x), abs(next.sample.y - center.y))
                let target = position(.init(sample: next.sample, amount: amount))
                if distance > (1 - amount) * 0.29, target != focus {
                    let depart = max(last.time + 0.13, next.time - 0.67)
                    guard next.time - depart >= 0.24 else { continue }
                    keyframes.append(.init(time: depart, amount: amount, position: focus))
                    keyframes.append(.init(time: next.time, amount: amount, position: target))
                    focus = target
                }
                last = next
            }
            let wide = rapid.contains(index) ? max(last.time + 0.45, targets[index].time) : .infinity
            let end = min(first.bounds.upperBound, last.time + 2.18, wide)
            let hold = max(last.time + 0.16, end - 0.72)
            keyframes.append(.init(time: hold, amount: amount, position: focus))
            keyframes.append(.init(time: end, amount: 0, position: focus))
            while index < targets.count && targets[index].bounds == first.bounds
                && targets[index].time < end + 1.05 { index += 1 }
        }
        guard !keyframes.isEmpty else { return .empty }
        return .init(keyframes: keyframes, generatedFromCursor: true, intensity: request.magnification)
    }
}
