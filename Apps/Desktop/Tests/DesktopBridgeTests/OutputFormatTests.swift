import BlitzRecorderDomain
import BlitzRecorderEngine
import Foundation
import XCTest
@testable import DesktopBridge

final class OutputFormatTests: XCTestCase {
    private let landscape = CaptureLayout.horizontal.rawValue
    private let vertical = CaptureLayout.vertical.rawValue
    private let square = CaptureLayout.square.rawValue

    private func version(_ layout: CaptureLayout) throws -> Fields {
        var scene = try XCTUnwrap(try DesktopBridge.object(ScenePreset.cameraInset.portableSnapshot(for: layout)) as? Fields)
        scene["cameraFrame"] = ["x": 0.21, "y": 0.62, "width": 0.31, "height": 0.25]
        scene["cameraCropPosition"] = ["x": -0.2, "y": 0.32]
        let titles: [Fields] = [["text": layout.rawValue]]
        let one = ["x": 0.04, "y": 0.08, "width": 0.6, "height": 0.25]
        let two = ["x": 0.22, "y": 0.37, "width": 0.4, "height": 0.21]
        let second: Fields = ["cameraEnabled": true, "secondCameraEnabled": true, "cameraFrame": one,
                              "secondCameraFrame": two, "cameraAngle": 2, "secondCameraAngle": 1,
                              "secondCameraCropAmount": ["x": 0.3, "y": 0.3],
                              "secondCameraCropPosition": ["x": 0.1, "y": -0.5]]
        let segments: [Fields] = [["time": 0.7, "layout": second]]
        let extras: Fields = ["textOverlays": titles, "segments": segments]
        return ["scene": scene, "layout": layout.rawValue, "extras": extras]
    }

    private func saved() throws -> Fields {
        let portrait = try version(.vertical)
        var extras = try XCTUnwrap(portrait["extras"] as? Fields)
        extras["outputFormats"] = ["original": landscape, "versions": try [version(.horizontal), version(.square)]] as Fields
        extras["microphoneVolume"] = 0.42
        let scene = try XCTUnwrap(portrait["scene"] as? Fields)
        return try MacProject.transfer(.init(scene: scene, extras: extras, cuts: [], captions: nil, zoomEvents: []))
    }

    func testNativeCoordinatesFlipOnlyFrameOriginAndCropDirection() throws {
        let project = try XCTUnwrap(try MacProject(saved()))
        let raw = try XCTUnwrap(project.events.first?["scene"] as? Fields)
        let layout = try XCTUnwrap(raw["sceneLayout"] as? Fields)
        let frame = try XCTUnwrap(layout["cameraFrame"] as? [String: Double])
        XCTAssertEqual(try XCTUnwrap(frame["y"]), 0.13, accuracy: 1e-8)
        XCTAssertEqual((raw["cameraCropPosition"] as? [String: Double])?["y"], -0.32)
        let savedSecond = try XCTUnwrap(project.events.last?["scene"] as? Fields)
        XCTAssertEqual((savedSecond["secondCameraCropPosition"] as? [String: Double])?["y"], 0.5)
        let secondLayout = try XCTUnwrap(savedSecond["sceneLayout"] as? Fields)
        let second = try XCTUnwrap(secondLayout["secondCameraFrame"] as? [String: Double])
        XCTAssertEqual(try XCTUnwrap(second["y"]), 0.42, accuracy: 1e-8)
        let patch = try project.imported()
        let visible = try XCTUnwrap(patch["scene"] as? Fields)
        let restored = try XCTUnwrap(visible["cameraFrame"] as? [String: Double])
        XCTAssertEqual(try XCTUnwrap(restored["y"]), 0.62, accuracy: 1e-8)
        XCTAssertEqual((visible["cameraCropPosition"] as? [String: Double])?["y"], 0.32)
    }

