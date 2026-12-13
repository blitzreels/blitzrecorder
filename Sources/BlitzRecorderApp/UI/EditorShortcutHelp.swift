import SwiftUI

struct EditorShortcutHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            BlitzUI.sectionLabel("Timeline shortcuts")
            VStack(spacing: 8) {
                row(.init(title: "Play / pause", keys: "Space"))
                row(.init(title: "Back 3 seconds · pause · play faster", keys: "J  K  L"))
                row(.init(title: "Previous / next frame", keys: "←  →"))
                row(.init(title: "Back / forward 1 second", keys: "⇧ ←  ⇧ →"))
                row(.init(title: "Previous / next boundary", keys: "↑  ↓"))
                row(.init(title: "Start / end of recording", keys: "Home  End"))
            }
            Divider()
            VStack(spacing: 8) {
                row(.init(title: "Add / remove sound or silence segments", keys: "⌘ click"))
                row(.init(title: "Select consecutive sound / silence segments", keys: "⇧ click / Drag strip"))
                row(.init(title: "Select a time range", keys: "Drag a track"))
                row(.init(title: "Set range start / end", keys: "I  O"))
                row(.init(title: "Clear selection", keys: "Esc"))
                row(.init(title: "Mute / hide selected track", keys: "Delete / ⌫"))
                row(.init(title: "Delete selected range or clips from all tracks", keys: "Return / Delete"))
                row(.init(title: "Restore removed footage in range", keys: "⇧ Delete"))
                row(.init(title: "Shorten clip or restore cut footage", keys: "Drag either edge"))
                row(.init(title: "Split clip at playhead (all tracks)", keys: "⌘ B / S"))
                row(.init(title: "Cut to a camera at playhead (multicam)", keys: "1 – 9"))
                row(.init(title: "Toggle selected track", keys: "M / H"))
                row(.init(title: "Undo / redo", keys: "⌘ Z  /  ⇧ ⌘ Z"))
            }
            Divider()
            VStack(spacing: 8) {
                row(.init(title: "Zoom out / in", keys: "⌘ −  /  ⌘ +"))
                row(.init(title: "Fit recording", keys: "F"))
                row(.init(title: "Toggle Focus", keys: "⇧ ⌘ F"))
                row(.init(title: "Show shortcuts", keys: "?"))
            }
            Text("Drag a range, then press Return or Delete to remove it from every track and close the gap. The same keys delete selected clips, words, and sound or silence sections. ⌘B splits at the playhead. Undo with ⌘Z.")
                .font(BlitzType.caption)
                .foregroundStyle(BlitzUI.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 440)
        .background(BlitzUI.panelBackground)
    }

    private struct Row {
        let title: String
        let keys: String
    }

    private func row(_ row: Row) -> some View {
        HStack(spacing: 16) {
            Text(row.title)
                .foregroundStyle(BlitzUI.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.keys)
                .font(BlitzType.footnote.monospaced())
                .foregroundStyle(BlitzUI.secondaryText)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .blitzCard(cornerRadius: BlitzUI.controlRadius)
        }
        .font(BlitzType.caption)
    }
}
