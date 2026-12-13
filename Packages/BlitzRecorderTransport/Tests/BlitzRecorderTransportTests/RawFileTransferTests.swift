@testable import BlitzRecorderTransport
import CryptoKit
import Foundation
import Network
import XCTest

final class RawFileTransferTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeSource(byteCount: Int) throws -> (URL, Data) {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        for index in bytes.indices { bytes[index] = UInt8(truncatingIfNeeded: index &* 31 &+ index >> 7) }
        let data = Data(bytes)
        let url = directory.appendingPathComponent("source.mov")
        try data.write(to: url)
        return (url, data)
    }

    private struct Run {
        let source: URL
        let destination: URL
        let offset: Int64
        let byteCount: Int64
        let token: String?
    }

    private func transfer(_ run: Run) async throws -> Int64 {
        let server = RawFileTransferServer()
        defer { server.stop() }
        let port = try await server.start()
        let token = server.offer(.init(fileURL: run.source, offset: run.offset))
        return try await RawFileTransferClient.receive(.init(
            host: "127.0.0.1", port: port, token: run.token ?? token, destinationURL: run.destination,
            offset: run.offset, byteCount: run.byteCount, onProgress: { _ in }
        ))
    }

    func testSendsTheWholeFile() async throws {
        let (source, data) = try makeSource(byteCount: 5 * 1_048_576 + 123)
        let destination = directory.appendingPathComponent("camera.mov.partial")
        let total = try await transfer(.init(source: source, destination: destination, offset: 0,
                                             byteCount: Int64(data.count), token: nil))
        XCTAssertEqual(total, Int64(data.count))
        XCTAssertEqual(try Data(contentsOf: destination), data)
    }

    func testResumesFromTheOffsetTheMacAlreadyHas() async throws {
        let (source, data) = try makeSource(byteCount: 3 * 1_048_576)
        let destination = directory.appendingPathComponent("camera.mov.partial")
        let offset = 1_048_576 + 17
        try data.prefix(offset).write(to: destination)
        let total = try await transfer(.init(source: source, destination: destination, offset: Int64(offset),
                                             byteCount: Int64(data.count), token: nil))
        XCTAssertEqual(total, Int64(data.count))
        XCTAssertEqual(try Data(contentsOf: destination), data)
    }

    func testDropsBytesPastTheOffsetBeforeResuming() async throws {
        let (source, data) = try makeSource(byteCount: 2_000_000)
        let destination = directory.appendingPathComponent("camera.mov.partial")
        try (data.prefix(1_000) + Data(repeating: 0xFF, count: 5_000)).write(to: destination)
        _ = try await transfer(.init(source: source, destination: destination, offset: 1_000,
                                     byteCount: Int64(data.count), token: nil))
        XCTAssertEqual(try Data(contentsOf: destination), data)
    }

    func testRefusesAnUnknownToken() async throws {
        let (source, data) = try makeSource(byteCount: 100_000)
        let destination = directory.appendingPathComponent("camera.mov.partial")
        do {
            _ = try await transfer(.init(source: source, destination: destination, offset: 0,
                                         byteCount: Int64(data.count), token: String(repeating: "0", count: 64)))
            XCTFail("An unknown token must not receive the file.")
        } catch {
            XCTAssertEqual((try? Data(contentsOf: destination))?.count ?? 0, 0)
        }
    }

    func testFinishesAtOnceWhenNothingIsLeft() async throws {
        let (source, data) = try makeSource(byteCount: 50_000)
        let destination = directory.appendingPathComponent("camera.mov.partial")
        try data.write(to: destination)
        let total = try await transfer(.init(source: source, destination: destination, offset: Int64(data.count),
                                             byteCount: Int64(data.count), token: nil))
        XCTAssertEqual(total, Int64(data.count))
    }

    func testThroughputOnLoopback() async throws {
        let (source, data) = try makeSource(byteCount: 64 * 1_048_576)
        let destination = directory.appendingPathComponent("camera.mov.partial")
        let started = Date()
        _ = try await transfer(.init(source: source, destination: destination, offset: 0,
                                     byteCount: Int64(data.count), token: nil))
        let rate = Double(data.count) / 1_048_576 / Date().timeIntervalSince(started)
        print("Raw transfer loopback: \(Int(rate)) MB/s")
        XCTAssertGreaterThan(rate, 50)
    }

    #if os(macOS)
    func testUSBMuxPacketHeaderRoundTrip() throws {
        let payload = Data("<plist/>".utf8)
        let packet = USBMuxClient.encodePacket(payload: payload, tag: 42)
        let header = try XCTUnwrap(USBMuxClient.decodeHeader(packet.prefix(16)))
        XCTAssertEqual(header.length, 16 + payload.count)
        XCTAssertEqual(header.version, 1)
        XCTAssertEqual(header.type, 8)
        XCTAssertEqual(header.tag, 42)
        XCTAssertEqual(packet.dropFirst(16), payload)
    }

    func testReceiveWithChecksumComputesStreamingSHA256OnFullTransferOnly() async throws {
        let (source, data) = try makeSource(byteCount: 2 * 1_048_576 + 333)
        let expectedSHA256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()

        let fullDestination = directory.appendingPathComponent("full.partial")
        let server = RawFileTransferServer()
        defer { server.stop() }
        let port = try await server.start()

        let serverOutcomeExpectation = expectation(description: "server finished")
        var serverSHA256: String?
        server.onFinished = { _, outcome in
            if case .sent(_, let sha256) = outcome {
                serverSHA256 = sha256
            }
            serverOutcomeExpectation.fulfill()
        }

        let token = server.offer(.init(fileURL: source, offset: 0))
        let result = try await RawFileTransferClient.receiveWithChecksum(.init(
            host: "127.0.0.1", port: port, token: token, destinationURL: fullDestination,
            offset: 0, byteCount: Int64(data.count), onProgress: { _ in }
        ))
        await fulfillment(of: [serverOutcomeExpectation], timeout: 5)

        XCTAssertEqual(result.byteCount, Int64(data.count))
        XCTAssertEqual(result.sha256, expectedSHA256)
        XCTAssertEqual(serverSHA256, expectedSHA256)

        // Resumed transfer (`offset > 0`) should return nil for streaming SHA-256 and preserve bytes.
        let resumeDestination = directory.appendingPathComponent("resume.partial")
        let offset = 512_000
        try data.prefix(offset).write(to: resumeDestination)
        server.onFinished = nil
        let resumeToken = server.offer(.init(fileURL: source, offset: Int64(offset)))
        let resumeResult = try await RawFileTransferClient.receiveWithChecksum(.init(
            host: "127.0.0.1", port: port, token: resumeToken, destinationURL: resumeDestination,
            offset: Int64(offset), byteCount: Int64(data.count), onProgress: { _ in }
        ))
        XCTAssertEqual(resumeResult.byteCount, Int64(data.count))
        XCTAssertNil(resumeResult.sha256)
        XCTAssertEqual(try Data(contentsOf: resumeDestination), data)
    }

    func testCancellingAndReleasingUSBConnectionKeepsDescriptorUntilReaderStops() throws {
        var sockets: [Int32] = [-1, -1]
        try XCTSkipUnless(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
        defer { Darwin.close(sockets[1]) }
        let queue = DispatchQueue(label: "test.usb.reader")
        queue.suspend()
        defer { queue.resume() }
        var link: JSONFrameConnection? = JSONFrameConnection(usbFileDescriptor: sockets[0], queue: queue)
        link?.start()
        link?.cancel()
        link = nil
        XCTAssertNotEqual(Darwin.fcntl(sockets[0], F_GETFD), -1)
    }

    func testUSBFileDescriptorJSONFrameConnectionRoundTrip() async throws {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)

        let left = JSONFrameConnection(usbFileDescriptor: fds[0])
        let right = JSONFrameConnection(usbFileDescriptor: fds[1])
        defer {
            left.cancel()
            right.cancel()
        }
        XCTAssertTrue(left.isUSBWired)

        let received = expectation(description: "received JSON frame over socket fd")
        var payload: String?
        right.onFrameReceived = { data in
            payload = try? JSONMessageCodec.decode([String: String].self, from: data)["ping"]
            received.fulfill()
        }
        left.start()
        right.start()
        left.send(["ping": "usb-c"])

        await fulfillment(of: [received], timeout: 3)
        XCTAssertEqual(payload, "usb-c")
    }
    #endif
}
