import CModelDigest
import Foundation

struct ReelsDestination {
    let user: String
    let workspace: String
    let client: String

    init(connection: ReelsConnection, workspace: String) throws {
        guard let account = connection.account, account.selected == workspace, let client = connection.clientID else {
            throw DesktopError.invalid("Confirm the BlitzReels workspace before sending.")
        }
        user = account.id
        self.workspace = workspace
        self.client = client
    }

    func key(_ fields: Fields) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: [user, workspace, client, fields], options: [.sortedKeys, .withoutEscapingSlashes])
        return "recorder-" + ReelsDigest.encode(try ReelsDigest.sha256(data))
    }

    func videoURL(_ id: String) -> URL {
        var url = URLComponents(url: ReelsNetwork.origin.appendingPathComponent("dashboard/create"), resolvingAgainstBaseURL: false)!
        url.queryItems = [.init(name: "mode", value: "video"), .init(name: "source", value: "blitzrecorder"),
                          .init(name: "asset", value: id), .init(name: "org", value: workspace)]
        return url.url!
    }
}

struct ReelsReceipt: Codable {
    let key: String
    var storage: String?
    var asset: String?
}

struct ReelsReceiptStore {
    let folder: URL

    func read(_ key: String) throws -> ReelsReceipt? {
        let url = folder.appendingPathComponent(key + ".json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= 8192 else { return nil }
        let record = try JSONDecoder().decode(ReelsReceipt.self, from: Data(contentsOf: url))
        guard record.key.hasPrefix("recorder-"), record.key.utf8.count <= 100,
              record.key.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(.init(charactersIn: "-_")).contains($0) })
        else { return nil }
        return record
    }

    func write(_ item: ReelsReceipt, for key: String) throws {
        let url = folder.appendingPathComponent(key + ".json")
        #if os(Windows)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #else
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        #endif
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw DesktopError.invalid("Could not save your BlitzReels upload progress.")
        }
        try JSONEncoder().encode(item).write(to: url, options: .atomic)
    }
}

struct ReelsDelivery {
    let connection: ReelsConnection
    let destination: ReelsDestination
    let receipts: ReelsReceiptStore
    let cancelled: () -> Bool
    let progress: (String, Double) -> Void

    private func check() throws {
        if cancelled() { throw CancellationError() }
    }

    private func send(_ asset: ReelsAsset, folder: URL, update: @escaping (Double) -> Void) throws -> String {
        try check()
        let file = try asset.materialize(folder: folder, cancelled: cancelled)
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        var bytes = [UInt8](repeating: 0, count: 32)
        guard let size = (attrs[.size] as? NSNumber)?.intValue, (1...5368709120).contains(size),
              br_media_sha256(file.path, &bytes) == 1 else {
            throw DesktopError.invalid("Check the original file and make sure it’s no larger than 5 GB.")
        }
        let content = ReelsDigest.encode(Data(bytes))
        var body: Fields = ["organization_id": destination.workspace, "file_name": asset.name,
                            "content_type": asset.contentType, "file_size_bytes": size]
        let hash = try destination.key(["digest": content, "request": body])
        var receipt = try receipts.read(hash) ?? .init(key: hash)
        try check()
        if let id = receipt.asset, UUID(uuidString: id) != nil {
            do {
                let info = try connection.send(path: "media/\(id)?organization_id=\(destination.workspace)")
                if info["id"] as? String == id { update(1); return id }
            } catch let error as ReelsServiceError where error.status == 404 {
                receipt = .init(key: "recorder-" + UUID().uuidString)
                try receipts.write(receipt, for: hash)
            }
        }
        if receipt.storage == nil {
            let item = try connection.send(path: "media/upload/init", body: body, key: receipt.key)
            guard let raw = item["upload_url"] as? String, let url = URL(string: raw), ReelsNetwork.canUpload(url),
                  let storage = item["storage_key"] as? String, !storage.isEmpty, storage.count <= 1024 else {
                throw DesktopError.invalid("BlitzReels did not provide a valid upload destination.")
            }
            try check()
            try asset.unchanged()
            try connection.service.upload(.init(url: url, source: file, size: size, type: asset.contentType,
                                                progress: update, cancelled: cancelled))
            try asset.unchanged()
            receipt.storage = storage
            try receipts.write(receipt, for: hash)
        }
        body["storage_key"] = receipt.storage
        try check()
        let saved: Fields
        do {
            saved = try connection.send(path: "media/upload/finalize", body: body, key: receipt.key)
        } catch let error as ReelsServiceError where [404, 422].contains(error.status) {
            receipt.storage = nil
            try receipts.write(receipt, for: hash)
            throw error
        }
        guard let id = saved["id"] as? String, UUID(uuidString: id) != nil else {
            throw DesktopError.invalid("BlitzReels did not confirm the upload. Retry to finish saving.")
        }
        receipt.asset = id
        receipt.storage = nil
        try receipts.write(receipt, for: hash)
        return id
    }

    func run(_ package: ReelsPackage) throws -> URL {
        try check()
        try package.validate()
        let scratch = try LiveTool.scratch()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let total = Double(max(1, package.assets.reduce(0) { $0 + $1.bytes }))
        var mapped: [String: String] = [:]
        var finished = 0.0
        for asset in package.assets {
            try package.validate()
            let step = Double(asset.bytes)
            let prefix = finished
            progress("Preparing \(asset.label)…", prefix / total)
            let id = try send(asset, folder: scratch) { part in
                progress("Uploading \(asset.label)…", (prefix + part * step) / total)
            }
            mapped[asset.role] = id
            finished += step
        }
        if package.finished, let id = mapped["video"] { return destination.videoURL(id) }
        try check()
        try package.validate()
        progress("Creating editable project…", 1)
        let manifest = try package.manifest(organization: destination.workspace, ids: mapped)
        let response = try connection.send(path: "projects/handoff", body: manifest, key: destination.key(manifest))
        guard let id = response["project_id"] as? String, UUID(uuidString: id) != nil else {
            throw DesktopError.invalid("BlitzReels did not return the saved project. Retry to finish sending.")
        }
        return ReelsNetwork.origin.appendingPathComponent("dashboard/projects/\(id)")
    }
}
