import SwiftUI
import RealityKit
import ARKit
import UIKit

public struct ARViewContainer: UIViewRepresentable {
    @ObservedObject var coordinator: PianoAppCoordinator

    public func makeUIView(context: Context) -> ARView {
        let arView = coordinator.surfaceManager.arView

        // Tap = play key or place piano
        let tapGesture = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        arView.addGestureRecognizer(tapGesture)

        // 1-finger pan = move piano (always active, moves piano when isMovingPiano)
        let panGesture = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        panGesture.minimumNumberOfTouches = 1
        panGesture.maximumNumberOfTouches = 1
        arView.addGestureRecognizer(panGesture)

        // 2-finger pinch = resize
        let pinchGesture = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        arView.addGestureRecognizer(pinchGesture)

        // 2-finger rotation = rotate
        let rotationGesture = UIRotationGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleRotation(_:)))
        arView.addGestureRecognizer(rotationGesture)

        // Allow simultaneous pinch + rotation
        pinchGesture.delegate = context.coordinator
        rotationGesture.delegate = context.coordinator

        return arView
    }

    public func updateUIView(_ uiView: ARView, context: Context) {}

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let parent: ARViewContainer
        private var initialWidth: Float = 0.68

        init(_ parent: ARViewContainer) {
            self.parent = parent
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            let loc = gesture.location(in: gesture.view)
            parent.coordinator.handleScreenTap(at: loc)
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            let loc = gesture.location(in: gesture.view)
            parent.coordinator.handlePanDrag(at: loc, state: gesture.state)
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            let coord = parent.coordinator
            if gesture.state == .began {
                initialWidth = coord.surfaceManager.pianoEntity?.physicalWidth ?? (coord.keyboardScaleCm / 100.0)
            } else if gesture.state == .changed {
                let newWidth = initialWidth * Float(gesture.scale)
                coord.setKeyboardWidthMeters(newWidth)
            }
        }

        @objc func handleRotation(_ gesture: UIRotationGestureRecognizer) {
            if gesture.state == .changed {
                parent.coordinator.surfaceManager.rotatePiano(byRadians: Float(gesture.rotation))
                gesture.rotation = 0
            }
        }

        // Allow pinch + rotation simultaneously
        public func gestureRecognizer(_ gr1: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith gr2: UIGestureRecognizer) -> Bool {
            return (gr1 is UIPinchGestureRecognizer || gr1 is UIRotationGestureRecognizer) &&
                   (gr2 is UIPinchGestureRecognizer || gr2 is UIRotationGestureRecognizer)
        }
    }
}

public struct ContentView: View {
    @StateObject var coordinator = PianoAppCoordinator()
    @State private var showSettings: Bool = false

    public var body: some View {
        ZStack {
            // 1. AR Camera & 3D RealityKit Scene
            ARViewContainer(coordinator: coordinator)
                .edgesIgnoringSafeArea(.all)

            // 2. Fingertip Debug Overlay
            FingertipsOverlayView(fingertips: coordinator.trackedFingertips)
                .allowsHitTesting(false)

            // 3. HUD
            VStack {
                topStatusBar

                if coordinator.isMovingPiano {
                    moveBanner
                } else if coordinator.trainer.isEnabled, let target = coordinator.trainer.targetNote {
                    guideBanner(targetNote: target)
                }

                Spacer()

                bottomControlBar
            }
            .padding(.horizontal)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheetView(coordinator: coordinator)
        }
    }

    private var topStatusBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("AR Piano")
                    .font(.headline)
                    .foregroundColor(.white)
                Text(coordinator.surfaceManager.trackingStatus)
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.85))
            }
            Spacer()

            Text(coordinator.currentPreset.rawValue)
                .font(.caption2)
                .fontWeight(.semibold)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.5))
                .foregroundColor(.cyan)
                .cornerRadius(12)

            Button {
                showSettings = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 18))
                    .foregroundColor(.white)
                    .padding(8)
                    .background(Color.black.opacity(0.5))
                    .clipShape(Circle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Material.ultraThinMaterial)
        .cornerRadius(16)
    }

    private var moveBanner: some View {
        HStack {
            Image(systemName: "hand.draw.fill")
                .foregroundColor(.yellow)
            Text("Drag piano to new position on the desk")
                .font(.caption)
                .fontWeight(.medium)
                .foregroundColor(.white)
            Spacer()
            Button("Done") {
                coordinator.isMovingPiano = false
            }
            .font(.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.yellow)
            .foregroundColor(.black)
            .cornerRadius(8)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.75))
        .cornerRadius(12)
        .padding(.top, 6)
    }

    private func guideBanner(targetNote: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "music.note")
                .foregroundColor(.orange)
            Text("Play:")
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.9))
            Text(targetNote)
                .font(.title2)
                .fontWeight(.bold)
                .foregroundColor(.orange)
            Spacer()
            Text(coordinator.trainer.currentSong.title)
                .font(.caption)
                .foregroundColor(.white.opacity(0.7))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Material.ultraThinMaterial)
        .cornerRadius(14)
        .padding(.top, 6)
    }

    private var bottomControlBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                // Move piano toggle
                Button {
                    coordinator.isMovingPiano.toggle()
                } label: {
                    Label(
                        coordinator.isMovingPiano ? "Moving…" : "Move Piano",
                        systemImage: "arrow.up.and.down.and.arrow.left.and.right"
                    )
                    .font(.caption)
                    .fontWeight(.medium)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(coordinator.isMovingPiano ? Color.yellow : Color.blue.opacity(0.8))
                    .foregroundColor(coordinator.isMovingPiano ? .black : .white)
                    .cornerRadius(12)
                }

                // Re-center
                Button {
                    coordinator.surfaceManager.repositionPianoAtCenter()
                } label: {
                    Image(systemName: "scope")
                        .font(.system(size: 14))
                        .padding(8)
                        .background(Color.black.opacity(0.5))
                        .foregroundColor(.white)
                        .cornerRadius(10)
                }

                // Melody trainer
                Button {
                    coordinator.trainer.isEnabled.toggle()
                    coordinator.updateGuideHighlight()
                } label: {
                    Label(
                        coordinator.trainer.isEnabled ? "Training ON" : "Trainer",
                        systemImage: "graduationcap.fill"
                    )
                    .font(.caption)
                    .fontWeight(.medium)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(coordinator.trainer.isEnabled ? Color.orange : Color.black.opacity(0.5))
                    .foregroundColor(.white)
                    .cornerRadius(12)
                }

                Spacer()

                // Quick size slider
                HStack(spacing: 6) {
                    Image(systemName: "arrow.left.and.right")
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.8))
                    Slider(
                        value: Binding(
                            get: { Double(coordinator.keyboardScaleCm) },
                            set: { coordinator.setKeyboardWidthMeters(Float($0) / 100.0) }
                        ),
                        in: 30.0...150.0
                    )
                    .frame(width: 110)
                    Text("\(Int(coordinator.keyboardScaleCm))cm")
                        .font(.caption2)
                        .foregroundColor(.white)
                        .frame(width: 36)
                }
            }

            // Preset picker
            Picker("Layout", selection: $coordinator.currentPreset) {
                Text("25k").tag(KeyboardLayoutPreset.keys25)
                Text("49k").tag(KeyboardLayoutPreset.keys49)
                Text("61k").tag(KeyboardLayoutPreset.keys61)
                Text("88k").tag(KeyboardLayoutPreset.full88)
            }
            .pickerStyle(SegmentedPickerStyle())
            .onChange(of: coordinator.currentPreset) { newPreset in
                coordinator.changePreset(newPreset)
            }
        }
        .padding(10)
        .background(Material.ultraThinMaterial)
        .cornerRadius(16)
    }
}

