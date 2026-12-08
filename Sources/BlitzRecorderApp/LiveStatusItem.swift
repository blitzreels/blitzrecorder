import AppKit

/// A menu bar icon shown only while Live sends the scene to BlitzRecorder Camera: it says BlitzRecorder is on air
/// and switches scenes or stops Live while LIVE Studio, OBS or Zoom is in front.
@MainActor
final class LiveStatusItem: NSObject, NSMenuDelegate {
    struct Scene {
        let id: UUID
        let title: String
        let isSelected: Bool
    }

    struct Actions {
        let scenes: @MainActor () -> [Scene]
        let select: @MainActor (UUID) -> Void
        let stopLive: @MainActor () -> Void
        let showWindow: @MainActor () -> Void
    }

    private var item: NSStatusItem?
    private var actions: Actions?

    func show(_ actions: Actions) {
        self.actions = actions
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "dot.radiowaves.left.and.right", accessibilityDescription: "BlitzRecorder Live")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = "BlitzRecorder is sending this scene to BlitzRecorder Camera"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        self.item = item
    }

    func hide() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        actions = nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let actions else { return }
        let heading = NSMenuItem(title: "Live on BlitzRecorder Camera", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        menu.addItem(.separator())
        for (index, scene) in actions.scenes().enumerated() {
            let item = NSMenuItem(title: scene.title, action: #selector(selectScene(_:)), keyEquivalent: "")
            if index < SceneHotKeys.digitKeyCodes.count {
                item.keyEquivalent = "\(index + 1)"
                item.keyEquivalentModifierMask = [.control, .option]
            }
            item.target = self
            item.representedObject = scene.id
            item.state = scene.isSelected ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let stop = menu.addItem(withTitle: "Stop Live", action: #selector(stopLive), keyEquivalent: "")
        stop.target = self
        let show = menu.addItem(withTitle: "Show BlitzRecorder", action: #selector(showWindow), keyEquivalent: "")
        show.target = self
    }

    @objc private func selectScene(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        actions?.select(id)
    }

    @objc private func stopLive() {
        actions?.stopLive()
    }

    @objc private func showWindow() {
        actions?.showWindow()
    }
}
