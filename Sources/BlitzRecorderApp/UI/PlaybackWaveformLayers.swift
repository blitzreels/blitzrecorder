import AppKit
import QuartzCore
import SwiftUI

/// The waveform and its playhead as layers: the bars are drawn once, and playback only moves the playhead, outside
/// SwiftUI, which would lay out the whole window again on every frame.
struct PlaybackWaveformLayers: NSViewRepresentable {
    struct Configuration {
        let samples: [Float]
        let time: Double
        /// The moving time while playing; nil while paused.
        let liveTime: (() -> Double)?
        let duration: Double
        let isActive: Bool
        let accent: NSColor
    }

    let configuration: Configuration

    func makeNSView(context: Context) -> LayerView { LayerView(configuration: configuration) }

    func updateNSView(_ nsView: LayerView, context: Context) { nsView.update(configuration) }

    static func dismantleNSView(_ nsView: LayerView, coordinator: ()) { nsView.stop() }

    final class LayerView: NSView {
        private static let barWidth: CGFloat = 2.5
        private static let barPitch: CGFloat = 4
        private static let trackHeight: CGFloat = 4
        private static let trackInset: CGFloat = 7

        private var configuration: Configuration
        private let ahead = CAShapeLayer()
        private let played = CAShapeLayer()
        private let playedMask = CALayer()
        private let playhead = CALayer()
        private var link: CADisplayLink?
        private var drawnSize = CGSize.zero

        init(configuration: Configuration) {
            self.configuration = configuration
            super.init(frame: .zero)
            wantsLayer = true
            playedMask.backgroundColor = CGColor(gray: 0, alpha: 1)
            playedMask.anchorPoint = .zero
            played.mask = playedMask
            for sublayer in [ahead, played, playhead] { layer?.addSublayer(sublayer) }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            guard bounds.size != drawnSize else { return }
            withoutAnimation { draw() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            matchScreenScale()
            synchronizeLink()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            matchScreenScale()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            withoutAnimation { paint() }
        }

        func update(_ next: Configuration) {
            let redraws = next.samples != configuration.samples
            configuration = next
            withoutAnimation {
                if redraws { draw() } else { paint(); movePlayhead() }
            }
            synchronizeLink()
        }

        func stop() {
            link?.invalidate()
            link = nil
        }

        private func matchScreenScale() {
            guard let scale = window?.backingScaleFactor else { return }
            withoutAnimation {
                for sublayer in [ahead, played, playedMask, playhead] { sublayer.contentsScale = scale }
            }
        }

        private func synchronizeLink() {
            guard window != nil, configuration.liveTime != nil else { return stop() }
            guard link == nil else { return }
            let link = displayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func tick() {
            withoutAnimation { movePlayhead() }
        }

        private func withoutAnimation(_ change: () -> Void) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            change()
            CATransaction.commit()
        }

        private func draw() {
            drawnSize = bounds.size
            let path = configuration.samples.isEmpty ? trackPath() : barsPath()
            for shape in [ahead, played] {
                shape.frame = bounds
                shape.path = path
            }
            paint()
            movePlayhead()
        }

        private func paint() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let resting = configuration.samples.isEmpty ? BlitzColors.strongFill : BlitzColors.tertiaryText
                ahead.fillColor = resting.nsColor.cgColor
                played.fillColor = configuration.accent.cgColor
                playhead.backgroundColor = BlitzColors.primaryText.nsColor.cgColor
            }
        }

        private func movePlayhead() {
            let time = configuration.liveTime?() ?? configuration.time
            let progress = configuration.duration > 0 ? min(1, max(0, time / configuration.duration)) : 0
            let size = bounds.size
            let x: CGFloat
            if configuration.samples.isEmpty {
                let diameter: CGFloat = configuration.isActive ? 14 : 12
                x = Self.trackInset + max(0, size.width - Self.trackInset * 2) * progress
                playhead.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
                playhead.cornerRadius = diameter / 2
                playhead.position = CGPoint(x: x, y: size.height / 2)
            } else {
                x = size.width * progress
                playhead.bounds = CGRect(x: 0, y: 0, width: 3, height: size.height)
                playhead.cornerRadius = 1.5
                playhead.position = CGPoint(x: min(max(x, 1.5), max(1.5, size.width - 1.5)), y: size.height / 2)
            }
            playedMask.bounds = CGRect(x: 0, y: 0, width: x, height: size.height)
        }

        private func trackPath() -> CGPath {
            let track = CGRect(x: 0, y: (bounds.height - Self.trackHeight) / 2, width: bounds.width, height: Self.trackHeight)
            return NSBezierPath(roundedRect: track, xRadius: Self.trackHeight / 2, yRadius: Self.trackHeight / 2).cgPath
        }

        private func barsPath() -> CGPath {
            let levels = PlaybackWaveformLevels.bars(.init(
                samples: configuration.samples, count: Int(bounds.width / Self.barPitch)
            ))
            let slot = bounds.width / CGFloat(max(1, levels.count))
            let path = CGMutablePath()
            for (index, level) in levels.enumerated() {
                let height = max(Self.barWidth, CGFloat(level) * bounds.height)
                let bar = CGRect(
                    x: (CGFloat(index) + 0.5) * slot - Self.barWidth / 2, y: (bounds.height - height) / 2,
                    width: Self.barWidth, height: height
                )
                path.addRoundedRect(in: bar, cornerWidth: Self.barWidth / 2, cornerHeight: Self.barWidth / 2)
            }
            return path
        }
    }
}

enum PlaybackWaveformLevels {
    struct Request {
        let samples: [Float]
        let count: Int
    }

    /// One level per bar, from 0 to 1, scaled so loud speech fills the height and one bang does not flatten the rest.
    static func bars(_ request: Request) -> [Float] {
        let samples = request.samples
        let count = min(request.count, samples.count)
        guard count > 0 else { return [] }
        let averages = (0..<count).map { bar in
            let start = bar * samples.count / count
            let end = max(start + 1, (bar + 1) * samples.count / count)
            return samples[start..<end].reduce(0) { $0 + max(0, $1) } / Float(end - start)
        }
        let loud = averages.sorted()[(count - 1) * 95 / 100]
        guard loud > 0 else { return averages.map { min(1, $0) } }
        return averages.map { min(1, $0 / loud) }
    }
}
