import Foundation

struct ProjectLibraryFilters: Equatable {
    enum Recorded: String, CaseIterable {
        case any = "Any date", today = "Today", week = "Last 7 days", month = "Last 30 days"
    }

    enum Duration: String, CaseIterable {
        case any = "Any duration", short = "Under 1 minute", medium = "1–10 minutes"
        case long = "10–60 minutes", hour = "1 hour or longer"

        func matches(_ seconds: Double?) -> Bool {
            if self == .any { return true }
            guard let seconds, seconds.isFinite, seconds >= 0 else { return false }
            switch self {
            case .any: return true
            case .short: return seconds < 60
            case .medium: return seconds >= 60 && seconds < 600
            case .long: return seconds >= 600 && seconds < 3_600
            case .hour: return seconds >= 3_600
            }
        }
    }

    enum Quality: String, CaseIterable {
        case any = "Any quality", hd = "720p or higher", fullHD = "1080p or higher"
        case qhd = "1440p or higher", ultraHD = "4K or higher"

        var minimumPixels: Int {
            switch self {
            case .any: 0
            case .hd: 720
            case .fullHD: 1080
            case .qhd: 1440
            case .ultraHD: 2160
            }
        }
    }

    enum Source: String, CaseIterable {
        case any = "Any source", screen = "Screen", camera = "Camera", audio = "Audio only"
    }

    enum Transcript: String, CaseIterable {
        case any = "Any transcript status", ready = "Transcript ready", missing = "No transcript yet"
    }

    enum Sort: String, CaseIterable {
        case newest = "Newest first", oldest = "Oldest first", longest = "Longest first"
        case shortest = "Shortest first", largest = "Largest first", title = "Title A–Z"

        var isChronological: Bool { self == .newest || self == .oldest }
    }

    var recorded: Recorded = .any
    var duration: Duration = .any
    var quality: Quality = .any
    var source: Source = .any
    var transcript: Transcript = .any
    var sort: Sort = .newest

    var activeCount: Int {
        [recorded != .any, duration != .any, quality != .any, source != .any, transcript != .any]
            .filter { $0 }.count
    }

    struct Request {
        let projects: [RecordingProjectHistory.Entry]
        let metadata: [UUID: ProjectLibraryMetadata]
        let transcriptReadyIDs: Set<UUID>
        let now: Date
        let calendar: Calendar
    }

