import XCTest
@testable import BlitzRecorderDomain

final class PortableSceneStateTests: XCTestCase {
    func testOriginConversionBetweenUpperLeftAndLowerLeft() {
        let canvas = DomainSize(width: 1920, height: 1080)
        let pip = DomainRect(x: 0.68, y: 0.68, width: 0.28, height: 0.28)

        let upper = pip.resolved(in: canvas, origin: .upperLeft)
        let lower = pip.resolved(in: canvas, origin: .lowerLeft)

        XCTAssertEqual(upper.x, lower.x, accuracy: 0.001)
        XCTAssertEqual(upper.width, lower.width, accuracy: 0.001)
        XCTAssertEqual(upper.height, lower.height, accuracy: 0.001)
        // Bottom-left Y should be canvasHeight - upper.maxY
        XCTAssertEqual(lower.y, canvas.height - upper.maxY, accuracy: 0.001)
    }

    func testAspectFillSourceUVCentersHorizontalCrop() {
        // 16:9 camera filling a 1:1 circular PiP should crop horizontally to 9/16 width centered.
        let uv = DomainRect.sourceUVRect(
            sourceAspectRatio: 16.0 / 9.0,
            targetAspectRatio: 1.0,
            fill: true
        )
        XCTAssertEqual(uv.width, 9.0 / 16.0, accuracy: 0.0001)
        XCTAssertEqual(uv.height, 1.0, accuracy: 0.0001)
        XCTAssertEqual(uv.midX, 0.5, accuracy: 0.0001)
        XCTAssertEqual(uv.midY, 0.5, accuracy: 0.0001)
    }

    func testResolverProducesExpectedPipAndCircularGeometry() {
        var scene = PortableSceneSnapshot.screenWithCameraPip
        scene.cameraShape = .circle

        let resolved = PortableSceneResolver.resolve(
            scene: scene,
            sourceAspects: [.screen: 16.0 / 9.0, .camera: 16.0 / 9.0],
            origin: .upperLeft
        )

        XCTAssertEqual(resolved.layers.count, 2)
        XCTAssertEqual(resolved.layers[0].kind, .screen)
        XCTAssertEqual(resolved.layers[1].kind, .camera)

        let cam = resolved.layers[1]
        XCTAssertTrue(cam.isCircular)
        XCTAssertEqual(cam.pixelTarget.width, cam.pixelTarget.height, accuracy: 0.001)
        XCTAssertEqual(cam.cornerRadiusPixels, cam.pixelTarget.width * 0.5, accuracy: 0.001)
        XCTAssertEqual(cam.sourceUV.width, 9.0 / 16.0, accuracy: 0.001)
    }

    func testSceneSnapshotJSONRoundTripAndInterpolation() throws {
        let start = PortableSceneSnapshot.screenWithCameraPip
        let end = PortableSceneSnapshot.sideBySide

        let mid = start.interpolated(to: end, progress: 0.5)
        XCTAssertEqual(mid.screenFrame.width, (start.screenFrame.width + end.screenFrame.width) * 0.5, accuracy: 0.001)

        let data = try TakeJSON.encode(end)
        let decoded = try JSONDecoder().decode(PortableSceneSnapshot.self, from: data)
        XCTAssertEqual(decoded, end)
    }

    func testBridgesFromPortableProjectLayout() {
        let project = PortableProject.screenAndAudio(hasMicrophone: true, hasSystemAudio: true, hasCamera: true)
        let snapshot = PortableSceneSnapshot(portableLayout: project.scene)

        XCTAssertTrue(snapshot.screenEnabled)
        XCTAssertTrue(snapshot.cameraEnabled)
        XCTAssertEqual(snapshot.portableLayout, project.scene)
    }
}
