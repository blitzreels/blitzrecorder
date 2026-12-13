import CCompanion
import Foundation
import XCTest
@testable import DesktopBridge

final class ReelsTestVault: ReelsSecrets {
    var item: ReelsRefresh?
    func restore() -> ReelsRefresh? { item }
    func store(_ access: ReelsRefresh) -> Bool { item = access; return true }
    func clear() -> Bool { item = nil; return true }
}

final class ReelsTestServer: ReelsTransport {
    let client = UUID().uuidString
    let workspace = UUID().uuidString
    let user = UUID().uuidString
    var callback: String?
    var challenge: String?
    var issued = 0
    var revoked = false
    var handler: ((ReelsRequest) throws -> Fields)?
    var put: ((ReelsUpload) throws -> Void)?
    var expired = false

    func fetch(_ request: ReelsRequest) throws -> Fields {
        if request.path.hasPrefix("api/blitzrecorder/") {
            XCTAssertEqual(request.token, "test_access_\(issued)")
        } else {
            XCTAssertNil(request.token)
        }
        switch request.path {
        case ".well-known/oauth-authorization-server":
            return ["authorization_endpoint": "https://example.supabase.co/auth/v1/oauth/authorize"]
        case "api/oauth/register":
            let redirects = try XCTUnwrap(request.body?["redirect_uris"] as? [String])
            XCTAssertEqual(redirects.count, 1)
            callback = redirects[0]
            XCTAssertEqual(request.body?["token_endpoint_auth_method"] as? String, "none")
            return ["client_id": client]
        case "api/oauth/token":
            XCTAssertEqual(request.body?["client_id"] as? String, client)
            if let code = request.body?["code"] as? String {
                XCTAssertEqual(code, "from-browser")
                XCTAssertEqual(request.body?["redirect_uri"] as? String, callback)
                let verifier = try XCTUnwrap(request.body?["code_verifier"] as? String)
                XCTAssertEqual(ReelsDigest.encode(try ReelsDigest.sha256(Data(verifier.utf8))), challenge)
            } else {
                XCTAssertEqual(request.body?["refresh_token"] as? String, "test_refresh_\(issued)")
            }
            issued += 1
            return ["access_token": "test_access_\(issued)", "refresh_token": "test_refresh_\(issued)", "expires_in": 3600.0]
        case "api/blitzrecorder/connection":
            if expired {
                expired = false
                throw ReelsServiceError(code: "invalid_token", status: 401, message: "Expired")
            }
            return ["user": ["id": user, "email": "tester@example.com"], "default_workspace_id": workspace,
                    "workspaces": [["id": workspace, "name": "Test space", "plan": "Creator"]]]
        case "api/blitzrecorder/connection/revoke":
            XCTAssertEqual(request.body?["client_id"] as? String, client)
            revoked = true
            return ["ok": true]
        default:
            guard let handler else { throw DesktopError.invalid("Unexpected request") }
            return try handler(request)
        }
    }

    func upload(_ file: ReelsUpload) throws {
        guard let put else { throw DesktopError.invalid("Unexpected upload") }
        try put(file)
    }

    func open(_ url: URL) throws {
        let options = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let values = Dictionary(uniqueKeysWithValues: options.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(values["redirect_uri"], callback)
        XCTAssertEqual(values["code_challenge_method"], "S256")
        XCTAssertNil(values["code_verifier"])
        challenge = values["code_challenge"]
        let address = try XCTUnwrap(callback.flatMap(URL.init(string:)))
        let port = UInt16(try XCTUnwrap(address.port))
        let state = try XCTUnwrap(values["state"])
        XCTAssertEqual(address.host, "127.0.0.1")
        for value in ["unrelated-browser", state] {
            let client = try XCTUnwrap(br_phone_network("127.0.0.1", port, 1200))
            defer { br_phone_close(client) }
            let request = "GET /oauth/callback?state=\(value)&code=from-browser HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n"
            XCTAssertEqual(br_phone_send(client, Array(request.utf8), request.utf8.count), 1)
        }
    }
}

final class ReelsTests: XCTestCase {
    func testRealBrowserCallbackRefreshAndRevokeWithNoRemoteService() throws {
        let service = ReelsTestServer()
        let vault = ReelsTestVault()
        let connection = ReelsConnection(service: service, vault: vault, openURL: service.open)
        try connection.connect(interactive: false, preferred: nil, cancelled: { false })
        XCTAssertNil(connection.account)
        try connection.connect(interactive: true, preferred: nil, cancelled: { false })
        XCTAssertEqual(connection.account?.selected, service.workspace)
        XCTAssertEqual(service.issued, 1)
        XCTAssertEqual(vault.item?.token, "test_refresh_1")
        let fields = try JSONSerialization.data(withJSONObject: XCTUnwrap(connection.account?.publicFields))
        XCTAssertFalse(String(decoding: fields, as: UTF8.self).contains("test_access"))
        XCTAssertThrowsError(try connection.choose("other"))
        let restored = ReelsConnection(service: service, vault: vault, openURL: { _ in XCTFail("Unneeded sign-in") })
        service.expired = true
        try restored.connect(interactive: false, preferred: service.workspace, cancelled: { false })
        XCTAssertEqual(service.issued, 3)
        XCTAssertEqual(vault.item?.token, "test_refresh_3")
        try restored.disconnect()
        XCTAssertTrue(service.revoked)
        XCTAssertNil(vault.item)
        XCTAssertNil(restored.account)
    }

    func testRejectsWrongBrowserAndExpiredOrDuplicateCallbacks() throws {
        let proof = ReelsProof(state: "expected", verifier: "verifier", port: 13112)
        func reply(_ query: String) -> ReelsProof.Answer {
            proof.parse("GET /oauth/callback?\(query) HTTP/1.1\r\nHost: 127.0.0.1:13112")
        }
        XCTAssertEqual(reply("state=wrong&code=a"), .unrelated)
        XCTAssertEqual(reply("state=expected&state=expected&code=a"), .unrelated)
        XCTAssertEqual(reply("state=expected&error=access_denied"), .rejected)
        XCTAssertEqual(reply("state=expected&code=ok%2B1"), .code("ok+1"))
        XCTAssertEqual(proof.parse("GET /oauth/callback?state=expected&code=a HTTP/1.1\r\nHost: elsewhere"), .unrelated)
        let callback = try ReelsCallback()
        XCTAssertThrowsError(try callback.wait(isCancelled: { true })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertFalse(ReelsNetwork.canUpload(URL(string: "https://example.com/asset")!))
        XCTAssertFalse(ReelsNetwork.canUpload(URL(string: "http://bucket.r2.cloudflarestorage.com/storage")!))
        XCTAssertTrue(ReelsNetwork.canUpload(URL(string: "https://bucket.r2.cloudflarestorage.com/storage")!))
    }

    func testRFC7636Challenge() throws {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let challenge = ReelsDigest.encode(try ReelsDigest.sha256(Data(verifier.utf8)))
        XCTAssertEqual(challenge, "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }
}
