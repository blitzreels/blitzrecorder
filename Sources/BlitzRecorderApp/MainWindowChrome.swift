import AppKit

enum MainWindowChrome {
    static let toolbarHeight: CGFloat = 52
    static let sidebarWidth: CGFloat = 76
    static let sidebarCardWidth: CGFloat = 216
    static let trafficLightsWidth: CGFloat = 78
    static let toolbarLeadingGap: CGFloat = 8
    static let toolbarIconWidth: CGFloat = 16
    /// BlitzRecorder windows tab like any Mac window: merged, dragged in and out, following the system setting.
    static let tabbingIdentifier = "dev.blitzreels.blitzrecorder.window"

    @MainActor
    static func configure(_ window: NSWindow) {
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.toolbarStyle = .unified
        let toolbar = NSToolbar(identifier: "BlitzRecorder.MainWindow")
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.backgroundColor = BlitzThemeStore.panelNSColor
    }
}
