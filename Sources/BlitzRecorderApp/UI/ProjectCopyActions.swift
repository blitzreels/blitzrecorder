import Foundation

/// Copy the project folder and the newest exported video, on the library page and in the editor alike.
@MainActor
enum ProjectCopyActions {
    struct Request {
        let projectFolder: String
        let exportedVideos: [ProjectAIPrompt.ExportedVideo]
    }

    static func entries(_ request: Request) -> [BlitzMenuEntry] {
        var entries: [BlitzMenuEntry] = [
            .item(.init(title: "Copy path", subtitle: "Copy the project folder path: \(request.projectFolder)",
                        systemImage: BlitzSymbols.copyLink,
                        action: { BlitzClipboard.copyInBackground(request.projectFolder) }))
        ]
        if let video = request.exportedVideos.first {
            entries.append(.item(.init(title: "Copy video path", subtitle: "Copy the newest exported video path: \(video.path)",
                                       systemImage: BlitzSymbols.copyLink,
                                       action: { BlitzClipboard.copyInBackground(video.path) })))
        }
        return entries
    }
}
