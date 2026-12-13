import AVFoundation
import XCTest
@testable import BlitzRecorderApp

final class DesktopTransferTests: XCTestCase {
    func testPortableOrientationNameAndRelativeSources() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(TakeFolderLayout.projectName)
        try Data().write(to: directory.appendingPathComponent("screen.mp4"))
        for (height, layout) in [(1920, CaptureLayout.vertical), (1080, .square), (608, .horizontal)] {
            var portable = PortableProject.screenAndAudio(hasMicrophone: false, hasSystemAudio: false)
            portable.scene.canvasWidth = 1080
            portable.scene.canvasHeight = height
            var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: TakeJSON.encode(portable)) as? [String: Any])
            object["title"] = "Desktop recording"
            let data = try JSONSerialization.data(withJSONObject: object)
            let project = try RecordingProject.importedPortable(from: data, projectURL: url)
            XCTAssertEqual(project.settings.layout, layout.rawValue)
            XCTAssertEqual(project.title, "Desktop recording")
            XCTAssertEqual(project.sources.first?.path, directory.appendingPathComponent("screen.mp4").path)
            XCTAssertEqual(project.sources.first?.exists, true)
        }
    }

    func testPortableMaskCannotDisappearAndTracksStayInProject() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(TakeFolderLayout.projectName)
        for data in [
            #"{"sources":[{"role":"screen","path":"screen.mp4"}],"desktopEditor":{"masks":[{"source":"canvas"}]}}"#,
            #"{"sources":[{"role":"screen","path":"../screen.mp4"}]}"#,
            #"{"sources":[{"role":"screen","path":"a.mp4"},{"role":"screen","path":"b.mp4"}]}"#
        ] {
            XCTAssertThrowsError(try RecordingProject.importedPortable(from: Data(data.utf8), projectURL: url))
        }
    }

    func testNativeOpenAndRenderSavedDesktopEdits() async throws {
        guard let parent = ProcessInfo.processInfo.environment["BR_DESKTOP_TRANSFERS"] else {
            throw XCTSkip("Runs with the packaged Windows and Linux test recordings.")
        }
        let root = URL(fileURLWithPath: parent, isDirectory: true)
        for os in ["Windows", "Linux"] {
            let folder = root.appendingPathComponent(os, isDirectory: true)
            let store = TakeFileStore()
            let paths = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            let projects = try paths.compactMap { path -> RecordingProject? in
                let url = path.appendingPathComponent(TakeFolderLayout.projectName)
                guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                return try store.loadRecordingProject(at: url)
            }
            let vertical = try XCTUnwrap(projects.first { $0.settings.layout == CaptureLayout.vertical.rawValue }, os)
            let screen = try XCTUnwrap(vertical.sources.first { $0.role == "screen" && $0.exists })
            let recorded = AVURLAsset(url: URL(fileURLWithPath: screen.path))
            let tracks = try await recorded.loadTracks(withMediaType: .video)
            let track = try XCTUnwrap(tracks.first)
            let recordedSize = try await track.load(.naturalSize)
            XCTAssertEqual(recordedSize, CGSize(width: 320, height: 180))
            let saved = try XCTUnwrap(projects.first { $0.edits.textOverlays.first?.text == "Test title" }, os)
            XCTAssertEqual(saved.settings.layout, CaptureLayout.horizontal.rawValue)
            XCTAssertEqual(saved.sceneEvents.map(\.time), [0, 1.75, 2.45])
            XCTAssertEqual(saved.sceneEvents[1].scene.pauseMessage, "Be right back")
            XCTAssertTrue(saved.sources.contains { $0.role == "camera-2" && $0.exists })
            let pair = try XCTUnwrap(saved.sceneEvents.last?.scene)
            XCTAssertEqual(pair.cameraFeed, "camera-2")
            XCTAssertEqual(pair.secondCameraFeed, "camera")
            XCTAssertGreaterThan(try XCTUnwrap(pair.sceneLayout.secondCameraFrame).rect.minX, 0.5)
            XCTAssertEqual(saved.sceneEvents.first?.scene.canvasBackgroundStyle, "electric")
            XCTAssertEqual(saved.edits.cuts.map(\.start), [0.5])
            XCTAssertEqual(saved.edits.cuts.map(\.end), [1.5])
            XCTAssertEqual(saved.edits.captions.cues.map(\.text), ["BlitzRecorder"])
            XCTAssertEqual(saved.edits.captions.cues.first?.end, 2.75)
            XCTAssertFalse(saved.edits.captions.isEnabled)
            XCTAssertEqual(saved.edits.zoom.keyframes.count, 4)
            let zoom = try XCTUnwrap(saved.edits.zoom.keyframes.first { $0.time == 1.75 })
            XCTAssertEqual(zoom.position.x, 0.65, accuracy: 0.0001)
            XCTAssertEqual(zoom.easing.rawValue, "linear")
            XCTAssertTrue(saved.editorState.mutedAudioSources.contains("Microphone"))
            XCTAssertEqual(saved.editorState.backgroundMusicVolume, 0.6)
            let musicPath = try XCTUnwrap(saved.editorState.backgroundMusicPath)
            XCTAssertTrue(FileManager.default.fileExists(atPath: musicPath))
            XCTAssertEqual(saved.exports.count, 3)
            XCTAssertTrue(saved.exports.allSatisfy { $0.width == 640 && $0.height == 360 })
            let data = try TakeJSON.encode(saved)
            let roundTrip = try TakeFileStore.projectDecoder().decode(RecordingProject.self, from: data)
            XCTAssertEqual(saved.edits, roundTrip.edits)
            XCTAssertEqual(saved.sceneEvents, roundTrip.sceneEvents)
            try data.write(to: folder.appendingPathComponent("mac-project.blitzrecorder.json"))
            var base = RecordingSettings()
            base.outputDirectory = folder
            var settings = store.recordingSettings(from: saved, baseSettings: base, outputFormat: .mp4)
            settings.enabledSources.remove(.microphone)
            settings.outputResolution = .p1080
            let take = store.recordingTake(from: saved, settings: settings, outputFormat: .mp4)
            let output = folder.appendingPathComponent("mac-render.mp4")
            let result = try await Merger.exportFinalVideo(.init(
                take: take, settings: settings, sceneEvents: store.sceneEvents(from: saved),
                backgroundMusic: .init(url: URL(fileURLWithPath: musicPath), volume: 0.6),
                destinationURL: output, progressHandler: nil, timelineEdits: saved.edits
            ))
            let asset = AVURLAsset(url: result)
            let duration = try await asset.load(.duration)
            XCTAssertEqual(duration.seconds, 2, accuracy: 0.12)
            let videos = try await asset.loadTracks(withMediaType: .video)
            let video = try XCTUnwrap(videos.first)
            let size = try await video.load(.naturalSize)
            XCTAssertEqual(size, CGSize(width: 1920, height: 1080))
            let audio = try await asset.loadTracks(withMediaType: .audio)
            XCTAssertFalse(audio.isEmpty)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 24)
            let (image, _) = try await generator.image(at: CMTime(seconds: 1.8, preferredTimescale: 600))
            let left = try sample(image.cropping(to: CGRect(x: 435, y: 510, width: 60, height: 60)))
            let right = try sample(image.cropping(to: CGRect(x: 1400, y: 510, width: 60, height: 60)))
            XCTAssertGreaterThan(left[2], 175)
            XCTAssertLessThan(max(left[0], left[1]), 70)
            XCTAssertGreaterThan(zip(left, right).reduce(0) { $0 + abs($1.0 - $1.1) }, 100)
        }
    }

    private func sample(_ image: CGImage?) throws -> [Int] {
        let crop = try XCTUnwrap(image)
        var pixel = [UInt8](repeating: 0, count: 4)
        return try pixel.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                                  bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return bytes.prefix(3).map(Int.init)
        }
    }
}