public struct FingertipsOverlayView: View {
    public let fingertips: [TrackedFingertip]

    public var body: some View {
        GeometryReader { geo in
            ForEach(fingertips, id: \.id) { tip in
                let x = tip.normalizedPoint.x * geo.size.width
                let y = tip.normalizedPoint.y * geo.size.height
                Circle()
                    .stroke(Color.cyan, lineWidth: 2.5)
                    .background(Circle().fill(Color.white.opacity(0.55)))
                    .frame(width: 18, height: 18)
                    .position(x: x, y: y)
            }
        }
    }
}

public struct SettingsSheetView: View {
    @ObservedObject var coordinator: PianoAppCoordinator
    @Environment(\.dismiss) var dismiss

    public var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Keyboard Model & Keys")) {
                    Picker("Preset", selection: $coordinator.currentPreset) {
                        ForEach(KeyboardLayoutPreset.allCases) { preset in
                            Text(preset.rawValue).tag(preset)
                        }
                    }
                    .onChange(of: coordinator.currentPreset) { newPreset in
                        coordinator.changePreset(newPreset)
                    }

                    HStack {
                        Text("Width on Desk")
                        Slider(
                            value: Binding(
                                get: { Double(coordinator.keyboardScaleCm) },
                                set: { coordinator.setKeyboardWidthMeters(Float($0) / 100.0) }
                            ),
                            in: 30.0...180.0
                        )
                        Text("\(Int(coordinator.keyboardScaleCm)) cm")
                            .font(.caption)
                    }
                }

                Section(header: Text("Hand Tap Accuracy")) {
                    HStack {
                        Text("Sensitivity")
                        Slider(value: $coordinator.tapDetector.sensitivity, in: 0.1...1.0)
                        Text(String(format: "%.0f%%", coordinator.tapDetector.sensitivity * 100))
                            .font(.caption)
                            .frame(width: 36)
                    }
                    HStack {
                        Text("Contact Height")
                        Slider(
                            value: Binding(
                                get: { Double(coordinator.tapDetector.contactThresholdMeters * 100.0) },
                                set: {
                                    coordinator.tapDetector.contactThresholdMeters = Float($0) / 100.0
                                    coordinator.tapDetector.releaseThresholdMeters = Float($0) * 1.6 / 100.0
                                }
                            ),
                            in: 0.5...4.0,
                            step: 0.5
                        )
                        Text(String(format: "%.1fcm", coordinator.tapDetector.contactThresholdMeters * 100))
                            .font(.caption)
                            .frame(width: 40)
                    }
                    Text("Distance from table surface to trigger a note. Lower = must touch closer. Default ~2.5 cm.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                Section(header: Text("Instrument Sound")) {
                    Picker("Timbre", selection: $coordinator.audio.currentTimbre) {
                        ForEach(InstrumentTimbre.allCases) { timbre in
                            Text(timbre.rawValue).tag(timbre)
                        }
                    }
                    HStack {
                        Text("Volume")
                        Slider(value: $coordinator.audio.masterVolume, in: 0.1...1.0)
                    }
                }

                Section(header: Text("Melody Guide")) {
                    Picker("Song", selection: $coordinator.trainer.selectedSongIndex) {
                        ForEach(0..<MelodyTrainerModel.availableSongs.count, id: \.self) { idx in
                            Text(MelodyTrainerModel.availableSongs[idx].title).tag(idx)
                        }
                    }
                    Toggle("Enable Melody Guide", isOn: $coordinator.trainer.isEnabled)
                        .onChange(of: coordinator.trainer.isEnabled) { _ in
                            coordinator.updateGuideHighlight()
                        }
                }
            }
            .navigationTitle("AR Piano Settings")
            .navigationBarItems(trailing: Button("Done") { dismiss() })
        }
    }
}
