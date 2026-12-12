import Foundation
import XCTest
@testable import DesktopBridge

final class HostingTests: XCTestCase {
    final class Transport: HostingTransport {
        var requests: [HostingRequest] = []
        var replies: [HostingResponse] = []

        func enqueue(_ fields: Fields, status: Int = 200) throws {
            replies.append(HostingResponse(data: try JSONSerialization.data(withJSONObject: fields), status: status))
        }

        func send(_ request: HostingRequest) throws -> HostingResponse {
            requests.append(request)
            guard !replies.isEmpty else { throw DesktopError.invalid("Unexpected request") }
            return replies.removeFirst()
        }
    }

    private func signedIn(_ network: Transport) throws -> DesktopHosting {
        let client = DesktopHosting(transport: network)
        try network.enqueue(["challenge": "marker"])
        try network.enqueue(["token": "session-value", "active": true])
        _ = try client.handle(["action": "requestCode", "email": "editor@example.invalid"])
        let account = try client.handle(["action": "verify", "code": "000000"])
        XCTAssertNil(account["token"])
        XCTAssertTrue(account["signedIn"] as? Bool == true)
        XCTAssertNil(network.requests.first?.token)
        return client
    }

    func testResumedUploadReadsOnlyMissingBytesAndKeepsCredentialsPrivate() throws {
        let network = Transport()
        let client = try signedIn(network)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("export-2.mp4")
        let bytes = Data(0..<36)
        try bytes.write(to: file)
        let local = try DesktopHosting.Export(["directory": dir.path, "name": file.lastPathComponent])
        let id = UUID().uuidString
        try network.enqueue(["id": id, "status": "uploading", "parts": 2, "partBytes": 24])
        try network.enqueue(["id": id, "uploadedParts": [["number": 1, "bytes": 24]]])
        let result = try client.handle(["action": "begin", "title": "Quick demo", "directory": dir.path,
            "name": file.lastPathComponent, "modified": local.modified.timeIntervalSince1970, "bytes": 36,
            "duration": 12.5, "requestKey": String(repeating: "a", count: 64)])
        XCTAssertEqual(result["next"] as? Int, 2)
        XCTAssertEqual(result["uploaded"] as? Int, 24)
        try network.enqueue(["url": "https://storage.example.invalid/part"])
        try network.enqueue([:], status: 201)
        let done = try client.handle(["action": "advance", "id": id])
        XCTAssertEqual(done["uploaded"] as? Int, 36)
        XCTAssertEqual(network.requests.last?.body, Data(24..<36))
        XCTAssertEqual(network.requests.last?.method, "PUT")
        XCTAssertNil(network.requests.last?.token)
        let path = "/s/" + String(repeating: "a", count: 24)
        try network.enqueue(["id": id, "status": "ready", "sharePath": path])
        let final = try client.handle(["action": "advance", "id": id])
        XCTAssertEqual(final["url"] as? String, "https://blitzrecorder.com" + path)
        XCTAssertTrue(network.requests.last?.url.path.hasSuffix("/assets/\(id)/complete") == true)
        XCTAssertEqual(network.requests.last?.token, "session-value")
        XCTAssertTrue(network.replies.isEmpty)
    }

    func testRestrictsUploadsAndSignIn() throws {
        let network = Transport()
        let client = try signedIn(network)
        XCTAssertThrowsError(try client.handle(["action": "begin", "directory": "/tmp", "name": "../export.mp4"]))
        XCTAssertThrowsError(try client.handle(["action": "status", "id": "../account"]))
        XCTAssertEqual(network.requests.count, 2)
        try network.enqueue(["assets": [["id": UUID().uuidString, "sharePath": "http://example.invalid/"]]])
        XCTAssertThrowsError(try client.handle(["action": "list"]))
        try network.enqueue([:], status: 401)
        XCTAssertThrowsError(try client.handle(["action": "list"]))
        XCTAssertEqual(try client.handle(["action": "session"])["signedIn"] as? Bool, false)
        XCTAssertThrowsError(try client.handle(["action": "list"]))
        XCTAssertEqual(network.requests.count, 4)
    }
}
