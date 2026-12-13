import AppKit
import SwiftUI

/// System material behind a pane, so macOS draws the glass (and adopts Liquid Glass on Tahoe).
struct BlitzMaterialBackground: NSViewRepresentable {
    enum Kind {
        /// Navigation and tool columns: translucent sidebar material.
        case sidebar
        /// Lists that sit next to content.
        case content
    }

    let kind: Kind

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.state = .followsWindowActiveState
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: NSVisualEffectView) {
        switch kind {
        case .sidebar:
            view.material = .sidebar
            view.blendingMode = .behindWindow
        case .content:
            view.material = .contentBackground
            view.blendingMode = .withinWindow
        }
    }
}
