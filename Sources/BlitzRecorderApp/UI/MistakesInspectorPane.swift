import SwiftUI

/// The slips found in a recording, by kind. A row shows its part on the timeline; the footer cuts them all.
struct MistakesInspectorPane: View {
    struct Configuration {
        let session: SilenceEditingSession
        let selection: Binding<EditorSelection?>
        let generateTranscript: () -> Void
    }

    let configuration: Configuration
    @State private var hoveredID: String?

    private var session: SilenceEditingSession { configuration.session }

    var body: some View {
        let mistakes = session.mistakes
        EditorInspectorPane(configuration: .init(
            title: "Mistakes",
            detail: "Cut lines said twice, filler words and sounds without words.",
            showsFooter: !mistakes.isEmpty,
            content: {
                if mistakes.isEmpty {
                    status
                } else {
                    ForEach(Mistake.Kind.allCases, id: \.self) { kind in
                        let group = mistakes.filter { $0.kind == kind }
                        if !group.isEmpty { section(.init(kind: kind, mistakes: group)) }
                    }
                }
                if session.hasTranscript && !session.mistakesAreForConversation {
                    deepScanSection
                }
            },
            footer: { footer(mistakes) }
        ))
    }

    @ViewBuilder
    private var status: some View {
        if session.hasTranscript {
            note(session.mistakesAreForConversation
                ? "Several people talk in this recording. Mistakes are looked for when one person does the talking."
                : "No mistakes to cut in this recording.")
        } else if session.waitingForTranscript {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                note("Writing the transcript. Mistakes show up as soon as it is ready.")
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                note("Mistakes are found from the words. This recording has no transcript yet.")
                Button(action: configuration.generateTranscript) {
                    Label("Transcribe", systemImage: "text.quote")
                }
                .blitzButton(.secondary)
            }
        }
    }

    private var deepScanSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: session.runDeepRetakeScan) {
                if session.isDeepScanningMistakes {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Scanning audio…")
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    Label("Deep audio scan", systemImage: "waveform.badge.magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
            }
            .blitzButton(.secondary)
            .disabled(session.isDeepScanningMistakes || !session.canRemoveMistakes)
            .help("Re-transcribe each speech piece independently to catch retakes Whisper merged together")
            if let message = session.deepScanMessage {
                Text(message)
                    .font(BlitzType.caption)
                    .foregroundStyle(BlitzUI.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 4)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(BlitzType.body)
            .foregroundStyle(BlitzUI.supportingText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private struct Group {
        let kind: Mistake.Kind
        let mistakes: [Mistake]
    }

    private func section(_ group: Group) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            BlitzInspectorHeading(configuration: .init(
                title: group.kind.title,
                detail: "\(group.mistakes.count) · −\(Self.length(group.mistakes.reduce(0) { $0 + $1.duration }))"
            ))
            Text(group.kind.detail)
                .font(BlitzType.caption)
                .foregroundStyle(BlitzUI.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            LazyVStack(spacing: 2) {
                ForEach(group.mistakes) { row($0) }
            }
            Button { remove(group.mistakes) } label: {
                Label("Remove these", systemImage: BlitzSymbols.delete)
            }
            .blitzButton(.quiet)
            .controlSize(.small)
            .disabled(!session.canRemoveMistakes)
            .help("Cut these parts from every track (⌘Z to undo)")
        }
    }

    private func row(_ mistake: Mistake) -> some View {
        let range = EditorTimeRange(start: mistake.start, end: mistake.end)
        let isSelected = configuration.selection.wrappedValue?.rangeSelection?.ranges.contains(range) == true
        let time = SilenceTime.label(session.keptProjection.displayTime(mistake.start))
        return Button { show([mistake]) } label: {
            HStack(spacing: 10) {
                Text(time)
                    .font(BlitzType.caption)
                    .monospacedDigit()
                    .foregroundStyle(BlitzUI.secondaryText)
                    .frame(width: 52, alignment: .leading)
                Text(Self.label(mistake))
                    .font(BlitzType.label)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Text(Self.length(mistake.duration))
                    .font(BlitzType.caption)
                    .monospacedDigit()
                    .foregroundStyle(BlitzUI.secondaryText)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isSelected {
                    BlitzSelectedBackground(cornerRadius: BlitzUI.controlRadius)
                } else if hoveredID == mistake.id {
                    RoundedRectangle(cornerRadius: BlitzUI.controlRadius).fill(BlitzUI.hoverFill)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(BlitzPressButtonStyle())
        .onHover { hovering in
            if hovering { hoveredID = mistake.id } else if hoveredID == mistake.id { hoveredID = nil }
        }
        .help("Select this part on the timeline and move the playhead to it. Return removes it.")
        .accessibilityLabel("\(mistake.kind.title), \(Self.label(mistake))")
        .accessibilityValue("At \(time), \(Self.length(mistake.duration))")
    }

    private func footer(_ mistakes: [Mistake]) -> some View {
        VStack(spacing: 8) {
            Button { remove(mistakes) } label: {
                Label(mistakes.count == 1 ? "Remove 1 mistake" : "Remove \(mistakes.count) mistakes",
                      systemImage: BlitzSymbols.delete)
                    .frame(maxWidth: .infinity)
                    .contentTransition(.numericText())
            }
            .blitzButton(.accent)
            .controlSize(.large)
            .disabled(!session.canRemoveMistakes)
            .help("Cut every part listed here from every track")
            Text("Changes apply right away · ⌘Z to undo")
                .font(BlitzType.caption)
                .foregroundStyle(BlitzUI.secondaryText)
                .frame(maxWidth: .infinity)
        }
    }

    private func show(_ mistakes: [Mistake]) {
        if let ranges = session.review(mistakes) { configuration.selection.wrappedValue = .ranges(ranges) }
    }

    private func remove(_ mistakes: [Mistake]) {
        if session.remove(mistakes) { configuration.selection.wrappedValue = nil }
    }

    private static func label(_ mistake: Mistake) -> String {
        switch mistake.kind {
        case .retake, .filler: mistake.text
        case .sound: "No words"
        }
    }

    private static func length(_ seconds: Double) -> String {
        seconds < 60 ? String(format: "%.1f s", max(0, seconds)) : ClockDuration.label(seconds)
    }
}

/// Marks the slips still in the recording on the transcript row, so they show without opening the tab.
struct EditorTimelineMistakeOverlay: View, Equatable {
    struct Configuration: Equatable {
        let ranges: [EditorTimeRange]
        let projection: EditorTimelineProjection
        let pixelsPerSecond: CGFloat
        let viewport: EditorTimelineViewport
        let row: Range<CGFloat>
    }

    let configuration: Configuration

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.configuration == rhs.configuration
    }

    var body: some View {
        Canvas { context, size in
            let height = configuration.row.upperBound - configuration.row.lowerBound
            for range in configuration.ranges {
                let start = CGFloat(configuration.projection.displayTime(range.start)) * configuration.pixelsPerSecond
                    - configuration.viewport.lowerBound
                let end = CGFloat(configuration.projection.displayTime(range.end)) * configuration.pixelsPerSecond
                    - configuration.viewport.lowerBound
                guard end > 0, start < size.width else { continue }
                let rect = CGRect(x: start, y: configuration.row.lowerBound, width: max(2, end - start), height: height)
                context.fill(Path(rect), with: .color(BlitzUI.warning.opacity(0.26)))
                context.fill(Path(CGRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2)),
                             with: .color(BlitzUI.warning))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
