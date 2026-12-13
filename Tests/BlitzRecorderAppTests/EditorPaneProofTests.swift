import AppKit
import SwiftUI
import XCTest
@testable import BlitzRecorderApp

final class EditorPaneProofTests: XCTestCase {
    @MainActor
    func testEveryEditorToolRendersOnTheSharedPane() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let take = environment["BLITZRECORDER_EDITOR_PROOF_TAKE"],
              let output = environment["BLITZRECORDER_EXPORT_UI_PROOF"] else {
            throw XCTSkip("Provide an isolated take copy and a proof output directory.")
        }
        let takeURL = URL(fileURLWithPath: take)
        let project = try TakeFileStore().loadRecordingProject(
            at: takeURL.appendingPathComponent("project.blitzrecorder.json"))
        let suite = "EditorPaneProof.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = RecorderCoordinator(accessController: AccessController(defaults: defaults), defaults: defaults)
        let vm = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
        let automatic = vm.transcriptionController.isAutomaticEnabled
        vm.transcriptionController.isAutomaticEnabled = false
        defer { vm.transcriptionController.isAutomaticEnabled = automatic; vm.prepareForWindowClose() }
        vm.lastExportedSourceTakeURL = takeURL
        vm.refreshLastExportedProject()
        vm.studioMode = .edit
        let tabs: [EditorInspectorTab] = [.layout, .color, .silence, .mistakes, .captions, .text, .zoom, .privacy, .audio]
        let only = Set((environment["BLITZRECORDER_PROOF_SCREENS"] ?? "").split(separator: ",").map(String.init))
        var isWarm = false
        let panes = tabs.map { ($0.rawValue.lowercased(), $0) } + [("export", .layout), ("notice", .silence), ("wide", .silence)]
        for (name, tab) in panes {
            if !only.isEmpty, !only.contains(name) { continue }
            if name == "wide" { vm.exports.lastExportSucceededURL = nil }
            if name == "notice" {
                vm.exports.lastExportSucceededURL = URL(fileURLWithPath: "/Volumes/Exports/Maîtriser l'IA pour le business.mp4")
            }
            let host = NSHostingView(rootView: EditorView(vm: vm, loadedProjectID: project.id, inspectorTab: tab)
                .environmentObject(AppUpdateController()).preferredColorScheme(.dark))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: name == "wide" ? 1920 : 1440,
                                               height: Double(environment["BLITZRECORDER_PROOF_HEIGHT"] ?? "") ?? 900),
                styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFront(nil)
            try await Task.sleep(for: .seconds(isWarm ? 0.6 : 4))
            isWarm = true
            let surface: NSView
            if name == "export" {
                vm.exports.isEditorExportPresented = true
                try await Task.sleep(for: .seconds(0.7))
                surface = try XCTUnwrap(window.attachedSheet?.contentView)
            } else {
                surface = host
            }
            surface.layoutSubtreeIfNeeded()
            let scale = Int(environment["BLITZRECORDER_PROOF_SCALE"] ?? "") ?? 1
            let bitmap = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(surface.bounds.width) * scale, pixelsHigh: Int(surface.bounds.height) * scale,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = surface.bounds.size
            surface.cacheDisplay(in: surface.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                to: URL(fileURLWithPath: output).appendingPathComponent("editor-\(name).png"))
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.orderOut(nil)
            window.contentView = nil
        }
        vm.exports.lastExportSucceededURL = nil
    }
}
