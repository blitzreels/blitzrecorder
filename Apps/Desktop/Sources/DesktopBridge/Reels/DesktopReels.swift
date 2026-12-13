import Foundation

final class DesktopReels: @unchecked Sendable {
    static let shared = DesktopReels(
        connection: ReelsConnection(service: ReelsNetwork(), vault: SystemReelsSecrets(), openURL: ReelsCallback.open),
        receipts: .init(folder: SpeechModels.storage.deletingLastPathComponent().appendingPathComponent("BlitzReels/Uploads"))
    )

    private let connection: ReelsConnection
    private let receipts: ReelsReceiptStore
    private let queue = DispatchQueue(label: "BlitzRecorder.BlitzReels", qos: .userInitiated)
    private let access = NSLock()
    private var running = false
    private var cancelled = false
    private var account: Fields?
    private var remembered = false
    private var phase = "idle"
    private var message = ""
    private var progress = 0.0
    private var result: URL?
    private var operation = ""
    private var job = ""

    init(connection: ReelsConnection, receipts: ReelsReceiptStore) {
        self.connection = connection
        self.receipts = receipts
    }

    private func view() -> Fields {
        var fields: Fields = ["phase": phase, "busy": running, "message": message,
                              "operation": operation, "progress": progress, "remembered": remembered, "job": job]
        fields["account"] = account
        fields["url"] = result?.absoluteString
        return fields
    }

    private func stopping() -> Bool {
        access.lock()
        defer { access.unlock() }
        return cancelled
    }

    private func update(_ text: String, _ amount: Double) {
        access.lock()
        defer { access.unlock() }
        message = cancelled ? "Cancelling…" : text
        progress = amount
    }

    private func execute(_ input: Data) {
        var next = "idle"
        var status = ""
        var link: URL?
        do {
            guard let request = try JSONSerialization.jsonObject(with: input) as? Fields else {
                throw DesktopError.invalid("Could not read the BlitzReels request.")
            }
            if stopping() { throw CancellationError() }
            switch request["action"] as? String {
            case "restore", "connect":
                let interactive = request["action"] as? String == "connect"
                try connection.connect(interactive: interactive, preferred: request["workspace"] as? String, cancelled: stopping)
            case "disconnect":
                try connection.disconnect()
            case "send":
                guard let workspace = request["workspace"] as? String else {
                    throw DesktopError.invalid("Choose a workspace before sending.")
                }
                let destination = try ReelsDestination(connection: connection, workspace: workspace)
                let package = try ReelsPackage(request)
                if !package.finished && request["confirmedOriginals"] as? Bool != true {
                    throw DesktopError.invalid("Review the original tracks before sending them.")
                }
                let delivery = ReelsDelivery(connection: connection, destination: destination, receipts: receipts,
                                             cancelled: stopping, progress: update)
                link = try delivery.run(package)
                status = package.finished ? "Your video is ready in BlitzReels." : "Your editable project is ready in BlitzReels."
                next = "sent"
            default: throw DesktopError.invalid("Unknown BlitzReels operation.")
            }
        } catch is CancellationError {
            next = "cancelled"
            status = "Cancelled"
        } catch {
            next = "failed"
            status = (error as? LocalizedError)?.errorDescription ?? "Couldn’t complete the transfer. Check the recording and try again."
        }
        access.lock()
        account = connection.account?.publicFields
        remembered = connection.remembered
        running = false
        phase = next
        message = status
        result = link
        access.unlock()
    }

    func handle(_ request: Fields) throws -> Fields {
        if request["action"] as? String == "plan" {
            let plan = try ReelsPackage(request)
            let files: [Fields] = plan.assets.map { ["label": $0.label, "role": $0.role, "bytes": $0.bytes] }
            return ["tracks": files, "scenes": plan.video.count, "transcript": plan.transcript != nil]
        }
        access.lock()
        defer { access.unlock() }
        let action = request["action"] as? String ?? ""
        switch action {
        case "status": return view()
        case "cancel":
            if running && (request["job"] as? String) == job {
                cancelled = true
                message = "Cancelling…"
            }
        case "open":
            guard let result else { throw DesktopError.invalid("Send this recording to BlitzReels first.") }
            try connection.openURL(result)
        case "select":
            guard !running, let id = request["workspace"] as? String else {
                throw DesktopError.invalid("Wait for the current transfer before changing workspaces.")
            }
            try connection.choose(id)
            account = connection.account?.publicFields
            phase = "idle"
            result = nil
            message = ""
        case "restore", "connect", "disconnect", "send":
            guard !running else { throw DesktopError.invalid("A BlitzReels request is already in progress.") }
            let data = try JSONSerialization.data(withJSONObject: request)
            cancelled = false
            running = true
            operation = action
            job = UUID().uuidString
            result = nil
            progress = 0
            phase = "working"
            switch action {
            case "disconnect": message = "Disconnecting…"
            case "connect": message = "Continue sign-in in your browser."
            case "restore": message = "Checking your BlitzReels account…"
            default: message = "Preparing this recording…"
            }
            queue.async { self.execute(data) }
        default: throw DesktopError.invalid("Unknown BlitzReels operation.")
        }
        return view()
    }
}
