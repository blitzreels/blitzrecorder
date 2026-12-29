import AppKit
import SwiftUI

struct BlitzIconTile: View {
    let symbolName: String
    let isSelected: Bool
    var icon: NSImage? = nil
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: BlitzUI.controlRadius, style: .continuous)
                .fill(isSelected ? BlitzUI.accent.opacity(0.16) : BlitzUI.controlFill)
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size * 0.68, height: size * 0.68)
                    .clipShape(.rect(cornerRadius: 4))
            } else {
                BlitzSymbol(configuration: .init(name: symbolName, size: size * 0.82))
                    .foregroundStyle(isSelected ? BlitzUI.accent : BlitzUI.supportingText)
            }
        }
        .frame(width: size, height: size)
    }
}

struct BlitzScenePreview {
    let screen: CGImage?
    let camera: CGImage?
    let background: CanvasBackgroundStyle
    /// Sources the scene has a place for but that are turned off: their place stays visible, crossed out.
    let offSources: Set<CaptureSource>
}

struct BlitzScenePresetCard: View {
    let preset: ScenePreset
    let layout: CaptureLayout
    let isSelected: Bool
    let isEnabled: Bool
    let availableSources: Set<CaptureSource>
    var preview: BlitzScenePreview? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                BlitzSceneLayoutThumbnail(
                    layout: layout,
                    sceneLayout: SceneLayout.presetLayout(preset, for: layout),
                    visibleSources: visibleSources, cornerRadius: 5,
                    preview: preview
                )
                .frame(height: preview == nil ? 46 : 58)
                .padding(.horizontal, 4)

                Text(preset.compactTitle)
                    .font(BlitzType.captionEmphasis)
                    .foregroundStyle(isSelected ? BlitzUI.primaryText : BlitzUI.supportingText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: preview == nil ? 82 : 94)
            .contentShape(.rect)
        }
        .buttonStyle(BlitzScenePresetButtonStyle(isSelected: isSelected))
        .disabled(!isEnabled)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .opacity(isEnabled || isSelected ? 1 : 0.5)
        .help(preset.compactTitle)
    }

    private var visibleSources: Set<CaptureSource> {
        preset.requiredVideoSources.intersection(availableSources)
    }
}

struct BlitzScenePresetButtonStyle: ButtonStyle {
    let isSelected: Bool
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                isSelected ? BlitzUI.selectedFill : (isHovering ? BlitzUI.hoverFill : BlitzUI.quietFill),
                in: .rect(cornerRadius: BlitzUI.sceneCardRadius)
            )
            .overlay {
                RoundedRectangle(cornerRadius: BlitzUI.sceneCardRadius, style: .continuous)
                    .strokeBorder(isSelected ? BlitzUI.accent : .clear, lineWidth: 1.5)
            }
            .contentShape(.rect(cornerRadius: BlitzUI.sceneCardRadius))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .animation(.easeOut(duration: 0.16), value: isSelected)
    }
}

struct BlitzSceneLayoutThumbnail: View {
    let layout: CaptureLayout
    let sceneLayout: SceneLayout
    let visibleSources: Set<CaptureSource>
    let cornerRadius: CGFloat
    var preview: BlitzScenePreview? = nil

    var body: some View {
        GeometryReader { proxy in
            let canvas = fittedCanvas(in: proxy.size)
            let items = sceneLayout.resolvedItems(
                enabledSources: visibleSources,
                fillsCanvasWhenOnlyVideoSource: false
            )

            let inset: CGFloat = 2
            let contentSize = CGSize(width: max(0, canvas.width - inset * 2), height: max(0, canvas.height - inset * 2))
            let radius = cornerRadius

            ZStack(alignment: .topLeading) {
                if let preview {
                    CanvasBackgroundSwatchCache.image(.init(style: preview.background, aspectRatio: layout.aspectRatio))
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: canvas.width, height: canvas.height)
                        .clipped()
                } else {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(BlitzUI.scenePreviewFill)
                }

                ForEach(items, id: \.kind) { item in
                    let frame = item.normalizedFrame.standardized.intersection(
                        CGRect(x: 0, y: 0, width: 1, height: 1)
                    )
                    if !frame.isNull, !frame.isEmpty {
                        let popsOut = item.kind == .camera && sceneLayout.cameraMask == .popout
                        Group {
                            if preview?.offSources.contains(item.kind.source) == true {
                                BlitzSceneThumbnailOffLayer(kind: item.kind)
                            } else {
                                BlitzSceneThumbnailLayer(
                                    kind: item.kind,
                                    image: item.kind == .screen ? preview?.screen : preview?.camera
                                )
                            }
                        }
                        .padding(0.75)
                        .frame(
                            width: frame.width * contentSize.width,
                            height: frame.height * contentSize.height
                        )
                        .mask { ScenePopoutThumbnailMask(headroom: popsOut ? sceneLayout.cameraPopoutHeadroom : nil) }
                        .offset(
                            x: inset + frame.minX * contentSize.width,
                            y: inset + (1 - frame.maxY) * contentSize.height
                        )
                    }
                }
            }
            .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(BlitzUI.scenePreviewStroke, lineWidth: 1)
            }
            .offset(x: canvas.minX, y: canvas.minY)
        }
        .accessibilityHidden(true)
    }

    private func fittedCanvas(in slot: CGSize) -> CGRect {
        guard slot.width > 0, slot.height > 0 else { return .zero }
        let aspect = layout.aspectRatio
        var width = slot.width
        var height = width / aspect
        if height > slot.height {
            height = slot.height
            width = height * aspect
        }
        return CGRect(
            x: (slot.width - width) / 2,
            y: (slot.height - height) / 2,
            width: width,
            height: height
        )
    }
}

