import AppKit
import Foundation

struct DetectedAIClient: Identifiable, Equatable {
    let id: String
    let name: String
    let appURL: URL
    let bundleIdentifier: String?
    let isRecentlyConnected: Bool

    var subtitle: String {
        isRecentlyConnected
            ? "Connected via MCP · Copy prompt & open"
            : "Copy prompt & open"
    }

    @MainActor
    var icon: NSImage {
        let image = NSWorkspace.shared.icon(forFile: appURL.path)
        image.size = NSSize(width: 18, height: 18)
        return image
    }
}

enum DetectedAIClients {
    struct Candidate {
        let id: String
        let fallbackName: String
        let bundleIdentifiers: [String]
        let appNames: [String]
        let handshakeKeywords: [String]
    }

    static let knownCandidates: [Candidate] = [
        .init(
            id: "claude",
            fallbackName: "Claude",
            bundleIdentifiers: ["com.anthropic.claudefordesktop"],
            appNames: ["Claude.app"],
            handshakeKeywords: ["claude"]
        ),
        .init(
            id: "chatgpt",
            fallbackName: "ChatGPT",
            bundleIdentifiers: ["com.openai.chat"],
            appNames: ["ChatGPT.app"],
            handshakeKeywords: ["chatgpt"]
        ),
        .init(
            id: "cursor",
            fallbackName: "Cursor",
            bundleIdentifiers: ["com.todesktop.230313mzl4w4u92"],
            appNames: ["Cursor.app"],
            handshakeKeywords: ["cursor"]
        ),
        .init(
            id: "t3code",
            fallbackName: "T3 Code",
            bundleIdentifiers: ["com.t3tools.t3code"],
            appNames: ["T3 Code.app", "T3 Code (Beta).app"],
            handshakeKeywords: ["t3", "t3code", "t3-code"]
        ),
        .init(
            id: "codex",
            fallbackName: "Codex",
            bundleIdentifiers: ["com.openai.codex"],
            appNames: ["Codex.app"],
            handshakeKeywords: ["codex"]
        ),
        .init(
            id: "windsurf",
            fallbackName: "Windsurf",
            bundleIdentifiers: ["com.exafunction.windsurf"],
            appNames: ["Windsurf.app"],
            handshakeKeywords: ["windsurf"]
        ),
        .init(
            id: "antigravity",
            fallbackName: "Antigravity",
            bundleIdentifiers: ["com.google.antigravity"],
            appNames: ["Antigravity.app"],
            handshakeKeywords: ["antigravity"]
        ),
        .init(
            id: "vscode",
            fallbackName: "VS Code",
            bundleIdentifiers: ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"],
            appNames: ["Visual Studio Code.app"],
            handshakeKeywords: ["vscode", "visual studio code", "copilot"]
        ),
        .init(
            id: "zed",
            fallbackName: "Zed",
            bundleIdentifiers: ["dev.zed.Zed"],
            appNames: ["Zed.app"],
            handshakeKeywords: ["zed"]
        )
    ]

    /// Detects AI / LLM desktop apps actually installed on this Mac without assuming or imposing any single client.
    /// If an MCP client recently connected to BlitzRecorder, it is prioritized first.
    @MainActor
    static func installed(
        preferredClientName: String? = nil,
        workspace: NSWorkspace = .shared,
        fileManager: FileManager = .default,
        applicationDirectories: [URL]? = nil
    ) -> [DetectedAIClient] {
        let searchDirectories = applicationDirectories ?? [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]
        let normalizedHandshake = preferredClientName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var seenPaths = Set<String>()
        var results: [DetectedAIClient] = []

        for candidate in knownCandidates {
            guard let appURL = resolveApplicationURL(
                for: candidate,
                workspace: workspace,
                fileManager: fileManager,
                searchDirectories: searchDirectories
            ) else {
                continue
            }
            let canonicalPath = appURL.standardizedFileURL.path
            guard seenPaths.insert(canonicalPath).inserted else { continue }

            let bundle = Bundle(url: appURL)
            let bundleID = bundle?.bundleIdentifier ?? candidate.bundleIdentifiers.first
            let displayName = displayAppName(at: appURL, fallback: candidate.fallbackName)
            let isConnected = normalizedHandshake.map { handshake in
                candidate.handshakeKeywords.contains { handshake.contains($0) }
                    || handshake.contains(displayName.lowercased())
            } ?? false

            results.append(DetectedAIClient(
                id: candidate.id,
                name: displayName,
                appURL: appURL,
                bundleIdentifier: bundleID,
                isRecentlyConnected: isConnected
            ))
        }

        return results.sorted { lhs, rhs in
            if lhs.isRecentlyConnected != rhs.isRecentlyConnected {
                return lhs.isRecentlyConnected
            }
            return false
        }
    }

    @MainActor
    static func copyPromptAndOpen(_ client: DetectedAIClient, prompt: String) async -> Bool {
        let copied = await BlitzClipboard.copy(prompt)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try? await NSWorkspace.shared.openApplication(at: client.appURL, configuration: configuration)
        return copied
    }

    private static func resolveApplicationURL(
        for candidate: Candidate,
        workspace: NSWorkspace,
        fileManager: FileManager,
        searchDirectories: [URL]
    ) -> URL? {
        for appName in candidate.appNames {
            for directory in searchDirectories {
                let candidateURL = directory.appendingPathComponent(appName, isDirectory: true)
                if fileManager.fileExists(atPath: candidateURL.path) {
                    return candidateURL
                }
            }
        }
        for bundleID in candidate.bundleIdentifiers {
            if let url = workspace.urlForApplication(withBundleIdentifier: bundleID),
               fileManager.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    private static func displayAppName(at url: URL, fallback: String) -> String {
        let stem = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: " (Beta)", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stem.isEmpty ? fallback : stem
    }
}
