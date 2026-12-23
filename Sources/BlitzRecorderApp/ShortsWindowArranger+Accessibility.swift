import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

@_silgen_name("_AXUIElementGetWindow")
private func axWindowID(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

extension ShortsWindowArranger {
    static func requireAccessibilityTrust() throws {
        guard accessibilityTrusted(prompt: false) else {
            throw ShortsWindowArrangerError.accessibilityPermissionRequired
        }
    }

    private static func accessibilityTrusted(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    static func targetScreen(displayID: String?) throws -> NSScreen {
        let selectedID = displayID.flatMap(UInt32.init) ?? CGMainDisplayID()
        if let screen = NSScreen.screens.first(where: { $0.displayID == selectedID }) {
            return screen
        }
        if let main = NSScreen.main {
            return main
        }
        throw ShortsWindowArrangerError.displayUnavailable
    }

    static func accessibilityFrame(for appKitFrame: CGRect, on screen: NSScreen) -> CGRect {
        let desktopTop = NSScreen.screens.map(\.frame.maxY).max() ?? screen.frame.maxY
        return CGRect(
            x: appKitFrame.minX,
            y: desktopTop - appKitFrame.maxY,
            width: appKitFrame.width,
            height: appKitFrame.height
        )
    }

    static func appKitFrame(for accessibilityFrame: CGRect, on screen: NSScreen) -> CGRect {
        self.accessibilityFrame(for: accessibilityFrame, on: screen)
    }

    static func frontmostCandidate(on screen: NSScreen) throws -> WindowCandidate {
        guard let rawWindows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            throw ShortsWindowArrangerError.windowListUnavailable
        }

        let ownPID = NSRunningApplication.current.processIdentifier
        let screenAXFrame = accessibilityFrame(for: screen.visibleFrame, on: screen)

        for info in rawWindows {
            guard let candidate = WindowCandidate(info: info),
                  candidate.ownerPID != ownPID,
                  candidate.layer == 0,
                  candidate.alpha > 0,
                  candidate.bounds.width >= 240,
                  candidate.bounds.height >= 160,
                  candidate.bounds.intersects(screenAXFrame) else {
                continue
            }
            return candidate
        }

        throw ShortsWindowArrangerError.noWindowFound
    }

    static func accessibilityWindow(for candidate: WindowCandidate) throws -> AXUIElement {
        let app = AXUIElementCreateApplication(candidate.ownerPID)
        let lookup = accessibilityWindows(for: app)
        let movable = lookup.windows.filter { isMovableWindow($0) }
        if movable.isEmpty, lookup.failedToReadAccessibility {
            throw ShortsWindowArrangerError.appNotRespondingToAccessibility(candidate.ownerName)
        }
        let identified = movable.map { (window: $0, id: Self.windowID(of: $0)) }
        if let windowID = candidate.windowID {
            if let exact = identified.first(where: { $0.id == windowID }) {
                return exact.window
            }
            if identified.contains(where: { $0.id != nil }) {
                let unidentified = identified.filter { $0.id == nil }.map(\.window)
                if let matched = matchUnidentifiedWindow(unidentified, to: candidate) {
                    return matched
                }
                if lookup.failedToReadAccessibility {
                    throw ShortsWindowArrangerError.appNotRespondingToAccessibility(candidate.ownerName)
                }
                throw ShortsWindowArrangerError.noWindowFound
            }
        }
        if let matched = matchUnidentifiedWindow(movable, to: candidate) {
            return matched
        }
        if lookup.failedToReadAccessibility {
            throw ShortsWindowArrangerError.appNotRespondingToAccessibility(candidate.ownerName)
        }
        throw ShortsWindowArrangerError.noWindowFound
    }

    static func primaryAccessibilityWindow(ownerPID: pid_t, on screen: NSScreen) throws -> AXUIElement {
        let app = AXUIElementCreateApplication(ownerPID)
        let lookup = accessibilityWindows(for: app)
        let movableWindows = lookup.windows.filter { isMovableWindow($0) }
        if movableWindows.isEmpty, lookup.failedToReadAccessibility {
            let appName = NSRunningApplication(processIdentifier: ownerPID)?.localizedName ?? "This app"
            throw ShortsWindowArrangerError.appNotRespondingToAccessibility(appName)
        }
        let screenAXFrame = accessibilityFrame(for: screen.visibleFrame, on: screen)
        let visibleOnTargetScreen = movableWindows.filter {
            frame(of: $0)?.intersects(screenAXFrame) == true
        }
        let displayScopedWindows = visibleOnTargetScreen.isEmpty ? movableWindows : visibleOnTargetScreen
        let standardWindows = displayScopedWindows.filter { isStandardWindow($0) }
        let windowsInPriorityPool = standardWindows.isEmpty ? displayScopedWindows : standardWindows
        let candidates = windowsInPriorityPool.enumerated().compactMap { index, window -> AppWindowSelectionCandidate? in
            guard let frame = frame(of: window) else { return nil }
            return AppWindowSelectionCandidate(
                id: index,
                frame: frame,
                isStandard: isStandardWindow(window)
            )
        }
        let focusedID = copyAttribute(kAXFocusedWindowAttribute, from: app)
            .flatMap { focused in
                windowsInPriorityPool.firstIndex(where: { CFEqual($0, focused) })
            }
        let mainID = copyAttribute(kAXMainWindowAttribute, from: app)
            .flatMap { main in
                windowsInPriorityPool.firstIndex(where: { CFEqual($0, main) })
            }
        guard let selected = AppWindowSelection.primary(
            from: candidates,
            focusedID: focusedID,
            mainID: mainID
        ) else {
            throw ShortsWindowArrangerError.noWindowFound
        }

        return windowsInPriorityPool[selected.id]
    }

    private static func windowID(of window: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return axWindowID(window, &id) == .success && id != 0 ? id : nil
    }

    /// A minimized window comes back first: resizing it in the Dock would leave the picture unchanged.
    static func restoreIfMinimized(_ window: AXUIElement) async throws {
        guard copyAttribute(kAXMinimizedAttribute, from: window) as? Bool == true else { return }
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(20))
            if copyAttribute(kAXMinimizedAttribute, from: window) as? Bool != true { break }
        }
        try await Task.sleep(for: .milliseconds(250))
    }

    private static func window(_ window: AXUIElement, matches candidate: WindowCandidate) -> Bool {
        guard isMovableWindow(window),
              let frame = frame(of: window) else {
            return false
        }

        return abs(frame.minX - candidate.bounds.minX) < 4
            && abs(frame.minY - candidate.bounds.minY) < 4
            && abs(frame.width - candidate.bounds.width) < 8
            && abs(frame.height - candidate.bounds.height) < 8
    }

    private static func isMovableWindow(_ window: AXUIElement) -> Bool {
        guard let role = stringAttribute(kAXRoleAttribute, from: window) else {
            return false
        }
        return role == kAXWindowRole as String
    }

    private static func isStandardWindow(_ window: AXUIElement) -> Bool {
        stringAttribute(kAXSubroleAttribute, from: window) == kAXStandardWindowSubrole as String
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        guard let positionValue = copyAttribute(kAXPositionAttribute, from: window),
              let sizeValue = copyAttribute(kAXSizeAttribute, from: window),
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return nil
        }
        let positionAXValue = positionValue as! AXValue
        let sizeAXValue = sizeValue as! AXValue
        guard AXValueGetType(positionAXValue) == .cgPoint,
              AXValueGetType(sizeAXValue) == .cgSize else {
            return nil
        }

        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionAXValue, .cgPoint, &position),
              AXValueGetValue(sizeAXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: position, size: size)
    }

    static func title(of window: AXUIElement) -> String? {
        stringAttribute(kAXTitleAttribute, from: window)
    }

    private static func stringAttribute(_ attribute: String, from element: AXUIElement) -> String? {
        copyAttribute(attribute, from: element) as? String
    }

    private static func matchUnidentifiedWindow(
        _ windows: [AXUIElement],
        to candidate: WindowCandidate
    ) -> AXUIElement? {
        if let matched = windows.first(where: { window($0, matches: candidate) }) {
            return matched
        }
        let titleMatches = windows.filter { title(of: $0) == candidate.title && candidate.title?.isEmpty == false }
        return titleMatches.count == 1 ? titleMatches.first : nil
    }

    private struct AccessibilityWindowLookup {
        let windows: [AXUIElement]
        let failedToReadAccessibility: Bool
    }

    static func isUnresponsiveAccessibilityError(_ error: AXError) -> Bool {
        switch error {
        case .cannotComplete, .apiDisabled, .notImplemented, .failure:
            return true
        default:
            return false
        }
    }

    private static func accessibilityWindows(for app: AXUIElement) -> AccessibilityWindowLookup {
        AXUIElementSetMessagingTimeout(app, 2.0)
        var windows: [AXUIElement] = []
        var sawUnresponsiveError = false

        let listResult = copyAttributeResult(kAXWindowsAttribute, from: app)
        if let listed = listResult.value as? [AXUIElement] {
            windows.append(contentsOf: listed)
        } else if isUnresponsiveAccessibilityError(listResult.error) {
            sawUnresponsiveError = true
        }

        for fallbackAttribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            let result = copyAttributeResult(fallbackAttribute, from: app)
            guard let element = result.value,
                  CFGetTypeID(element) == AXUIElementGetTypeID() else {
                if isUnresponsiveAccessibilityError(result.error) {
                    sawUnresponsiveError = true
                }
                continue
            }
            let window = element as! AXUIElement
            if !windows.contains(where: { CFEqual($0, window) }) {
                windows.append(window)
            }
        }

        return AccessibilityWindowLookup(
            windows: windows,
            failedToReadAccessibility: sawUnresponsiveError
        )
    }

    private static func copyAttribute(_ attribute: String, from element: AXUIElement) -> AnyObject? {
        let result = copyAttributeResult(attribute, from: element)
        return result.error == .success ? result.value : nil
    }

    private static func copyAttributeResult(
        _ attribute: String,
        from element: AXUIElement
    ) -> (value: AnyObject?, error: AXError) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return (error == .success ? value : nil, error)
    }

    struct WindowCandidate {
        let ownerPID: pid_t
        let windowID: CGWindowID?
        let ownerName: String
        let title: String?
        let bounds: CGRect
        let layer: Int
        let alpha: Double

        init(ownerPID: pid_t, windowID: CGWindowID?, ownerName: String, title: String?, bounds: CGRect) {
            self.ownerPID = ownerPID
            self.windowID = windowID
            self.ownerName = ownerName
            self.title = title
            self.bounds = bounds
            self.layer = 0
            self.alpha = 1
        }

        init?(info: [String: Any]) {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  let ownerName = info[kCGWindowOwnerName as String] as? String,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                return nil
            }

            self.ownerPID = ownerPID
            self.windowID = info[kCGWindowNumber as String] as? CGWindowID
            self.ownerName = ownerName
            self.title = info[kCGWindowName as String] as? String
            self.bounds = bounds
            self.layer = layer
            self.alpha = info[kCGWindowAlpha as String] as? Double ?? 1
        }
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        if let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return number.uint32Value
        }
        return deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
