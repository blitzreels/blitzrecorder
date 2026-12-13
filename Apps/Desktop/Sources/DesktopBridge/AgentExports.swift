import Foundation

final class AgentExports: @unchecked Sendable {
    private struct Job {
        let id: String
        let destination: URL
        let projects: [DesktopAgent.Project]
        var status = "queued"
        var next = 0
        var current: String?
        var completed: [Fields] = []
        var failed: [Fields] = []

        var response: Fields {
            var result: Fields = ["jobID": id, "jobId": id, "status": status, "outputDirectory": destination.path,
                                  "projectCount": projects.count, "pendingProjectIDs": projects.dropFirst(next).map(\.id),
                                  "completed": completed, "failed": failed]
            result["currentProjectID"] = current
            return result
        }
    }

    private let renderer: AgentRenderer
    private let lock = NSLock()
    private let group = DispatchGroup()
    private let queue = DispatchQueue(label: "BlitzRecorder.agent.exports")
    private var active = false
    private var history: [String] = []
    private var results: [String: Fields] = [:]

    init(_ renderer: AgentRenderer) { self.renderer = renderer }

    func wait() { group.wait() }

    func status(_ arguments: Fields) throws -> Fields {
        lock.lock()
        defer { lock.unlock() }
        guard let key = arguments["jobId"] as? String, let data = results[key.uppercased()] else {
            throw DesktopError.invalid("Use an export job ID returned by this connection.")
        }
        return data
    }

    func start(_ request: (arguments: Fields, projects: [DesktopAgent.Project])) throws -> Fields {
        let args = request.arguments
        guard Set(args.keys).isSubset(of: ["projectIds", "outputDirectory"]),
              let ids = args["projectIds"] as? [String], !ids.isEmpty,
              args["outputDirectory"] == nil || args["outputDirectory"] is String else {
            throw DesktopError.invalid("Select projects and an optional export folder.")
        }
        let destination = try AgentRenderer.destination((renderer.root, args["outputDirectory"] as? String))
        var seen = Set<String>()
        let indexed = Dictionary(grouping: request.projects, by: { $0.id.lowercased() })
        let selected = try ids.compactMap { id -> DesktopAgent.Project? in
            guard seen.insert(id.lowercased()).inserted else { return nil }
            guard let matches = indexed[id.lowercased()], matches.count == 1, let project = matches.first else {
                throw DesktopError.invalid("Every project ID must match one available recording.")
            }
            return project
        }
        let job = Job(id: UUID().uuidString, destination: destination, projects: selected)
        let response = job.response
        lock.lock()
        defer { lock.unlock() }
        guard !active else { throw DesktopError.invalid("An export is already running. Check export_status first.") }
        active = true
        history.append(job.id)
        if history.count > 128 { results.removeValue(forKey: history.removeFirst()) }
        results[job.id] = response
        queue.async(group: group) { [self] in run(job) }
        return response
    }

    private func publish(_ job: Job) {
        lock.lock()
        defer { lock.unlock() }
        results[job.id] = job.response
        active = job.status == "running"
    }

    private func run(_ queued: Job) {
        var job = queued
        job.status = "running"
        for project in queued.projects {
            job.current = project.id
            job.next += 1
            publish(job)
            var info: Fields = ["projectID": project.id, "title": project.take.title]
            do {
                let url = try renderer.export(.init(directory: project.directory, revision: project.revision,
                                                    destination: job.destination, title: project.take.title))
                info["path"] = url.path
                job.completed.append(info)
            } catch {
                info["error"] = error.localizedDescription
                job.failed.append(info)
            }
        }
        job.current = nil
        job.status = job.failed.isEmpty ? "completed" : "completed_with_errors"
        publish(job)
    }

    static var tools: [Fields] {
        let projects: Fields = ["type": "array", "minItems": 1, "items": ["type": "string"]]
        let folder: Fields = ["type": "string", "description": "Absolute path to an existing folder in this library."]
        let start: Fields = ["type": "object", "properties": ["projectIds": projects, "outputDirectory": folder],
                             "required": ["projectIds"], "additionalProperties": false]
        let status: Fields = ["type": "object", "properties": ["jobId": ["type": "string"]],
                              "required": ["jobId"], "additionalProperties": false]
        return [
            ["name": "projects_export_as_is",
             "description": "Queue local MP4 exports of the saved edits. Check export_status with the returned jobID.",
             "inputSchema": start, "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false]],
            ["name": "export_status", "description": "Check the queue, finished MP4 paths and any errors.",
             "inputSchema": status, "annotations": ["readOnlyHint": true, "destructiveHint": false, "openWorldHint": false]]
        ]
    }
}
