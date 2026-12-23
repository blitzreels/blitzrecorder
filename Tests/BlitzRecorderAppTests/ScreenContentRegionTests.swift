import CoreGraphics
import CoreMedia
import ScreenCaptureKit
import XCTest
@testable import BlitzRecorderApp

final class ScreenContentRegionTests: XCTestCase {
    func testRetinaFullScreenContentRectInPointsFillsPixelFrameWithoutCropping() {
        // 13" MacBook Air Retina (2x): 1280x832 preview pixel buffer, ScreenCaptureKit reports 640x416 in points.
        let normalized = ScreenContentRegion.normalizedRect(.init(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 416),
            frameSize: CGSize(width: 1280, height: 832),
            scaleFactor: 2
        ))
        XCTAssertNil(normalized)
    }

    func testRetinaResizedWindowContentRectInPointsPreservesExactNormalizedCrop() throws {
        // 2x Retina 1920x1080 recording where a narrowed window occupies the left half (480x540 in points = 960x1080 px).
        let normalized = try XCTUnwrap(ScreenContentRegion.normalizedRect(.init(
            contentRect: CGRect(x: 0, y: 0, width: 480, height: 540),
            frameSize: CGSize(width: 1920, height: 1080),
            scaleFactor: 2
        )))
        XCTAssertEqual(normalized.minX, 0, accuracy: 0.001)
        XCTAssertEqual(normalized.minY, 0, accuracy: 0.001)
        XCTAssertEqual(normalized.width, 0.5, accuracy: 0.001)
        XCTAssertEqual(normalized.height, 1.0, accuracy: 0.001)
    }

    func testNonRetinaFullScreenContentRectFillsFrameWithoutCropping() {
        let normalized = ScreenContentRegion.normalizedRect(.init(
            contentRect: CGRect(x: 0, y: 0, width: 1280, height: 720),
            frameSize: CGSize(width: 1280, height: 720),
            scaleFactor: 1
        ))
        XCTAssertNil(normalized)
    }

    func testObserveReadsScaleFactorFromSampleBufferAttachments() throws {
        let fixture = try SyntheticRecording()
        let sample = try fixture.videoSample(at: 0)
        let attachments = try XCTUnwrap(CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true))
        let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        let rectDict = CGRect(x: 0, y: 0, width: 320, height: 180).dictionaryRepresentation
        CFDictionarySetValue(
            dict,
            Unmanaged.passUnretained(SCStreamFrameInfo.contentRect.rawValue as CFString).toOpaque(),
            Unmanaged.passUnretained(rectDict).toOpaque()
        )
        let scale: NSNumber = 2.0
        CFDictionarySetValue(
            dict,
            Unmanaged.passUnretained(SCStreamFrameInfo.scaleFactor.rawValue as CFString).toOpaque(),
            Unmanaged.passUnretained(scale).toOpaque()
        )

        let observation = try XCTUnwrap(ScreenContentRegion.observe(sample, frameSize: CGSize(width: 640, height: 360)))
        XCTAssertNil(observation.normalizedRect)
    }
}
