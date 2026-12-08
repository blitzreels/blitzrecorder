import SwiftUI

/// Whether BlitzRecorder's own windows and controls show up in the recording, and what that means for screen shares.
enum RecorderVisibility {
    static func symbol(hidden: Bool) -> String { hidden ? BlitzSymbols.recorderHidden : BlitzSymbols.recorderShown }

    static func title(hidden: Bool) -> String { hidden ? "App hidden" : "App visible" }

    static func help(hidden: Bool) -> String {
        hidden
            ? "BlitzRecorder is hidden from this recording. To keep it out of a call too, share a window instead of your whole screen."
            : "BlitzRecorder appears in this recording and in screen shares."
    }
}

/// Studio toolbar control: whether BlitzRecorder itself shows in the recording. Quiet while hidden (the usual
/// case), amber while it would be recorded.
struct RecorderVisibilityMenu: View {
    @Bindable var vm: RecorderViewModel
    @State private var isPresented = false

    private var hidden: Bool { !vm.settings.includesRecorderUI }

    var body: some View {
        StudioStateChip(configuration: .init(
            symbol: RecorderVisibility.symbol(hidden: hidden),
            name: "App",
            state: hidden ? "Hidden" : "Visible",
            tone: hidden ? .quiet : .warning,
            isPresented: isPresented,
            action: { isPresented.toggle() }
        ))
        .help(RecorderVisibility.help(hidden: hidden))
        .accessibilityLabel(hidden ? "BlitzRecorder hidden from recordings" : "BlitzRecorder shown in recordings")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            BlitzMenuList(entries: entries, width: 300, maxHeight: BlitzMenuList.adaptiveMaxHeight) {
                isPresented = false
            }
        }
    }

    private var entries: [BlitzMenuEntry] {
        [
            .section("BlitzRecorder in the video"),
            .item(.init(title: "Hide BlitzRecorder",
                        subtitle: "Keep its windows and controls out of the video and of calls that allow it",
                        systemImage: BlitzSymbols.recorderHidden, isSelected: hidden,
                        action: { vm.setRecorderUIIncluded(false) })),
            .item(.init(title: "Show BlitzRecorder", subtitle: "Record BlitzRecorder itself, for a tutorial",
                        systemImage: BlitzSymbols.recorderShown, isSelected: !hidden,
                        action: { vm.setRecorderUIIncluded(true) }))
        ]
    }
}

/// The sidebar's one preview control. It says whether previews run, with a switch, never the action's name.
struct AppSidebarRecordingControls: View {
    @Bindable var vm: RecorderViewModel

    private var isLive: Bool { vm.isLivePreviewEnabled }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Live preview")
                    .font(BlitzType.navigation)
                    .foregroundStyle(BlitzUI.supportingText)
                Text(isLive ? "On · ⌥⌘L" : "Paused · ⌥⌘L")
                    .font(BlitzType.caption)
                    .foregroundStyle(isLive ? BlitzUI.tertiaryText : BlitzUI.warning)
            }
            .lineLimit(1)
            .fixedSize()
            .layoutPriority(1)
            Spacer(minLength: 4)
            Toggle("Live preview", isOn: Binding(
                get: { isLive },
                set: { vm.setLivePreviewEnabled($0) }
            ))
            .toggleStyle(.blitzSwitchOnly)
            .controlSize(.small)
            .disabled(vm.state != .idle)
        }
        .padding(.horizontal, AppSidebarRow.inset)
        .frame(minHeight: AppSidebarRow.height)
        .help(isLive
              ? "Camera, mic and screen previews are on (⌥⌘L). Recording works either way."
              : "Camera, mic and screen previews are paused (⌥⌘L). Recording still works.")
    }
}
