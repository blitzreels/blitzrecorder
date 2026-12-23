import AppKit
import Carbon.HIToolbox
import CoreImage
import CoreText

struct LaunchEvent: Decodable {
    let deadline: Date
    let link: URL

    static let directory = URL.applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "BlitzRecorder")
        .appending(path: "Launch")

    static let active: LaunchEvent? = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: directory.appending(path: "launch.json")),
              let event = try? decoder.decode(Self.self, from: data),
              event.link.scheme == "https", event.link.host == "www.producthunt.com",
              event.deadline > Date() else { return nil }
        return event
    }()

    var listingKey: String { countKey + ".removed" }
    var isListed: Bool { !UserDefaults.standard.bool(forKey: listingKey) }
    var countKey: String { "launch.votes.\(Int(deadline.timeIntervalSince1970))" }

    func remaining(at date: Date) -> String {
        let seconds = max(0, Int(ceil(deadline.timeIntervalSince(date))))
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}

final class LaunchCard: @unchecked Sendable {
    static let shared = LaunchCard(LaunchEvent.active)
    static let limit = 99999
    static let countChanged = Notification.Name("LaunchCountChanged")
    private let event: LaunchEvent?
    private let lock = NSLock()
    private var votes: Int?
    private var cached: (time: String, qr: Bool, image: CGImage, video: CIImage)?
    private let wordmark: CGImage?
    let platform: CGImage?
    private let qr: CGImage?

