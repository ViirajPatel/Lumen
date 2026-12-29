import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var camera = CameraManager()
    @State private var showManual = false
    @State private var toast: String?

    var body: some View {
        ZStack {
            CameraPreview(session: camera.session)
                .ignoresSafeArea()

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
                    ManualControlsView(camera: camera)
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
                withAnimation { toast = "Saved" }
            }
        }
    }

    private var topBar: some View {
        HStack {
            Button {
                camera.isProRAW.toggle()
                camera.setProRAW(camera.isProRAW)
            } label: {
                Text(camera.isProRAW ? "PRO" : "AUTO")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(.black.opacity(0.35), in: Capsule())
                    .overlay(
                        Capsule().stroke(Color.white.opacity(0.25), lineWidth: 0.8)
                    )
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)

            Spacer()

            Button {
                camera.showGrid.toggle()
            } label: {
                Image(systemName: camera.showGrid ? "grid.3x3.fill" : "grid.3x3")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(.black.opacity(0.35), in: Circle())
                    .overlay(
                        Circle().stroke(Color.white.opacity(0.22), lineWidth: 0.8)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
        .overlay(alignment: .top) {
            LinearGradient(
                colors: [.black.opacity(0.5), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 90)
            .allowsHitTesting(false)
        }
    }

    private var bottomControls: some View {
        VStack(spacing: 18) {
            HStack {
                Button {
                    withAnimation { showManual.toggle() }
                } label: {
                    Label(showManual ? "Done" : "Manual",
                          systemImage: showManual ? "check" : "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.black.opacity(0.35), in: Capsule())
                        .overlay(
                            Capsule().stroke(Color.white.opacity(0.22), lineWidth: 0.8)
                        )
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)

                Spacer()

                Menu {
                    Button("Lumen") { camera.selectedLook = .lumen }
                    Button("Hasselblad-inspired") { camera.selectedLook = .hasselblad }
                    Button("Mono") { camera.selectedLook = .mono }
                } label: {
                    Label("Look", systemImage: "paintpalette")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.black.opacity(0.35), in: Capsule())
                        .overlay(
                            Capsule().stroke(Color.white.opacity(0.22), lineWidth: 0.8)
                        )
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
            }

            if camera.availableLenses.count > 1 {
                HStack(spacing: 12) {
                    ForEach(camera.availableLenses) { lens in
                        Button {
                            camera.switchLens(to: lens.id)
                        } label: {
                            Text(lens.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(camera.selectedLensID == lens.id ? .black : .white)
                                .frame(minWidth: 42, minHeight: 34)
                                .background(
                                    camera.selectedLensID == lens.id ? Color.white : Color.black.opacity(0.45),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(camera.isCapturing)
                    }
                }
            }

            Button {
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                camera.capture()
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.16))
                    Circle()
                        .stroke(Color.white.opacity(0.9), lineWidth: 2.5)
                        .padding(5)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 58, height: 58)
                }
                .frame(width: 82, height: 82)
                .opacity(camera.isCapturing ? 0.7 : 1)
            }
            .buttonStyle(.plain)
            .disabled(camera.isCapturing)

            Spacer(minLength: 8)
        }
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