    func apply(_ request: Request) -> [RecordingProjectHistory.Entry] {
        let days: Int? = switch recorded {
        case .any: nil
        case .today: 0
        case .week: -6
        case .month: -29
        }
        let cutoff = days.flatMap {
            request.calendar.date(byAdding: .day, value: $0, to: request.calendar.startOfDay(for: request.now))
        }
        let matches = request.projects.filter { project in
            let metadata = request.metadata[project.id]
            if let cutoff, project.recordedAt < cutoff { return false }
            guard duration.matches(metadata?.durationSeconds) else { return false }
            if quality != .any, (metadata?.videoQuality?.shortEdge ?? 0) < quality.minimumPixels { return false }
            let roles = metadata?.sourceRoles ?? []
            switch source {
            case .any: break
            case .screen: if !roles.contains("screen") { return false }
            case .camera: if !roles.contains("camera") { return false }
            case .audio:
                if !roles.isDisjoint(with: ["screen", "camera"])
                    || roles.isDisjoint(with: ["microphone", "systemAudio"]) { return false }
            }
            let ready = request.transcriptReadyIDs.contains(project.id)
            return transcript == .any || (transcript == .ready ? ready : !ready)
        }
        return matches.sorted { lhs, rhs in
            switch sort {
            case .newest, .oldest:
                if lhs.recordedAt != rhs.recordedAt {
                    return sort == .newest ? lhs.recordedAt > rhs.recordedAt : lhs.recordedAt < rhs.recordedAt
                }
            case .longest, .shortest:
                if let order = Self.order(.init(
                    left: request.metadata[lhs.id]?.durationSeconds, right: request.metadata[rhs.id]?.durationSeconds,
                    isDescending: sort == .longest
                )) { return order }
            case .largest:
                if let order = Self.order(.init(
                    left: request.metadata[lhs.id]?.sizeBytes, right: request.metadata[rhs.id]?.sizeBytes,
                    isDescending: true
                )) { return order }
            case .title:
                let order = lhs.displayTitle.localizedStandardCompare(rhs.displayTitle)
                if order != .orderedSame { return order == .orderedAscending }
            }
            if lhs.recordedAt != rhs.recordedAt { return lhs.recordedAt > rhs.recordedAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private struct Pair<Value: Comparable> {
        let left: Value?
        let right: Value?
        let isDescending: Bool
    }

    /// Whether the left recording comes first, or nil when they are level. Unknown values go last.
    private static func order<Value>(_ pair: Pair<Value>) -> Bool? {
        guard let left = pair.left, let right = pair.right else {
            return (pair.left == nil) == (pair.right == nil) ? nil : pair.left != nil
        }
        guard left != right else { return nil }
        return pair.isDescending ? left > right : left < right
    }
}

enum ProjectLibraryDayGroups {
    struct Request {
        let projects: [RecordingProjectHistory.Entry]
        let groupsByDay: Bool
        let now: Date
        let calendar: Calendar
    }

    struct Group {
        let title: String
        let groupsByDay: Bool
        let projects: [RecordingProjectHistory.Entry]
    }

    static func groups(_ request: Request) -> [Group] {
        guard request.groupsByDay else {
            return request.projects.isEmpty ? [] : [.init(title: "", groupsByDay: false, projects: request.projects)]
        }
        var groups: [(title: String, projects: [RecordingProjectHistory.Entry])] = []
        var lastDay: Date?
        for project in request.projects {
            let recordedAt = project.recordedAt
            if let lastDay, request.calendar.isDate(recordedAt, inSameDayAs: lastDay) {
                groups[groups.count - 1].projects.append(project)
                continue
            }
            lastDay = recordedAt
            let title = title(.init(date: recordedAt, now: request.now, calendar: request.calendar))
            if let last = groups.last, last.title == title {
                groups[groups.count - 1].projects.append(project)
            } else {
                groups.append((title, [project]))
            }
        }
        return groups.map { .init(title: $0.title, groupsByDay: true, projects: $0.projects) }
    }

    struct TitleRequest {
        let date: Date
        let now: Date
        let calendar: Calendar
    }

    static func title(_ request: TitleRequest) -> String {
        let calendar = request.calendar
        if calendar.isDate(request.date, inSameDayAs: request.now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: request.now),
           calendar.isDate(request.date, inSameDayAs: yesterday) { return "Yesterday" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: request.date),
                                           to: calendar.startOfDay(for: request.now)).day ?? 0
        if (2..<7).contains(days) { return request.date.formatted(.dateTime.weekday(.wide)) }
        let sameYear = calendar.component(.year, from: request.date) == calendar.component(.year, from: request.now)
        return sameYear ? request.date.formatted(.dateTime.day().month(.wide))
            : request.date.formatted(.dateTime.day().month(.wide).year())
    }
}

enum LibraryStage: String, CaseIterable {
    case all = "All"
    case recorded = "Recorded"
    case edited = "Edited"
    case exported = "Exported"
    case shared = "Shared"

    struct Status {
        let project: RecordingProjectHistory.Entry
        let revision: Int?
        let shared: Bool

        var exported: Bool { project.finalVideoPath != nil || project.exports?.isEmpty == false }
        var edited: Bool { (revision ?? 0) > 0 }
        var unfinished: Bool {
            guard edited else { return false }
            if !exported { return true }
            guard let records = project.exports, !records.isEmpty else { return false }
            return records.allSatisfy { ($0.editRevision ?? Int.max) < (revision ?? 0) }
        }
    }

    func matches(_ status: Status) -> Bool {
        switch self {
        case .all: true
        case .recorded: status.revision == 0 && !status.exported
        case .edited: status.edited
        case .exported: status.exported
        case .shared: status.shared
        }
    }
}

enum LibraryDisplay: String, CaseIterable {
    case list = "List", grid = "Grid"
}