    init(_ event: LaunchEvent?) {
        self.event = event
        votes = event.flatMap { UserDefaults.standard.object(forKey: $0.countKey) as? Int }
        func asset(_ name: String) -> CGImage? {
            guard let source = CGImageSourceCreateWithURL(LaunchEvent.directory.appending(path: name) as CFURL, nil)
            else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        wordmark = asset("wordmark-dark.png")
        platform = asset("platform.png")
        if let event, let code = CIFilter(name: "CIQRCodeGenerator", parameters: [
            "inputMessage": Data(event.link.absoluteString.utf8), "inputCorrectionLevel": "M"
        ])?.outputImage {
            qr = CIContext().createCGImage(code, from: code.extent)
        } else {
            qr = nil
        }
    }

    var count: Int? { lock.withLock { votes } }

    @MainActor func setCount(_ value: Int) {
        guard let event, (0...Self.limit).contains(value) else { return }
        lock.withLock {
            votes = value
            cached = nil
        }
        UserDefaults.standard.set(value, forKey: event.countKey)
        NotificationCenter.default.post(name: Self.countChanged, object: self)
    }

    @MainActor func adjust(_ delta: Int) {
        guard let count else { return }
        setCount(count + delta)
    }

    func picture(_ overlay: LaunchOverlay) -> CGImage? {
        guard overlay.visible else { return nil }
        return lock.withLock {
            refresh(overlay.showsQR)
            return cached?.image
        }
    }

    struct Output {
        let buffer: CVPixelBuffer
        let overlay: LaunchOverlay
    }

    func overlays(_ request: Output) -> [CIImage] {
        guard request.overlay.visible else { return [] }
        let size = CGSize(width: CVPixelBufferGetWidth(request.buffer), height: CVPixelBufferGetHeight(request.buffer))
        return lock.withLock {
            refresh(request.overlay.showsQR)
            guard let image = cached?.video else { return [] }
            let frame = request.overlay.frame(in: size)
            return [image.transformed(by: CGAffineTransform(translationX: frame.minX, y: frame.minY)
                .scaledBy(x: frame.width / image.extent.width, y: frame.height / image.extent.height))]
        }
    }

    private func refresh(_ showQR: Bool) {
        guard let event else { return }
        let time = event.remaining(at: Date())
        guard cached?.time != time || cached?.qr != showQR,
              let image = draw(.init(time: time, showQR: showQR)) else { return }
        cached = (time, showQR, image, CIImage(cgImage: image))
    }

    private struct Artwork {
        let time: String
        let showQR: Bool
    }

    private struct Label {
        let value: String
        let center: CGPoint
        let size: CGFloat
        let weight: NSFont.Weight
        let color: CGColor
        var digits = false
        var tracking: CGFloat = 0
    }

    private func draw(_ artwork: Artwork) -> CGImage? {
        let time = artwork.time
        let showQR = artwork.showQR
        let width = showQR ? 860 : 650
        guard let context = CGContext(data: nil, width: width, height: 254, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        let white = CGColor(gray: 1, alpha: 1)
        let ink = CGColor(red: 0.045, green: 0.075, blue: 0.09, alpha: 1)
        let secondary = CGColor(red: 0.32, green: 0.35, blue: 0.39, alpha: 1)
        func label(_ item: Label) {
            let font = item.digits ? NSFont.monospacedDigitSystemFont(ofSize: item.size, weight: item.weight)
                : NSFont.systemFont(ofSize: item.size, weight: item.weight)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: item.value, attributes: [
                .font: font, .kern: item.tracking, NSAttributedString.Key(kCTForegroundColorAttributeName as String): item.color
            ]))
            let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            context.textPosition = CGPoint(x: item.center.x - bounds.midX, y: item.center.y - bounds.midY)
            CTLineDraw(line, context)
        }

        let ticket = CGMutablePath()
        let right = CGFloat(width - 22)
        ticket.move(to: CGPoint(x: 64, y: 27))
        if showQR { ticket.addArc(center: CGPoint(x: 629, y: 27), radius: 11,
                                  startAngle: .pi, endAngle: 0, clockwise: true) }
        ticket.addArc(center: CGPoint(x: right - 42, y: 69), radius: 42, startAngle: -.pi / 2, endAngle: 0, clockwise: false)
        ticket.addArc(center: CGPoint(x: right - 42, y: 191), radius: 42, startAngle: 0, endAngle: .pi / 2, clockwise: false)
        if showQR { ticket.addArc(center: CGPoint(x: 629, y: 233), radius: 11,
                                  startAngle: 0, endAngle: -.pi, clockwise: true) }
        ticket.addArc(center: CGPoint(x: 64, y: 191), radius: 42, startAngle: .pi / 2, endAngle: .pi, clockwise: false)
        ticket.addArc(center: CGPoint(x: 64, y: 69), radius: 42, startAngle: .pi, endAngle: .pi * 1.5, clockwise: false)
        ticket.closeSubpath()
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -5), blur: 16, color: CGColor(gray: 0, alpha: 0.30))
        context.setFillColor(white)
        context.addPath(ticket)
        context.fillPath()
        context.restoreGState()
        context.saveGState()
        context.addPath(CGPath(roundedRect: CGRect(x: 36, y: 41, width: 167, height: 178),
                               cornerWidth: 31, cornerHeight: 31, transform: nil))
        context.clip()
        let colors = [CGColor(red: 1, green: 0.48, blue: 0.26, alpha: 1),
                      CGColor(red: 1, green: 0.31, blue: 0.22, alpha: 1),
                      CGColor(red: 0.91, green: 0.18, blue: 0.11, alpha: 1)]
        if let gradient = CGGradient(colorsSpace: context.colorSpace, colors: colors as CFArray, locations: [0, 0.5, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 75, y: 219), end: CGPoint(x: 150, y: 41),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        context.restoreGState()
        context.setFillColor(white)
        context.setStrokeColor(white)
        context.setLineJoin(.round)
        context.setLineWidth(6)
        context.move(to: CGPoint(x: 101, y: 168))
        context.addLine(to: CGPoint(x: 119.5, y: 188))
        context.addLine(to: CGPoint(x: 138, y: 168))
        context.closePath()
        context.drawPath(using: .fillStroke)
        let number = votes.map(String.init) ?? "···"
        let size: CGFloat = [94, 94, 94, 74, 56, 45][min(number.count, 5)]
        label(.init(value: number, center: CGPoint(x: 119.5, y: 107), size: size, weight: .heavy,
                    color: white, digits: true, tracking: -size * 0.045))

        context.interpolationQuality = .high
        if let wordmark {
            context.draw(wordmark, in: CGRect(x: 232, y: 149, width: 187, height: 28))
        } else {
            label(.init(value: "BlitzReels", center: CGPoint(x: 332, y: 163), size: 37, weight: .bold, color: ink))
        }
        if let platform { context.draw(platform, in: CGRect(x: 435, y: 146, width: 34, height: 34)) }
        label(.init(value: "Product Hunt", center: CGPoint(x: 542, y: 163), size: 21, weight: .bold, color: ink))
        if time == "00:00:00" {
            label(.init(value: "Lancement terminé", center: CGPoint(x: 419, y: 94), size: 37, weight: .bold, color: ink))
        } else {
            label(.init(value: "Fin dans", center: CGPoint(x: 289, y: 94), size: 30, weight: .medium, color: secondary))
            label(.init(value: time, center: CGPoint(x: 478, y: 94), size: 58, weight: .bold,
                        color: ink, digits: true, tracking: -1.5))
        }
        if showQR, let qr {
            context.setLineDash(phase: 0, lengths: [5, 10])
            context.setLineCap(.round)
            context.setLineWidth(3)
            context.setStrokeColor(CGColor(gray: 0.8, alpha: 1))
            context.move(to: CGPoint(x: 629, y: 53))
            context.addLine(to: CGPoint(x: 629, y: 207))
            context.strokePath()
            let side = CGFloat(qr.width * (180 / qr.width))
            context.interpolationQuality = .none
            context.draw(qr, in: CGRect(x: 732 - side / 2, y: 130 - side / 2, width: side, height: side))
        }
        return context.makeImage()
    }

}

