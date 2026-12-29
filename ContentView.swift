import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var camera = CameraManager()
    @State private var showManual = false
    @State private var toast: String?

    var body: some View {
        ZStack {
            CameraPreview(model: camera.previewModel)

            LinearGradient(
                colors: [.clear, .black.opacity(0.15), .black.opacity(0.82)],
                startPoint: .center,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            gridOverlay

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                bottomControls
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            if showManual {
                VStack {
                    Spacer()
                    ManualControlsView(
                        camera: camera,
                        onClose: {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                                showManual = false
                            }
                        }
                    )
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .animation(.spring(response: 0.35, dampingFraction: 0.82), value: showManual)
                .ignoresSafeArea(edges: .bottom)
            }

            if let toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(.black.opacity(0.65), in: Capsule())
                        .padding(.bottom, 180)
                        .onAppear {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                                withAnimation { self.toast = nil }
                            }
                        }
                }
            }

            if !camera.hasCameraAccess {
                permissionOverlay
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            camera.start()
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { camera.errorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    camera.errorMessage = nil
                }
            }
        )) {
            Button("OK", role: .cancel) {
                camera.errorMessage = nil
            }
        } message: {
            Text(camera.errorMessage ?? "")
        }
        .onChange(of: camera.lastPhotoURL) { _, photoURL in
            if photoURL != nil {
                withAnimation { toast = "Saved to Lumen" }
            }
        }
    }

    private var topBar: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("LUMEN")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .tracking(2.2)
                HStack(spacing: 5) {
                    Circle()
                        .fill(camera.isSessionRunning ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text(camera.isSessionRunning ? "READY TO SHOOT" : "STARTING CAMERA")
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .tracking(1.1)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }

            Spacer()

            HStack(spacing: 8) {
                Menu {
                    Button {
                        camera.setProRAW(false)
                    } label: {
                        if !camera.isProRAW || !camera.isProRAWAvailable {
                            Label("JPEG \(camera.photoMegapixels) MP", systemImage: "checkmark")
                        } else {
                            Text("JPEG \(camera.photoMegapixels) MP")
                        }
                    }

                    Button {
                        camera.setProRAW(true)
                    } label: {
                        if camera.isProRAW && camera.isProRAWAvailable {
                            Label("ProRAW \(camera.rawMegapixels) MP", systemImage: "checkmark")
                        } else {
                            Text(camera.isProRAWAvailable
                                 ? "ProRAW \(camera.rawMegapixels) MP"
                                 : "ProRAW unavailable")
                        }
                    }
                    .disabled(!camera.isProRAWAvailable)
                } label: {
                    HStack(spacing: 5) {
                        Text(camera.isProRAW && camera.isProRAWAvailable
                             ? "RAW \(camera.rawMegapixels)"
                             : "JPEG \(camera.photoMegapixels)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .tracking(0.6)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .frame(height: 34)
                    .padding(.horizontal, 12)
                    .background(Color.white.opacity(0.14), in: Capsule())
                }
                .disabled(camera.isCapturing)

                Button {
                    camera.showGrid.toggle()
                } label: {
                    Image(systemName: "grid")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(camera.showGrid ? .black : .white)
                        .frame(width: 34, height: 34)
                        .background(camera.showGrid ? Color.white : Color.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(.white.opacity(0.12), lineWidth: 1)
        )
    }

    private var bottomControls: some View {
        VStack(spacing: 22) {
            HStack(spacing: 12) {
                Label("Depth Bokeh", systemImage: "camera.aperture")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)

                if camera.isDepthBokehAvailable {
                    Toggle(
                        "Bokeh",
                        isOn: Binding(
                            get: { camera.isBokehEnabled },
                            set: { camera.setBokehEnabled($0) }
                        )
                    )
                    .labelsHidden()
                    .tint(.white)
                    if camera.isBokehEnabled {
                        Slider(
                            value: Binding(
                                get: { camera.bokehStrength },
                                set: { camera.setBokehStrength($0) }
                            ),
                            in: 0...1
                        )
                        .tint(.white)
                        .accessibilityLabel("Bokeh strength")
                    }
                } else {
                    Text(camera.depthStatus)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.black.opacity(0.35), in: Capsule())

            if camera.availableLenses.count > 1 {
                HStack(spacing: 4) {
                    ForEach(camera.availableLenses) { lens in
                        Button {
                            camera.switchLens(to: lens.id)
                        } label: {
                            Text(lens.title)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(camera.selectedLensID == lens.id ? .black : .white.opacity(0.85))
                                .frame(minWidth: 52, minHeight: 38)
                                .background(
                                    camera.selectedLensID == lens.id ? Color.white : Color.clear,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(camera.isCapturing)
                    }
                }
                .padding(4)
                .background(.black.opacity(0.4), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 1))
            }

            HStack(alignment: .center) {
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                        showManual.toggle()
                    }
                } label: {
                    controlButton(
                        title: showManual ? "Done" : "Manual",
                        symbol: showManual ? "checkmark" : "slider.horizontal.3",
                        isSelected: showManual
                    )
                }
                .buttonStyle(.plain)

                Spacer(minLength: 18)

                Button {
                    UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                    camera.capture()
                } label: {
                    ZStack {
                        Circle().fill(.white.opacity(0.16))
                        Circle().stroke(.white.opacity(0.9), lineWidth: 1.5).padding(4)
                        Circle().fill(.white).padding(10)
                        if camera.isCapturing {
                            ProgressView()
                                .tint(.black)
                                .scaleEffect(0.8)
                        }
                    }
                    .frame(width: 76, height: 76)
                    .shadow(color: .black.opacity(0.3), radius: 14, y: 5)
                }
                .buttonStyle(.plain)
                .disabled(camera.isCapturing || !camera.isSessionRunning)
                .opacity(camera.isSessionRunning ? 1 : 0.55)
                .accessibilityLabel(camera.isCapturing ? "Saving photo" : "Capture photo")

                Spacer(minLength: 18)

                Menu {
                    ForEach(ColorLook.allCases) { look in
                        Button {
                            camera.setLook(look)
                        } label: {
                            if camera.selectedLook == look {
                                Label(look.name, systemImage: "checkmark")
                            } else {
                                Text(look.name)
                            }
                        }
                    }
                } label: {
                    controlButton(title: camera.selectedLook.name, symbol: "camera.filters", isSelected: false)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 22)
        .padding(.bottom, 16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .stroke(.white.opacity(0.16), lineWidth: 1)
        )
    }

    private func controlButton(title: String, symbol: String, isSelected: Bool) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
            Text(title.uppercased())
                .font(.system(size: 8, weight: .bold, design: .rounded))
                .tracking(0.8)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(isSelected ? .white : .white.opacity(0.82))
        .frame(width: 84, height: 56)
        .background(isSelected ? .white.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var gridOverlay: some View {
        if camera.showGrid {
            GeometryReader { proxy in
                let width = proxy.size.width
                let height = proxy.size.height
                Path { path in
                    path.move(to: CGPoint(x: width / 2, y: 0))
                    path.addLine(to: CGPoint(x: width / 2, y: height))
                    path.move(to: CGPoint(x: 0, y: height / 2))
                    path.addLine(to: CGPoint(x: width, y: height / 2))
                }
                .stroke(Color.white.opacity(0.35), lineWidth: 0.8)

                Rectangle()
                    .stroke(Color.white.opacity(0.22), lineWidth: 1.5)
                    .allowsHitTesting(false)
                    .padding(16)
            }
            .allowsHitTesting(false)
        }
    }

    private var permissionOverlay: some View {
        ZStack {
            Color.black.opacity(0.72)
            VStack(spacing: 16) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.white)
                Text("Lumen needs camera access")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                Text("Enable camera access in Settings to capture photos.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.7))
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(28)
        }
        .ignoresSafeArea()
    }
}