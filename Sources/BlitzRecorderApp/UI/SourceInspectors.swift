import BlitzRecorderCore
import SwiftUI

struct TransparentWebcamToggle: View {
    @Bindable var vm: RecorderViewModel
    let enabled: Bool

    var body: some View {
        Toggle(isOn: Binding(
            get: { vm.settings.removesCameraBackgroundAfterRecording },
            set: { vm.setCameraBackgroundRemovalAfterRecording($0) }
        )) {
            Text("Remove background")
        }
        .toggleStyle(.blitzSwitch)
        .disabled(vm.state != .idle || !enabled || vm.settings.sceneLayout.cameraMask == .popout)
        .help(vm.settings.sceneLayout.cameraMask == .popout
              ? "Pop out keeps your room inside the camera frame. Choose another frame to remove the whole background."
              : "Remove the camera background after recording")
    }

}

struct ScreenSourceInspector: View {
    @Bindable var vm: RecorderViewModel
    let enabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if enabled && vm.settings.screenSourceBinding?.isChromeWindow == true {
                ChromePrivacyControls(options: Binding(
                    get: { vm.settings.chromePrivacy }, set: vm.setChromePrivacy
                ), detail: "For Chrome window recordings. Check coverage in Privacy before sharing. Source files stay unblurred.",
                   preview: { options in
                       var settings = vm.settings
                       settings.chromePrivacy = options
                       vm.previewStage.screenPreview.configureChromePrivacy(settings)
                   })
                .disabled(vm.state != .idle)
            }
            if enabled && vm.hasActiveScreenPickerSelection {
                if vm.supportsScreenWindowScaling {
                    ScreenSourceFramingControl(vm: vm, enabled: enabled)
                } else {
                    Button(action: vm.pickScreen) {
                        Label("Choose a window for vertical video", systemImage: "macwindow")
                            .frame(maxWidth: .infinity)
                    }
                    .blitzButton(.secondary)
                    ScreenContentModeControl(vm: vm, enabled: enabled)
                }
            } else {
                Button(action: vm.pickScreen) {
                    Label(vm.screenPickActionTitle, systemImage: "macwindow")
                        .frame(maxWidth: .infinity)
                }
                .blitzButton(.secondary)
                .disabled(!enabled)
            }
        }
    }
}

struct ScreenContentModeControl: View {
    @Bindable var vm: RecorderViewModel
    let enabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SourceFramingPicker(selection: Binding(
                get: { vm.settings.screenContentMode },
                set: { vm.setScreenContentMode($0) }
            ))
            .disabled(!enabled || !vm.canEditScene)

            if vm.settings.screenContentMode == .fill {
                Button {
                    vm.beginScreenCropMode()
                } label: {
                    Label("Crop", systemImage: "crop")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .blitzButton(.secondary)
                .disabled(!enabled || !vm.canEditScene)
                .help("Drag and resize the visible screen area on the preview")
                Text("Choose which part of your screen shows.")
                    .font(BlitzType.caption)
                    .foregroundStyle(BlitzUI.supportingText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .opacity(enabled ? 1 : 0.55)
    }
}

private struct ScreenSourceFramingControl: View {
    @Bindable var vm: RecorderViewModel
    let enabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                if vm.hasAccessibilityAccessForWindowControls {
                    vm.fitCurrentScreenWindowToSlot()
                } else {
                    vm.requestAccessibilityForWindowControls()
                }
            } label: {
                Label("Fit window to this layout", systemImage: "macwindow")
                    .frame(maxWidth: .infinity)
            }
            .blitzButton(.secondary)
            .help("Resize the app window on your Mac so it fills its space in this layout.")

            Text("Happens on its own when you switch layouts. Use this after you resize the window yourself.")
                .font(BlitzType.caption)
                .foregroundStyle(BlitzUI.supportingText)
                .fixedSize(horizontal: false, vertical: true)

            BlitzInspectorSlider(configuration: .init(
                title: "Content size",
                value: Binding(
                    get: { Double(vm.screenSource.targetWindowZoom) },
                    set: { vm.setTargetWindowZoom(CGFloat($0)) }
                ),
                range: 0.5...2,
                step: 0.05,
                valueLabel: "\(Int((vm.screenSource.targetWindowZoom * 100).rounded()))%",
                input: .percent,
                onEditingChanged: { if !$0 { vm.applyTargetWindowZoom() } },
                onReset: vm.resetTargetWindowZoom
            ))
            .disabled(!vm.hasAccessibilityAccessForWindowControls)
            .help("Resize the source window so its content looks bigger or smaller. The screen frame in your scene stays put.")

            Text("Larger values make text and controls bigger in the video by resizing the app window.")
                .font(BlitzType.caption)
                .foregroundStyle(BlitzUI.supportingText)
                .fixedSize(horizontal: false, vertical: true)

            if let message = vm.screenWindowFitMessage {
                Text(message)
                    .font(BlitzType.caption)
                    .foregroundStyle(BlitzUI.supportingText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(!enabled || !vm.canEditScene || vm.canvas.isScreenCropModeEnabled)
    }
}

struct CameraSourceInspector: View {
    @Bindable var vm: RecorderViewModel
    let enabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if vm.isRemoteCameraSelected {
                remoteCameraQualitySection
            }
            TransparentWebcamToggle(vm: vm, enabled: enabled)
        }
    }

