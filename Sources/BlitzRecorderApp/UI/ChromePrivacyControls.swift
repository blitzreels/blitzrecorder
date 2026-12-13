import SwiftUI

struct ChromePrivacyControls: View {
    @Binding var options: ChromePrivacy.Options
    let detail: String
    let preview: (ChromePrivacy.Options) -> Void
    @State private var draft: ChromePrivacy.Options?

    private var size: Binding<Double> {
        Binding(get: { (draft ?? options).extraHeight }, set: { height in
            var adjusted = options
            adjusted.extraHeight = height
            draft = adjusted
            preview(adjusted)
        })
    }

    private func commitSize() {
        guard let draft else { return }
        self.draft = nil
        options = draft
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Blur Chrome tabs and address bar", isOn: $options.enabled)
                .toggleStyle(.blitzSwitch)
                .controlSize(.small)
                .help("Blur the top of the captured window in the preview and finished video")
            if options.enabled {
                Toggle("Include bookmarks bar", isOn: $options.bookmarks)
                    .toggleStyle(.blitzCheckbox)
                    .controlSize(.small)
                BlitzInspectorSlider(configuration: .init(
                    title: "Toolbar size", value: size, range: -48...96, step: 2,
                    valueLabel: "\(Int(((draft ?? options).scale * 100).rounded()))%",
                    input: .toolbarSize,
                    onEditingChanged: { if !$0 { commitSize() } }, onReset: { options.extraHeight = 0 }
                ))
                .controlSize(.small)
                Text(detail)
                    .font(BlitzType.caption)
                    .foregroundStyle(BlitzUI.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear {
            if draft != nil {
                draft = nil
                preview(options)
            }
        }
    }
}
