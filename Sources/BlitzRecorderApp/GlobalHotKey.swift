import Carbon.HIToolbox
import Foundation

/// A keyboard shortcut that works while another app is in front, such as the call app during a recording. It needs
/// no Accessibility permission and is registered only while it is useful.
@MainActor
final class GlobalHotKey {
    static let markKeyCode = UInt32(kVK_ANSI_M)
    static let recordingControlsKeyCode = UInt32(kVK_ANSI_H)
    static let controlOption = UInt32(controlKey | optionKey)
    private static let signature = OSType(0x424C_5A52)

    struct Combination {
        let keyCode: UInt32
        let modifiers: UInt32
    }

    private let combination: Combination
    private nonisolated let keyCode: UInt32
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var action: (() -> Void)?

    init(_ combination: Combination) {
        self.combination = combination
        keyCode = combination.keyCode
    }

    func register(_ action: @escaping () -> Void) {
        unregister()
        self.action = action
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let userData, let event else { return OSStatus(eventNotHandledErr) }
            var pressed = EventHotKeyID()
            let read = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                         nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
            guard read == noErr, pressed.signature == GlobalHotKey.signature, pressed.id == hotKey.keyCode else {
                return OSStatus(eventNotHandledErr)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { hotKey.action?() } }
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return }
        let identifier = EventHotKeyID(signature: Self.signature, id: combination.keyCode)
        RegisterEventHotKey(combination.keyCode, combination.modifiers, identifier, GetApplicationEventTarget(), 0, &hotKey)
    }

    var isRegistered: Bool { hotKey != nil }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
        action = nil
    }
}
