import AppKit
import SwiftUI
import XCTest
@testable import BlitzRecorderApp

final class CameraMirrorInspectorTests: XCTestCase {
    @MainActor
    func testFlipHorizontallyPersistsAndRendersInCameraInspector() async throws {
        let suite = "CameraMirrorInspectorTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let coordinator = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        let vm = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        defer { vm.prepareForWindowClose() }

        vm.inspectorSelection = .source(.camera)
        XCTAssertFalse(vm.settings.mirrorsCamera)
        vm.setMirrorsCamera(true)
        XCTAssertTrue(vm.settings.mirrorsCamera)

        let reloaded = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        XCTAssertTrue(reloaded.settings.mirrorsCamera)

        let bitmap = try await renderView(
            RecorderLayerInspector(vm: vm).frame(width: 320, height: 430),
            width: 320,
            height: 430
        )
        XCTAssertGreaterThan(bitmap.pixelsWide, 0)

        if let outputPath = ProcessInfo.processInfo.environment["BLITZRECORDER_CAMERA_MIRROR_SCREENSHOT_PATH"] {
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
        // Retina scale, so the screenshot stays sharp in a pull request.
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width * 2),
            pixelsHigh: Int(height * 2),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        bitmap.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }
}
