import AppKit
import SwiftUI

/// The recording alone on a black screen. The controls fade away while it plays and come back when the mouse moves.
struct ProjectLibraryFullScreenPlayer: View {
    struct Configuration {
        let controller: EditorPlaybackController
        let waveformSamples: [Float]
        let onExit: () -> Void
    }

    let configuration: Configuration
    @State private var chrome = PlaybackChromeVisibility()
    private static let arrowSkipSeconds = 5.0

    private var controller: EditorPlaybackController { configuration.controller }

    var body: some View {
        ZStack {
            Color.black
            ProjectLibraryVideo(configuration: .init(controller: controller, onReadyForDisplay: { _ in }))
                .aspectRatio(controller.renderSize, contentMode: .fit)
                .clipped()
                .allowsHitTesting(false)
            ProjectLibraryVideoClickArea(configuration: .init(
                controller: controller, onToggleFullScreen: configuration.onExit
            ))
        }
        .overlay(alignment: .bottom) {
            if chrome.isVisible {
                ProjectLibraryFloatingTransport(configuration: .init(
                    controller: controller,
                    waveformSamples: configuration.waveformSamples,
                    isFullScreen: true,
                    onToggleFullScreen: configuration.onExit
                ))
                .frame(maxWidth: 920)
                .onHover { chrome.isPointerOnControls = $0 }
                .padding(.horizontal, 24)
                .padding(.bottom, 28)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: chrome.isVisible)
        .ignoresSafeArea()
        .background(EditorKeyboardShortcutView(onKeyDown: handleKey).frame(width: 0, height: 0).accessibilityHidden(true))
        .onContinuousHover { _ in chrome.show(isPlaying: controller.isPlaying) }
        .onChange(of: controller.isPlaying, initial: true) { _, isPlaying in chrome.show(isPlaying: isPlaying) }
        .onChange(of: controller.playbackRate) { chrome.show(isPlaying: controller.isPlaying) }
        .onDisappear { chrome.stop() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Full screen playback")
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let characters = event.charactersIgnoringModifiers ?? ""
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers == [.command, .shift], characters.lowercased() == "f" {
            configuration.onExit()
            return true
        }
        guard let command = EditorKeyboardCommand.resolve(.init(
            keyCode: event.keyCode, characters: characters, modifiers: event.modifierFlags
        )) else { return false }
        switch command {
        case .clearSelection, .fit: configuration.onExit()
        case .togglePlayback: controller.togglePlayback()
        case .pause: controller.pauseForEditing()
        case .playForward: controller.playForwardOrIncreaseRate()
        case .seek(let seconds): skip(seconds)
        case .step(let direction): skip(Double(direction) * Self.arrowSkipSeconds)
        case .goToStart: controller.seekFromNowPlaying(to: 0)
        case .goToEnd: controller.seekFromNowPlaying(to: controller.outputDuration)
        default: break
        }
        return true
    }

    private func skip(_ seconds: Double) {
        let time = controller.displayOutputTime() + seconds
        controller.seekFromNowPlaying(to: min(max(0, time), controller.outputDuration))
        chrome.show(isPlaying: controller.isPlaying)
    }
}

@MainActor
@Observable
final class PlaybackChromeVisibility {
    private(set) var isVisible = true
    @ObservationIgnored var isPointerOnControls = false
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    func show(isPlaying: Bool) {
        stop()
        if !isVisible { isVisible = true }
        guard isPlaying else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            let isMenuOpen = NSApp.keyWindow?.parent != nil
            guard !Task.isCancelled, let self, !self.isPointerOnControls, !isMenuOpen else { return }
            self.isVisible = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    func stop() {
        hideTask?.cancel()
        hideTask = nil
    }
}

/// Click plays or pauses at once, double-click enters or leaves full screen and leaves playback as it was.
struct ProjectLibraryVideoClickArea: NSViewRepresentable {
    struct Configuration {
        let controller: EditorPlaybackController
        let onToggleFullScreen: () -> Void
    }

    let configuration: Configuration

    func makeNSView(context: Context) -> ClickView { ClickView(configuration: configuration) }

    func updateNSView(_ nsView: ClickView, context: Context) {
        nsView.configuration = configuration
    }

    final class ClickView: NSView {
        var configuration: Configuration

        init(configuration: Configuration) {
            self.configuration = configuration
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func mouseDown(with event: NSEvent) {}

        override func mouseUp(with event: NSEvent) {
            guard event.clickCount <= 2, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            configuration.controller.togglePlayback()
            if event.clickCount == 2 { configuration.onToggleFullScreen() }
        }

        override func accessibilityLabel() -> String? {
            configuration.controller.isPlaying ? "Pause" : "Play"
        }

        override func accessibilityPerformPress() -> Bool {
            configuration.controller.togglePlayback()
            return true
        }
    }
}

/// The playback controls on glass, over the picture.
struct ProjectLibraryFloatingTransport: View {
    let configuration: ProjectLibraryPlaybackControls.Configuration

    var body: some View {
        ProjectLibraryPlaybackControls(configuration: configuration)
            .padding(.leading, 7)
            .padding(.trailing, 10)
            .frame(height: 48)
            .blitzGlass(cornerRadius: BlitzUI.surfaceRadius - 2)
    }
}
