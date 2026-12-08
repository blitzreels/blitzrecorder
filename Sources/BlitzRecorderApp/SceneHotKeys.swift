import Carbon.HIToolbox
import Foundation

/// Control-Option-1 to 9 switch scenes while another app is in front: TikTok LIVE Studio during a LIVE, or the
/// call app during a take. Registered only while Live is on or a take records, so the keys stay free otherwise.
@MainActor
final class SceneHotKeys {
    static let digitKeyCodes: [UInt32] = [
        kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
        kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9
    ].map(UInt32.init)

    private let keys = SceneHotKeys.digitKeyCodes.map {
        GlobalHotKey(.init(keyCode: $0, modifiers: GlobalHotKey.controlOption))
    }
    private(set) var isActive = false

    /// `select` gets the scene's position in the strip, from 0.
    func activate(_ select: @escaping @MainActor (Int) -> Void) {
        guard !isActive else { return }
        isActive = true
        for (index, key) in keys.enumerated() {
            key.register { select(index) }
        }
    }

    func deactivate() {
        guard isActive else { return }
        isActive = false
        keys.forEach { $0.unregister() }
    }

    static func shortcutLabel(index: Int) -> String? {
        index < digitKeyCodes.count ? "⌃⌥\(index + 1)" : nil
    }
}
