import AppKit
import SwiftUI

/// Shows content over the whole display the host window is on. It opens at once, without moving to another Space,
/// and closes when the view that owns it goes away.
struct BlitzFullScreenCover<Content: View>: NSViewRepresentable {
    struct Configuration {
        @Binding var isPresented: Bool
        let title: String
        let content: Content
    }

    let configuration: Configuration

    func makeCoordinator() -> BlitzFullScreenPresenter { BlitzFullScreenPresenter() }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        let presenter = context.coordinator
        guard configuration.isPresented else {
            presenter.dismiss()
            return
        }
        let isPresented = configuration.$isPresented
        let request = BlitzFullScreenPresenter.Request(
            title: configuration.title,
            content: AnyView(configuration.content),
            onExit: { isPresented.wrappedValue = false }
        )
        guard !presenter.isPresenting else {
            presenter.update(request)
            return
        }
        DispatchQueue.main.async { [weak nsView] in
            guard isPresented.wrappedValue, let host = nsView?.window else { return }
            presenter.present(.init(request: request, host: host))
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: BlitzFullScreenPresenter) {
        coordinator.dismiss()
    }
}

@MainActor
final class BlitzFullScreenPresenter: NSObject, NSWindowDelegate {
    struct Request {
        let title: String
        let content: AnyView
        let onExit: () -> Void
    }

    struct Presentation {
        let request: Request
        let host: NSWindow
    }

    private final class CoverWindow: NSWindow {
        var onExit: (() -> Void)?

        override var canBecomeKey: Bool { true }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
        override func performClose(_ sender: Any?) { onExit?() }
        override func cancelOperation(_ sender: Any?) { onExit?() }
    }

    private static let fadeDuration = 0.16
    private var window: CoverWindow?
    private var content: NSHostingView<AnyView>?
    private weak var hostWindow: NSWindow?

    var isPresenting: Bool { window != nil }

    func present(_ presentation: Presentation) {
        let request = presentation.request
        guard window == nil, let screen = presentation.host.screen ?? NSScreen.main else { return }
        let window = CoverWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let content = NSHostingView(rootView: request.content)
        content.sizingOptions = []
        window.title = request.title
        window.contentView = content
        window.backgroundColor = .black
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.tabbingMode = .disallowed
        window.animationBehavior = .none
        window.collectionBehavior = [.fullScreenAuxiliary]
        window.onExit = request.onExit
        window.delegate = self
        window.setFrame(screen.frame, display: false)
        window.alphaValue = 0
        self.window = window
        self.content = content
        hostWindow = presentation.host
        NotificationCenter.default.addObserver(
            self, selector: #selector(fitScreen), name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        window.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { animation in
            animation.duration = Self.fadeDuration
            window.animator().alphaValue = 1
        }
    }

    func update(_ request: Request) {
        window?.onExit = request.onExit
        content?.rootView = request.content
    }

    func dismiss() {
        guard let window else { return }
        let returnsFocus = window.isKeyWindow || window.childWindows?.contains { $0.isKeyWindow } == true
        window.delegate = nil
        window.onExit = nil
        self.window = nil
        content = nil
        NotificationCenter.default.removeObserver(
            self, name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        if returnsFocus {
            hidesMenuBar(false)
            hostWindow?.makeKey()
        }
        NSAnimationContext.runAnimationGroup { animation in
            animation.duration = Self.fadeDuration
            window.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                window.orderOut(nil)
                window.contentView = nil
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        hidesMenuBar(true)
    }

    /// Another app coming forward leaves the video where it is, and so does a menu opened from it; another
    /// BlitzRecorder window would be stuck under it.
    func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, !window.isKeyWindow else { return }
            let key = NSApp.keyWindow
            if let key, key.parent === window { return }
            self.hidesMenuBar(false)
            if key != nil { window.onExit?() }
        }
    }

    @objc private func fitScreen() {
        guard let window, let screen = window.screen ?? hostWindow?.screen else { return }
        window.setFrame(screen.frame, display: true)
    }

    private func hidesMenuBar(_ hides: Bool) {
        guard !NSApp.presentationOptions.contains(.fullScreen) else { return }
        let options: NSApplication.PresentationOptions = [.autoHideMenuBar, .autoHideDock]
        if hides {
            NSApp.presentationOptions.formUnion(options)
        } else {
            NSApp.presentationOptions.subtract(options)
        }
    }
}