/// The camera panel plus the head above it: what a pop-out camera shows, without the room above the panel.
private struct ScenePopoutThumbnailMask: View {
    let headroom: CGFloat?

    var body: some View {
        if let headroom {
            GeometryReader { proxy in
                let size = proxy.size
                let headroomHeight = size.height * headroom
                let headWidth = min(size.width * 0.34, size.height * 0.42)
                let headHeight = headWidth * 1.2
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .frame(width: size.width, height: size.height - headroomHeight)
                        .offset(y: headroomHeight)
                    Ellipse()
                        .frame(width: headWidth, height: headHeight)
                        .offset(x: (size.width - headWidth) / 2, y: headroomHeight - headHeight * 0.6)
                }
            }
        } else {
            Rectangle()
        }
    }
}

struct BlitzSceneThumbnailLayer: View {
    let kind: SceneLayerKind
    var image: CGImage? = nil

    var body: some View {
        GeometryReader { proxy in
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
            } else {
                (kind == .camera ? BlitzUI.cameraPreviewFill : BlitzUI.screenPreviewFill)
                    .overlay {
                        let glyphSize = min(proxy.size.width, proxy.size.height) * 0.5
                        if glyphSize >= 6 {
                            Image(systemName: kind == .camera ? "person.fill" : BlitzSymbols.source)
                                .font(BlitzType.symbol(min(glyphSize, 14)))
                                .foregroundStyle(kind == .camera ? BlitzUI.cameraPreviewGlyph : BlitzUI.screenPreviewGlyph)
                        }
                    }
            }
        }
        .clipShape(.rect(cornerRadius: 2))
        .accessibilityHidden(true)
    }
}

/// The place a turned-off source keeps in its scene.
private struct BlitzSceneThumbnailOffLayer: View {
    let kind: SceneLayerKind

    var body: some View {
        GeometryReader { proxy in
            let glyphSize = min(proxy.size.width, proxy.size.height) * 0.5
            BlitzUI.scenePreviewFill
                .overlay {
                    if glyphSize >= 6 {
                        Image(systemName: kind == .camera ? "video.slash" : "rectangle.slash")
                            .font(BlitzType.symbol(min(glyphSize, 14)))
                            .foregroundStyle(BlitzUI.secondaryText)
                    }
                }
        }
        .clipShape(.rect(cornerRadius: 2))
        .accessibilityHidden(true)
    }
}

extension ScenePreset {
    var compactTitle: String {
        switch self {
        case .screenTop50:
            return "Split"
        case .cameraInset:
            return "Picture in picture"
        case .webcamLeft:
            return "Camera left"
        case .screenFullscreen:
            return "Screen only"
        case .webcamFullscreen:
            return "Camera only"
        default:
            return detail
        }
    }
}

struct BlitzLevelMeter: View {
    let levels: TrackLevels
    let active: Bool

    var body: some View {
        Canvas { context, size in
            let values = levels.meterFractions
            context.fill(
                Path(roundedRect: CGRect(x: 0, y: size.height / 2 - 1, width: size.width, height: 2), cornerRadius: 1),
                with: .color(BlitzUI.separator)
            )
            guard !values.isEmpty else { return }

            let barCount = values.count
            let spacing: CGFloat = 1
            let barWidth = max(1.5, (size.width - spacing * CGFloat(barCount - 1)) / CGFloat(barCount))
            let centerY = size.height / 2
            let color = BlitzUI.levelColor(active: active)

            for (i, normalized) in values.enumerated() {
                guard normalized > 0 else { continue }
                let h = max(1.5, CGFloat(normalized) * size.height)
                let x = CGFloat(i) * (barWidth + spacing)
                let rect = CGRect(x: x, y: centerY - h / 2, width: barWidth, height: h)
                let alpha = 0.25 + 0.7 * CGFloat(normalized)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: barWidth / 2),
                    with: .color(color.opacity(alpha))
                )
            }
        }
    }
}

