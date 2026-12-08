import AppKit

/// The "Be right back" message on the studio canvas, drawn by `PauseCard` like the recorded frames.
@MainActor
final class PauseCardView: NSView {
    var message: String? {
        didSet {
            guard oldValue != message else { return }
            refresh()
        }
    }

    private var drawnSize = CGSize.zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.contentsGravity = .resize
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        if bounds.size != drawnSize { refresh() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize != drawnSize { refresh() }
    }

    private func refresh() {
        guard let message, bounds.width > 1, bounds.height > 1 else {
            isHidden = true
            layer?.contents = nil
            return
        }
        let scale = window?.backingScaleFactor ?? 2
        drawnSize = bounds.size
        layer?.contents = PauseCard.picture(.init(
            message: message,
            canvasSize: CGSize(width: bounds.width * scale, height: bounds.height * scale)
        ))
        isHidden = false
    }
}
