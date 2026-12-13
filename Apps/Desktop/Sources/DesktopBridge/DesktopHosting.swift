import Foundation

final class DesktopHosting: @unchecked Sendable {
    static let shared = DesktopHosting(transport: HostingNetwork())
    private let origin = URL(string: "https://blitzrecorder.com")!
    private let transport: HostingTransport
    private let gate = NSLock()
    private var challenge: String?
    private var token: String?
    private var account: Fields = ["signedIn": false]
    private var uploading: Upload?

    init(transport: HostingTransport) {
        self.transport = transport
    }

    struct Upload {
        let file: Export
        let id: String
        let size: Int
        let count: Int
        var sent: Set<Int>

        func expected(_ number: Int) -> Int { min(size, file.bytes - (number - 1) * size) }

        var progress: Fields {
            ["id": id, "bytes": file.bytes, "uploaded": sent.reduce(0) { $0 + expected($1) },
             "next": (1...count).first { !sent.contains($0) } ?? 0, "status": "uploading"]
        }
    }

    struct Export: Equatable {
        let url: URL
        let bytes: Int
        let modified: Date

        init(_ request: Fields) throws {
            guard let directory = request["directory"] as? String, !directory.isEmpty,
                  let name = request["name"] as? String,
                  name.range(of: #"^export(?:-[0-9]+|-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}-[a-f0-9]{4})?\.(?:mp4|mov|m4v)$"#, options: .regularExpression) != nil else {
                throw DesktopError.invalid("Choose a video exported by BlitzRecorder.")
            }
            let folder = URL(fileURLWithPath: directory, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
            url = folder.appendingPathComponent(name)
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  let length = attrs[.size] as? NSNumber, length.intValue >= 16,
                  let date = attrs[.modificationDate] as? Date else {
                throw DesktopError.invalid("This export is unavailable. Export the video again.")
            }
            bytes = length.intValue
            modified = date
        }

        func read(_ range: Range<Int>) throws -> Data {
            let current = try Export(["directory": url.deletingLastPathComponent().path, "name": url.lastPathComponent])
            guard current == self else { throw DesktopError.invalid("The video changed during upload. Export it again.") }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(range.lowerBound))
            guard let data = try handle.read(upToCount: range.count), data.count == range.count else {
                throw DesktopError.invalid("Couldn’t read this part of the export.")
            }
            return data
        }
    }

    private struct API {
        let route: String
        var body: Fields? = nil
        var delete = false
        var authenticated = true
    }

    private func send(_ api: API) throws -> Fields {
        if api.authenticated && token == nil { throw DesktopError.invalid("Sign in to share recordings.") }
        let url = origin.appendingPathComponent("api/hosting").appendingPathComponent(api.route)
        let request = HostingRequest(url: url, method: api.delete ? "DELETE" : api.body == nil ? "GET" : "POST",
                                     token: api.authenticated ? token : nil,
                                     body: try api.body.map { try JSONSerialization.data(withJSONObject: $0) }, isPart: false)
        let response = try transport.send(request)
        let data = (try? JSONSerialization.jsonObject(with: response.data) as? Fields) ?? [:]
        guard (200...299).contains(response.status) else {
            if api.authenticated && response.status == 401 { reset() }
            throw DesktopError.invalid(data["error"] as? String ?? "Sharing failed. Try again.")
        }
        return data
    }

    private func reset() {
        account = ["signedIn": false]
        challenge = nil
        token = nil
        uploading = nil
    }

    private func identifier(_ data: Fields) throws -> String {
        guard let id = data["id"] as? String, UUID(uuidString: id) != nil else {
            throw DesktopError.invalid("This shared video is unavailable.")
        }
        return id
    }

    private func video(_ data: Fields) throws -> Fields {
        let id = try identifier(data)
        var item = data.filter { ["title", "status", "duration", "bytes", "error", "listed", "progress"].contains($0.key) }
        item["id"] = id
        if let path = data["sharePath"] as? String {
            guard path.range(of: #"^/s/[A-Za-z0-9_-]{24}$"#, options: .regularExpression) != nil else {
                throw DesktopError.invalid("Invalid sharing link.")
            }
            item["url"] = origin.appendingPathComponent(String(path.dropFirst())).absoluteString
        }
        return item
    }

