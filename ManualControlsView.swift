import SwiftUI

private let standardShutterSpeeds: [Double] = [
    1.0 / 8000, 1.0 / 4000, 1.0 / 2000, 1.0 / 1000, 1.0 / 500,
    1.0 / 250, 1.0 / 125, 1.0 / 60, 1.0 / 30, 1.0 / 15,
    1.0 / 8, 1.0 / 4, 1.0 / 2, 1.0
]

private func shutterValue(for fraction: Double, speeds: [Double]) -> Double {
    let clamped = min(max(fraction, 0), 1)
    let index = Int(round(clamped * Double(speeds.count - 1)))
    return speeds[index]
}

private func fraction(for value: Double, speeds: [Double]) -> Double {
    guard speeds.count > 1 else { return 0 }
    guard speeds.contains(value) else {
        let best = speeds.indices.min {
            abs(speeds[$0] - value) < abs(speeds[$1] - value)
        } ?? 0
        return Double(best) / Double(speeds.count - 1)
    }
    return Double(speeds.firstIndex(of: value) ?? 0) / Double(speeds.count - 1)
}

private func formattedShutter(_ value: Double) -> String {
    guard value.isFinite, value > 0 else {
        return "—"
    }
    let bounded = min(max(value, 1.0 / 32000.0), 1.0)
    if bounded >= 1 {
        return String(format: "%.2fs", bounded)
    }
    return "1/\(Int((1.0 / bounded).rounded()))"
}

private enum ManualControlPage: String, CaseIterable, Identifiable {
    case exposure
    case focus
    case color

    var id: String { rawValue }

    var title: String {
        switch self {
        case .exposure: return "Exposure"
        case .focus: return "Focus"
        case .color: return "Color"
        }
    }
}

struct ManualControlsView: View {
    @ObservedObject var camera: CameraManager
    let onClose: () -> Void
    @State private var activeShutterFraction: Double?
    @State private var selectedPage: ManualControlPage = .exposure

    private var shutterSpeeds: [Double] {
        let supportedSpeeds = standardShutterSpeeds.filter {
            $0 >= camera.fastestShutterDuration
        }
        guard let firstSpeed = supportedSpeeds.first,
              firstSpeed > camera.fastestShutterDuration else {
            return supportedSpeeds
        }
        return [camera.fastestShutterDuration] + supportedSpeeds
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Manual")
                    .font(.headline)
                Spacer()
                Text(camera.isManual ? "ON" : "OFF")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        camera.isManual ? Color.white.opacity(0.92) : Color.white.opacity(0.12),
                        in: Capsule()
                    )
                    .foregroundStyle(camera.isManual ? Color.black.opacity(0.8) : Color.white.opacity(0.7))
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white.opacity(0.82))
                        .frame(width: 30, height: 30)
                        .background(.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close manual controls")
            }

            HStack {
                Text("Look").font(.subheadline)
                Spacer()
                ForEach(ColorLook.allCases) { look in
                    Button(look.name) {
                        camera.setLook(look)
                    }
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        camera.selectedLook == look ? Color.white.opacity(0.92) : Color.white.opacity(0.10),
                        in: Capsule()
                    )
                    .foregroundStyle(camera.selectedLook == look ? Color.black : Color.white.opacity(0.8))
                }
            }

            Toggle(isOn: Binding(
                get: { camera.isManual },
                set: { camera.setManual($0) }
            )) {
                Label("Manual controls", systemImage: "slider.horizontal.3")
                    .font(.subheadline)
            }
            .tint(.white)
            .opacity(camera.isManual ? 1 : 0.75)

            if camera.isManual {
                VStack(spacing: 12) {
                    HStack(spacing: 6) {
                        ForEach(ManualControlPage.allCases) { page in
                            Button {
                                selectedPage = page
                            } label: {
                                Text(page.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(selectedPage == page ? .black : .white.opacity(0.75))
                                    .frame(maxWidth: .infinity, minHeight: 32)
                                    .background(
                                        selectedPage == page ? Color.white : Color.white.opacity(0.08),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    selectedManualControls
                }

                HStack {
                    Button("Auto") {
                        camera.setManual(false)
                    }
                    Spacer()
                    Text("Drag to adjust")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.8)
        )
        .preferredColorScheme(.dark)
    }

    private var shutterRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Shutter").font(.subheadline)
                Spacer()
                Text(shutterText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { activeShutterFraction ?? shutterFraction },
                    set: { newValue in
                        activeShutterFraction = newValue
                        let shutter = shutterValue(for: newValue, speeds: shutterSpeeds)
                        let iso = camera.isoValue == 0 ? 100 : camera.isoValue
                        camera.setExposure(iso: iso, shutter: shutter)
                    }
                ),
                in: 0...1
            ) { isEditing in
                if !isEditing {
                    activeShutterFraction = nil
                }
            }
        }
    }

    private var shutterText: String {
        camera.shutterValue == 0 ? "Auto" : formattedShutter(camera.shutterValue)
    }

    private var shutterFraction: Double {
        camera.shutterValue == 0
            ? fraction(for: 1.0 / 60.0, speeds: shutterSpeeds)
            : fraction(for: camera.shutterValue, speeds: shutterSpeeds)
    }

    @ViewBuilder
    private var selectedManualControls: some View {
        switch selectedPage {
        case .exposure:
            sliderRow(
                title: "ISO",
                valueText: camera.isoValue == 0 ? "Auto" : "\(camera.isoValue)"
            ) {
                Slider(
                    value: Binding(
                        get: { Double(camera.isoValue == 0 ? 100 : camera.isoValue) },
                        set: { newValue in
                            let shutter = camera.shutterValue == 0 ? 1.0 / 60.0 : camera.shutterValue
                            camera.setExposure(iso: Int(newValue), shutter: shutter)
                        }
                    ),
                    in: 1...3200,
                    step: 1
                )
            }
            shutterRow
        case .focus:
            sliderRow(
                title: "Focus",
                valueText: "\(Int(camera.focusValue * 100))"
            ) {
                Slider(
                    value: Binding(
                        get: { Double(camera.focusValue) },
                        set: { camera.setFocus(Float($0)) }
                    ),
                    in: 0...1
                )
            }
        case .color:
            sliderRow(
                title: "White balance",
                valueText: "\(camera.whiteBalanceValue == 0 ? 5000 : camera.whiteBalanceValue)K"
            ) {
                Slider(
                    value: Binding(
                        get: { Double(camera.whiteBalanceValue == 0 ? 5000 : camera.whiteBalanceValue) },
                        set: { camera.setWhiteBalance(temperature: Int($0)) }
                    ),
                    in: 2500...10000,
                    step: 100
                )
            }
        }
    }

    private func sliderRow<Content: View>(
        title: String,
        valueText: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(valueText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            content()
        }
    }
}