import BlitzRecorderCore
import BlitzRecorderDesign
import SwiftUI

/// Shown once on first launch, introducing standalone creator recording, teleprompter, and optional Mac Studio sync.
struct CompanionOnboardingView: View {
    let finish: () -> Void
    @State private var page = 0

    private static let lastPage = 2

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                CompanionOnboardingPage(configuration: .init(
                    symbols: ["camera", "sparkles", "video"],
                    title: "Shoot studio-quality creator takes anywhere.",
                    detail: "Record crisp 4K video with pro lens switching, framing guides, Apple Log or ProRes, and live moment markers."
                ))
                .tag(0)
                CompanionOnboardingPage(configuration: .init(
                    symbols: ["text.alignleft", "eye"],
                    title: "Read naturally with an eye-level teleprompter.",
                    detail: "Keep your script right below the lens with adjustable text size and smooth auto-scroll so you never look away."
                ))
                .tag(1)
                CompanionOnboardingPage(configuration: .init(
                    symbols: ["iphone", "arrow.left.and.right", "macbook"],
                    title: "Save on device, or pair with BlitzRecorder on Mac.",
                    detail: "Trim, save to Photos, and share clips right on your iPhone or iPad — or connect over Wi-Fi or USB-C as a wireless multi-cam source."
                ))
                .tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .interactive))

            VStack(spacing: 8) {
                Button(action: advance) {
                    Text(page == Self.lastPage ? "Open Camera" : "Continue")
                        .frame(maxWidth: .infinity)
                }
                .blitzButton(.accent)
                .controlSize(.extraLarge)
                Button("Skip", action: finish)
                    .blitzButton(.quiet)
                    .opacity(page == Self.lastPage ? 0 : 1)
                    .disabled(page == Self.lastPage)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .background(BlitzUI.canvasBackground.ignoresSafeArea())
        .animation(.easeOut(duration: 0.15), value: page)
    }

    private func advance() {
        if page < Self.lastPage {
            page += 1
        } else {
            finish()
        }
    }
}

private struct CompanionOnboardingPage: View {
    struct Configuration {
        let symbols: [String]
        let title: String
        let detail: String
    }

    let configuration: Configuration

    var body: some View {
        VStack(spacing: 28) {
            Spacer(minLength: 0)
            HStack(spacing: 18) {
                ForEach(configuration.symbols, id: \.self) { symbol in
                    let isConnector = symbol == "arrow.left.and.right"
                    BlitzSymbol(configuration: .init(name: symbol, size: isConnector ? 24 : 48))
                        .foregroundStyle(isConnector ? BlitzUI.tertiaryText : BlitzUI.accent)
                }
            }
            .frame(height: 120)
            VStack(spacing: 12) {
                Text(configuration.title)
                    .font(BlitzType.largeTitle)
                    .foregroundStyle(BlitzUI.primaryText)
                Text(configuration.detail)
                    .font(BlitzType.callout)
                    .foregroundStyle(BlitzUI.secondaryText)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 40)
    }
}

#Preview("Onboarding") {
    CompanionOnboardingView(finish: {})
        .preferredColorScheme(.dark)
}