    private func begin(_ args: Fields) throws -> Fields {
        let file = try Export(args)
        guard file.url.pathExtension == "mp4" else {
            throw DesktopError.invalid("Use an MP4 export for a watch link.")
        }
        guard let title = args["title"] as? String, !title.isEmpty,
              let duration = args["duration"] as? Double, duration > 0,
              let key = args["requestKey"] as? String, key.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil,
              args["bytes"] as? Int == file.bytes,
              let stamp = args["modified"] as? Double, abs(stamp - file.modified.timeIntervalSince1970) < 0.001 else {
            throw DesktopError.invalid("The export changed. Choose the latest video to share.")
        }
        let body: Fields = ["title": String(title.prefix(160)), "duration": duration,
                            "bytes": file.bytes, "contentType": "video/mp4", "requestKey": key]
        let created = try send(.init(route: "assets", body: body))
        let id = try identifier(created)
        uploading = nil
        guard created["status"] as? String == "uploading" else { return try video(created) }
        guard let part = created["partBytes"] as? Int, (1...64 * 1024 * 1024).contains(part),
              let count = created["parts"] as? Int, count == (file.bytes - 1) / part + 1, (1...10000).contains(count) else {
            throw DesktopError.invalid("Invalid video upload settings.")
        }
        let state = try send(.init(route: "assets/\(id)"))
        var upload = Upload(file: file, id: id, size: part, count: count, sent: [])
        for item in state["uploadedParts"] as? [Fields] ?? [] {
            if let number = item["number"] as? Int, (1...count).contains(number),
               item["bytes"] as? Int == upload.expected(number) { upload.sent.insert(number) }
        }
        uploading = upload
        return upload.progress
    }

    private func advance(_ id: String) throws -> Fields {
        guard var upload = uploading, upload.id == id else { throw DesktopError.invalid("Select the export again.") }
        guard let number = upload.progress["next"] as? Int, number > 0 else {
            let response = try send(.init(route: "assets/\(id)/complete", body: [:]))
            uploading = nil
            return try video(response)
        }
        let offset = (number - 1) * upload.size
        let data = try upload.file.read(offset..<(offset + upload.expected(number)))
        let part = try send(.init(route: "assets/\(id)/parts", body: ["number": number]))
        guard let target = part["url"] as? String, let url = URL(string: target), url.scheme == "https",
              url.host != nil, url.user == nil, url.password == nil else {
            throw DesktopError.invalid("Invalid video upload destination.")
        }
        let put = HostingRequest(url: url, method: "PUT", token: nil, body: data, isPart: true)
        guard (200...299).contains(try transport.send(put).status) else {
            throw DesktopError.invalid("The transfer was interrupted. Retry to resume from the last saved part.")
        }
        upload.sent.insert(number)
        uploading = upload
        return upload.progress
    }

    func handle(_ args: Fields) throws -> Fields {
        gate.lock()
        defer { gate.unlock() }
        switch args["action"] as? String {
        case "session":
            return account
        case "requestCode":
            guard let email = args["email"] as? String, !email.isEmpty else { throw DesktopError.invalid("Enter your email.") }
            let response = try send(.init(route: "sign-in/request", body: ["email": email], authenticated: false))
            guard let id = response["challenge"] as? String, !id.isEmpty else { throw DesktopError.invalid("Could not send code.") }
            challenge = id
            return ["email": response["email"] as? String ?? email]
        case "verify":
            guard let challenge, let code = args["code"] as? String, !code.isEmpty else { throw DesktopError.invalid("Enter the code.") }
            let result = try send(.init(route: "sign-in/verify", body: ["challenge": challenge, "code": code], authenticated: false))
            guard let credential = result["token"] as? String, !credential.isEmpty else { throw DesktopError.invalid("Sign in failed.") }
            token = credential
            self.challenge = nil
            account = ["signedIn": true, "active": result["active"] as? Bool ?? false, "email": result["email"] as? String ?? ""]
            return account
        case "disconnect":
            defer { reset() }
            _ = try send(.init(route: "disconnect", body: [:]))
            return ["signedIn": false]
        case "list":
            let library = try send(.init(route: "assets"))
            let assets = library["assets"] as? [Fields] ?? []
            return ["videos": try assets.filter { $0["status"] as? String != "revoked" }.map(video)]
        case "status":
            return try video(send(.init(route: "assets/\(try identifier(args))")))
        case "listing":
            guard let listed = args["listed"] as? Bool else { throw DesktopError.invalid("Choose a visibility setting.") }
            return try video(send(.init(route: "assets/\(try identifier(args))/listing", body: ["listed": listed])))
        case "revoke":
            _ = try send(.init(route: "assets/\(try identifier(args))", delete: true))
            return [:]
        case "begin":
            return try begin(args)
        case "advance":
            return try advance(identifier(args))
        case "cancel":
            uploading = nil
            return [:]
        default:
            throw DesktopError.invalid("Unsupported sharing action.")
        }
    }
}