    func testSecondCameraCanBeCroppedIndependentlyAndOlderScenesKeepTheirFraming() throws {
        var scene = ScenePreset.cameraInset.portableSnapshot(for: .horizontal)
        scene.secondCameraEnabled = true
        scene.secondCameraFrame = scene.cameraFrame
        scene.cameraContentMode = .fit
        scene.cameraCropAmount = DomainPoint(x: 0.2, y: 0.2)
        scene.cameraCropPosition = DomainPoint(x: 1.0, y: 1.0)
        let legacy = try JSONDecoder().decode(PortableSceneSnapshot.self, from: JSONEncoder().encode(scene))
        let layers = PortableSceneResolver.resolve(scene: legacy).layers
        let first = try XCTUnwrap(layers.first { $0.kind == .camera })
        XCTAssertEqual(first.sourceUV, layers.first { $0.kind == .secondCamera }?.sourceUV)
        scene.secondCameraCropAmount = DomainPoint(x: 0.5, y: 0.5)
        scene.secondCameraCropPosition = DomainPoint(x: -1.0, y: -1.0)
        let cropped = PortableSceneResolver.resolve(scene: scene).layers
        XCTAssertEqual(first.sourceUV, cropped.first { $0.kind == .camera }?.sourceUV)
        XCTAssertEqual(cropped.first { $0.kind == .secondCamera }?.sourceUV,
                       DomainRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5))
    }

    func testAllOutputsRoundTripWithIndependentScenesAndTitles() throws {
        let base = try XCTUnwrap(try MacProject(saved()))
        XCTAssertEqual(base.settings["layout"] as? String, landscape)
        XCTAssertEqual(base.timeline["activeOutputLayout"] as? String, vertical)
        XCTAssertEqual((base.timeline["textOverlays"] as? [Fields])?.first?["text"] as? String, landscape)
        let original = try base.imported()
        var scene = try XCTUnwrap(original["scene"] as? Fields)
        var extras = try XCTUnwrap(original["extras"] as? Fields)
        XCTAssertEqual(scene["canvasWidth"] as? Int, 1080)
        XCTAssertEqual(scene["canvasHeight"] as? Int, 1920)
        XCTAssertEqual(extras["microphoneVolume"] as? Double, 0.42)
        XCTAssertEqual((extras["textOverlays"] as? [Fields])?.first?["text"] as? String, vertical)
        let formats = try XCTUnwrap(extras["outputFormats"] as? Fields)
        let versions = try XCTUnwrap(formats["versions"] as? [Fields])
        XCTAssertEqual(versions.compactMap { $0["layout"] as? String }, [landscape, square])
        extras["textOverlays"] = [["text": "Short title"]]
        extras["segments"] = [Fields]()
        scene["cameraFrame"] = ["x": 0.15, "y": 0.3, "width": 0.7, "height": 0.4]
        let edit = MacProject.Update(scene: scene, extras: extras, cuts: [], captions: nil, zoomEvents: [])
        let result = try XCTUnwrap(try MacProject(base.changes(edit)))
        XCTAssertEqual(result.events.count, 2)
        let outputs = try XCTUnwrap(result.timeline["outputVariants"] as? [Fields])
        XCTAssertEqual(outputs.compactMap { ($0["scenes"] as? [Fields])?.count }, [1,2])
        XCTAssertEqual(outputs.compactMap { ($0["textOverlays"] as? [Fields])?.first?["text"] as? String }, ["Short title",square])
        let updated = try result.imported()
        let changed = try XCTUnwrap(updated["scene"] as? Fields)
        XCTAssertEqual(try XCTUnwrap((changed["cameraFrame"] as? [String: Double])?["y"]), 0.3, accuracy: 1e-8)
        extras["outputFormats"] = ["original": landscape, "versions": [versions[1]] ] as Fields
        XCTAssertThrowsError(try result.changes(.init(scene: scene, extras: extras, cuts: [], captions: nil, zoomEvents: [])))
    }
}
