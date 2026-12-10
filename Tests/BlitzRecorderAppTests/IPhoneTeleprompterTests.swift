import AppKit
import BlitzRecorderCore
import SwiftUI
import XCTest
@testable import BlitzRecorderApp

final class IPhoneTeleprompterTests: XCTestCase {
    @MainActor
    func testTeleprompterPersistsAndRendersInCameraInspector() async throws {
        let suite = "IPhoneTeleprompterTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let serviceID = "iPhone._blitzrecorder-camera._tcp.local."
        let remoteCameraID = RemoteCameraProviderID.make(for: serviceID)
        let coordinator = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        coordinator.setCamera(id: remoteCameraID)
        let vm = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        defer { vm.prepareForWindowClose() }

        vm.inspectorSelection = .source(.camera)
        vm.setRemoteCameraTeleprompterEnabled(true)
        vm.setRemoteCameraTeleprompterText("1. Hook: why 60 fps Continuity lagged\n2. Live demo: USB-C auto-switch + 10-bit HEVC Log\n3. Show iPhone teleprompter & mic meter")
        vm.setRemoteCameraTeleprompterSize(.large)

        // Verify persistence across a fresh coordinator using the same defaults suite.
        let reloaded = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        XCTAssertTrue(reloaded.isRemoteCameraTeleprompterEnabled)
        XCTAssertEqual(reloaded.remoteCameraTeleprompterText, vm.remoteCameraTeleprompterText)
        XCTAssertEqual(reloaded.remoteCameraTeleprompterSize, .large)

        let bitmap = try await renderView(
            RecorderLayerInspector(vm: vm).frame(width: 320, height: 960),
            width: 320,
            height: 960
        )
        XCTAssertGreaterThan(bitmap.pixelsWide, 0)
        XCTAssertGreaterThan(bitmap.pixelsHigh, 0)

        if let outputPath = ProcessInfo.processInfo.environment["BLITZRECORDER_TELEPROMPTER_SCREENSHOT_PATH"] {
            let url = URL(fileURLWithPath: outputPath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        }
    }

    @MainActor
    private func renderView<Content: View>(_ view: Content, width: CGFloat, height: CGFloat) async throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.preferredColorScheme(.dark))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }
}