    private var remoteCameraQualitySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let capabilities = vm.selectedRemoteCameraCapabilities {
                let telemetry = vm.selectedRemoteCameraTelemetry
                let active = telemetry?.activeSettings ?? RemoteCameraSettings()
                let devicePresets = RemoteCameraQualityPreset.devicePresets(for: capabilities)
                let lensPresets = Set(RemoteCameraQualityPreset.availablePresets(for: capabilities))
                let currentPreset = RemoteCameraQualityPreset.current(for: active, capabilities: capabilities)
                let storage = RemoteCameraStorageEstimate.estimate(
                    freeBytes: telemetry?.storageFreeBytes,
                    settings: active,
                    capabilities: capabilities
                )
                let battery = RemoteCameraBatteryStatus(level: telemetry?.batteryLevel)
                let allowsFormatChanges = vm.state == .idle && enabled && !active.cinematicVideoEnabled

                remoteCameraStatusCard(
                    summary: activeQualitySummary(settings: active, capabilities: capabilities),
                    storage: storage,
                    battery: battery,
                    isProRes: active.captureProfileID == .proRes422
                )

                if capabilities.supportedLenses.count > 1 {
                    let canSwitchLensesLive = enabled && (vm.state == .idle || vm.state == .recording) && !active.cinematicVideoEnabled
                    BlitzSegmentedPicker(configuration: .init(
                        title: "Lens",
                        options: capabilities.supportedLenses,
                        selection: Binding(
                            get: { active.lens },
                            set: { vm.setRemoteCameraLens($0) }
                        ),
                        label: { $0.compactLabel },
                        isOptionEnabled: { lens in
                            if vm.state == .idle { return true }
                            // Rear 0.5× / 1× / 3× switch seamlessly mid-recording via virtual multi-camera;
                            // swapping between back and Front requires stopping the recording.
                            return active.lens != .frontWide && lens != .frontWide
                        },
                        help: { lens in
                            if vm.state == .idle || (active.lens != .frontWide && lens != .frontWide) {
                                return "Switch to \(lens.displayName) lens"
                            }
                            return "Stop recording to switch between back and front cameras"
                        }
                    ))
                    .controlSize(.small)
                    .disabled(!canSwitchLensesLive)
                }

                if devicePresets.count > 1 {
                    VStack(alignment: .leading, spacing: 4) {
                        BlitzSegmentedPicker(configuration: .init(
                            title: "Quality",
                            options: devicePresets,
                            selection: Binding(
                                get: { devicePresets.contains(currentPreset) ? currentPreset : .standard },
                                set: { vm.applyRemoteCameraQualityPreset($0) }
                            ),
                            label: { $0.title },
                            isOptionEnabled: { lensPresets.contains($0) },
                            help: { preset in
                                lensPresets.contains(preset)
                                    ? preset.detail
                                    : "\(preset.title) is not available on \(active.lens.compactLabel)"
                            }
                        ))
                        .controlSize(.small)
                        .disabled(!allowsFormatChanges)

                        Text(currentPreset.detail)
                            .font(BlitzType.caption)
                            .foregroundStyle(BlitzUI.secondaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
            } else {
                Text("Waiting for iPhone camera details…")
                    .font(BlitzType.caption)
                    .foregroundStyle(BlitzUI.secondaryText)
            }

            remoteCameraSettingsShortcut
        }
    }

    private func remoteCameraStatusCard(
        summary: String,
        storage: RemoteCameraStorageEstimate?,
        battery: RemoteCameraBatteryStatus?,
        isProRes: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("iPhone recording")
                    .font(BlitzType.captionEmphasis)
                    .foregroundStyle(BlitzUI.supportingText)
                Spacer(minLength: 4)
                Text(summary)
                    .font(BlitzType.footnote)
                    .foregroundStyle(BlitzUI.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            if storage != nil || battery != nil {
                HStack(spacing: 8) {
                    if let storage {
                        HStack(spacing: 4) {
                            Image(systemName: "internaldrive")
                                .font(BlitzType.glyph(10))
                            Text(storage.summary)
                                .font(BlitzType.footnote)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundStyle(storage.isLow ? BlitzUI.warning : BlitzUI.secondaryText)
                        .help("Free storage on iPhone and estimated recording time left at the current quality.")
                    }

                    Spacer(minLength: 4)

                    if let battery {
                        HStack(spacing: 3) {
                            Image(systemName: battery.symbolName)
                                .font(BlitzType.glyph(10))
                            Text(battery.label)
                                .font(BlitzType.footnote)
                        }
                        .foregroundStyle(battery.isLow ? BlitzUI.warning : BlitzUI.secondaryText)
                        .help("iPhone battery level")
                    }
                }
            }

            if let storage, storage.isLow {
                Text(isProRes
                     ? "Low iPhone storage for ProRes — switch to Standard or Log for longer takes."
                     : "Low iPhone storage — free up space on your iPhone before a long take.")
                    .font(BlitzType.caption)
                    .foregroundStyle(BlitzUI.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let previewNote = previewHealthNote {
                Text(previewNote)
                    .font(BlitzType.caption)
                    .foregroundStyle(BlitzUI.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(BlitzUI.cardFill, in: .rect(cornerRadius: BlitzUI.controlRadius))
        .overlay(
            RoundedRectangle(cornerRadius: BlitzUI.controlRadius, style: .continuous)
                .strokeBorder(BlitzUI.separator, lineWidth: 1)
        )
    }

    private var previewHealthNote: String? {
        guard let health = vm.selectedRemoteCameraTelemetry?.previewHealth, !health.isHealthy else {
            return nil
        }
        if health.isStale { return "Live preview stalled — recording still runs locally on iPhone." }
        if health.isDroppingFrames { return "Live preview dropping frames — full quality still records on iPhone." }
        return nil
    }

    private func activeQualitySummary(
        settings: RemoteCameraSettings,
        capabilities: RemoteCameraCapabilities
    ) -> String {
        let formatLabel = settings.formatID.flatMap { id in
            capabilities.supportedFormats.first(where: { $0.id == id }).map(shortFormatLabel)
        } ?? "Auto"
        let codecLabel: String = {
            if settings.captureProfileID == .proRes422 { return "ProRes" }
            if settings.colorMode != .standard { return "10-bit Log" }
            return "HEVC"
        }()
        return [
            settings.lens.compactLabel,
            formatLabel,
            "\(settings.frameRate) fps",
            codecLabel
        ].joined(separator: " · ")
    }

    private func shortFormatLabel(_ format: RemoteCameraFormat) -> String {
        let shortSide = min(format.width, format.height)
        switch shortSide {
        case 2160...: return "4K"
        case 1080: return "1080p"
        case 720: return "720p"
        default: return "\(format.width)×\(format.height)"
        }
    }

    private var remoteCameraSettingsShortcut: some View {
        Button {
            vm.onPresentSettings?(.devices)
        } label: {
            HStack(spacing: 8) {
                inspectorIcon("slider.horizontal.3", enabled: enabled)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Fine-tune iPhone camera")
                        .font(BlitzType.captionEmphasis)
                        .foregroundStyle(enabled ? BlitzUI.supportingText : BlitzUI.tertiaryText)
                        .lineLimit(1)
                    Text("Format, FPS, focus, ISO, white balance (Cmd+,)")
                        .font(BlitzType.footnote)
                        .foregroundStyle(enabled ? BlitzUI.secondaryText : BlitzUI.tertiaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(BlitzType.glyph(9))
                    .foregroundStyle(enabled ? BlitzUI.secondaryText : BlitzUI.tertiaryText)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect(cornerRadius: BlitzUI.controlRadius))
        }
        .blitzButton(.secondary)
        .controlSize(.small)
        .disabled(!enabled)
        .help("Open full iPhone camera settings (resolution, FPS, focus, exposure, ISO, white balance).")
    }
}

private func inspectorIcon(_ icon: String, enabled: Bool) -> some View {
    Image(systemName: icon)
        .font(BlitzType.glyph(10))
        .foregroundStyle(enabled ? BlitzUI.secondaryText : BlitzUI.tertiaryText)
        .frame(width: 20, height: 20)
        .background(enabled ? BlitzUI.hoverFill : BlitzUI.cardFill, in: .rect(cornerRadius: 6))
}
