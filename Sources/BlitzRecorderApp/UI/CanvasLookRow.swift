import SwiftUI

struct CanvasLookRow: View {
    struct Configuration {
        let scene: RecordingScene
        let preview: BlitzScenePreview
        let scope: String
        let hover: (CanvasLook?) -> Void
        let select: (CanvasLook) -> Void
    }

    let configuration: Configuration
    @State private var hovered: CanvasLook?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 5) {
            ForEach(CanvasLook.allCases, id: \.self) { look in
                let selected = look.matches(configuration.scene)
                Button {
                    hovered = nil
                    configuration.hover(nil)
                    configuration.select(look)
                } label: {
                    VStack(spacing: 6) {
                        preview(look)
                            .aspectRatio(1.48, contentMode: .fit)
                            .clipShape(.rect(cornerRadius: 5))
                            .padding(3)
                            .overlay {
                                RoundedRectangle(cornerRadius: BlitzUI.controlRadius)
                                    .strokeBorder(selected ? BlitzUI.accent : hovered == look ? BlitzUI.strongStroke : .clear,
                                                  lineWidth: selected ? 2 : 1)
                            }
                            .scaleEffect(!reduceMotion && hovered == look ? 1.04 : 1)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
                        Text(look.rawValue)
                            .font(BlitzType.captionEmphasis)
                            .foregroundStyle(selected ? BlitzUI.accent : BlitzUI.supportingText)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(BlitzPressButtonStyle())
                .onHover { inside in
                    if inside {
                        hovered = look
                    } else if hovered == look {
                        hovered = nil
                        configuration.hover(nil)
                    }
                }
                .accessibilityLabel(look.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(help(look))
            }
        }
        .task(id: hovered) {
            guard let hovered else { return }
            try? await Task.sleep(for: .milliseconds(130))
            if !Task.isCancelled { configuration.hover(hovered) }
        }
        .onDisappear { configuration.hover(nil) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Canvas looks")
    }

    private func help(_ look: CanvasLook) -> String {
        if look == .full { return "Remove padding, screen corners and shadow and use black for \(configuration.scope)" }
        let padding = Double(look.padding).formatted(.percent.precision(.fractionLength(0...1)))
        return "Apply \(look.rawValue) with \(padding) padding, rounded screen corners and shadow to \(configuration.scope)"
    }

    private func preview(_ look: CanvasLook) -> some View {
        GeometryReader { proxy in
            let geometry = thumbnailGeometry(.init(size: proxy.size, look: look))
            ZStack(alignment: .topLeading) {
                CanvasBackgroundSwatchCache.image(look.background)
                    .resizable()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                ForEach(geometry.activePlacements, id: \.kind) { placement in
                    let frame = placement.targetRect.intersection(geometry.canvas)
                    if !frame.isNull, !frame.isEmpty {
                        BlitzSceneThumbnailLayer(
                            kind: placement.kind,
                            image: placement.kind == .screen ? configuration.preview.screen : configuration.preview.camera
                        )
                        .frame(width: frame.width, height: frame.height)
                        .clipShape(.rect(cornerRadius: placement.cornerRadius))
                        .shadow(color: .black.opacity(look.shadow ? 0.45 : 0), radius: 2, y: 1)
                        .offset(x: frame.minX, y: frame.minY)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private struct Thumbnail {
        let size: CGSize
        let look: CanvasLook
    }

    private func thumbnailGeometry(_ thumbnail: Thumbnail) -> SceneRenderGeometry {
        var scene = configuration.scene
        thumbnail.look.apply(to: &scene)
        return SceneRenderGeometry(canvas: CGRect(origin: .zero, size: thumbnail.size), scene: scene, origin: .upperLeft)
    }
}