@MainActor
final class LaunchCardView: NSView {
    private static let up = GlobalHotKey(.init(keyCode: UInt32(kVK_UpArrow), modifiers: GlobalHotKey.controlOption))
    private static let down = GlobalHotKey(.init(keyCode: UInt32(kVK_DownArrow), modifiers: GlobalHotKey.controlOption))
    private static var monitor: Any?
    static var hasGlobalKeys: Bool { up.isRegistered && down.isRegistered }

    private static func setShortcuts(_ enabled: Bool) {
        up.unregister()
        down.unregister()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard enabled else { return }
        up.register { LaunchCard.shared.adjust(1) }
        down.register { LaunchCard.shared.adjust(-1) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard modifiers == [.control, .option],
                  event.keyCode == kVK_UpArrow || event.keyCode == kVK_DownArrow else { return event }
            if !event.isARepeat { LaunchCard.shared.adjust(event.keyCode == kVK_UpArrow ? 1 : -1) }
            return nil
        }
    }

    private var timer: Timer?
    private let badge = CALayer()
    private var picture: CGImage?

    struct Edit {
        let overlay: LaunchOverlay
        let commit: Bool
    }

    var onEdit: ((Edit) -> Void)?
    var onInspect: (() -> Void)?
    var overlay = LaunchOverlay() {
        didSet {
            guard oldValue != overlay else { return }
            active = overlay.visible && LaunchEvent.active != nil
            if active {
                badge.frame = overlay.frame(in: bounds.size)
                refresh()
            } else {
                drag = nil
            }
        }
    }
    private var drag: (origin: CGPoint, start: CGRect)?
    private var active = false {
        didSet {
            guard active != oldValue else { return }
            isHidden = !active
            timer?.invalidate()
            timer = nil
            Self.setShortcuts(active)
            guard active else { return }
            refresh()
            let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else {
                        Self.setShortcuts(false)
                        timer.invalidate()
                        return
                    }
                    self.refresh()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isHidden = true
        layer?.zPosition = 3
        layer?.addSublayer(badge)
        badge.actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull()]
    }

    required init?(coder: NSCoder) { nil }

    override var mouseDownCanMoveWindow: Bool { false }

    func containsBadge(_ point: CGPoint) -> Bool {
        active && badge.frame.contains(convert(point, from: superview))
    }

    override func mouseDown(with event: NSEvent) {
        drag = (convert(event.locationInWindow, from: nil), badge.frame)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let point = convert(event.locationInWindow, from: nil)
        let delta = CGSize(width: point.x - drag.origin.x, height: point.y - drag.origin.y)
        let moved = overlay.moved(.init(start: drag.start, delta: delta, canvas: bounds.size))
        onEdit?(.init(overlay: moved, commit: false))
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        self.drag = nil
        let point = convert(event.locationInWindow, from: nil)
        onEdit?(.init(overlay: overlay, commit: true))
        if hypot(point.x - drag.origin.x, point.y - drag.origin.y) < 3 { onInspect?() }
    }

    override func layout() {
        super.layout()
        badge.frame = overlay.frame(in: bounds.size)
    }

    private func refresh() {
        guard let image = LaunchCard.shared.picture(overlay), picture !== image else { return }
        picture = image
        badge.contents = image
    }
}
