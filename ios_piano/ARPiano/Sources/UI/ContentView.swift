import SwiftUI
import RealityKit
import ARKit

public struct ARViewContainer: UIViewRepresentable {
    @ObservedObject var coordinator: PianoAppCoordinator
    
    public func makeUIView(context: Context) -> ARView {
        let arView = coordinator.surfaceManager.arView
        
        let tapGesture = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        arView.addGestureRecognizer(tapGesture)
        
        // Drag / Pan gesture with 1 finger to move/slide keyboard along the desk in real time
        let panGesture = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        panGesture.maximumNumberOfTouches = 1
        arView.addGestureRecognizer(panGesture)
        
        // Pinch gesture to resize keyboard directly on table
        let pinchGesture = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        arView.addGestureRecognizer(pinchGesture)
        
        // Rotation gesture with two fingers to rotate keyboard on table
        let rotationGesture = UIRotationGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleRotation(_:)))
        arView.addGestureRecognizer(rotationGesture)
        
        return arView
    }
    
    public func updateUIView(_ uiView: ARView, context: Context) {}
    
    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
    
    public class Coordinator: NSObject {
        let parent: ARViewContainer
        private var initialWidth: Float = 0.68
        
        init(_ parent: ARViewContainer) {
            self.parent = parent
        }
        
        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            let location = gesture.location(in: gesture.view)
            parent.coordinator.handleScreenTap(at: location)
        }
        
        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard parent.coordinator.isAdjustingPlacement else { return }
            let location = gesture.location(in: gesture.view)
            if gesture.state == .began || gesture.state == .changed {
                parent.coordinator.surfaceManager.placePianoAtScreenPoint(location)
            }
        }
        
        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            let coordinator = parent.coordinator
            if gesture.state == .began {
                initialWidth = (coordinator.surfaceManager.pianoEntity?.physicalWidth) ?? (coordinator.keyboardScaleCm / 100.0)
            } else if gesture.state == .changed {
                let newWidth = initialWidth * Float(gesture.scale)
                coordinator.setKeyboardWidthMeters(newWidth)
            }
        }
        
        @objc func handleRotation(_ gesture: UIRotationGestureRecognizer) {
            if gesture.state == .changed {
                let deltaDegrees = Float(gesture.rotation * 180.0 / .pi)
                parent.coordinator.surfaceManager.rotatePiano(byDegrees: deltaDegrees)
                gesture.rotation = 0.0
            }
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
            
            // 2. Fingertip Tracking 2D Debug Overlay
            FingertipsOverlayView(fingertips: coordinator.trackedFingertips)
                .allowsHitTesting(false)
            
            // 3. Modern Glassmorphic HUD Controls
            VStack {
                topStatusBar
                
                if coordinator.isAdjustingPlacement {
                    placementTipBanner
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
                    .foregroundColor(.white.opacity(0.8))
            }
            Spacer()
            
            // Preset tag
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
    
    private var placementTipBanner: some View {
        HStack {
            Image(systemName: "hand.tap.fill")
                .foregroundColor(.yellow)
            Text("Tap anywhere on your desk to place piano. Pinch with 2 fingers to resize.")
                .font(.caption)
                .fontWeight(.medium)
                .foregroundColor(.white)
            Spacer()
            Button("Done") {
                coordinator.isAdjustingPlacement = false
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
            Text("Play Note:")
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
                Button {
                    coordinator.isAdjustingPlacement.toggle()
                } label: {
                    Label(coordinator.isAdjustingPlacement ? "Placing..." : "Move Piano", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                        .font(.caption)
                        .fontWeight(.medium)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(coordinator.isAdjustingPlacement ? Color.yellow : Color.blue.opacity(0.8))
                        .foregroundColor(coordinator.isAdjustingPlacement ? .black : .white)
                        .cornerRadius(12)
                }
                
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
                
                Button {
                    coordinator.trainer.isEnabled.toggle()
                    coordinator.updateGuideHighlight()
                } label: {
                    Label(coordinator.trainer.isEnabled ? "Training ON" : "Trainer", systemImage: "graduationcap.fill")
                        .font(.caption)
                        .fontWeight(.medium)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(coordinator.trainer.isEnabled ? Color.orange : Color.black.opacity(0.5))
                        .foregroundColor(.white)
                        .cornerRadius(12)
                }
                
                Spacer()
                
                // Quick size slider (cm)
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
            
            // Preset Picker (25, 49, 61, 88 Keys)
            Picker("Layout", selection: $coordinator.currentPreset) {
                Text("25k").tag(KeyboardLayoutPreset.keys25)
                Text("49k").tag(KeyboardLayoutPreset.keys49)
                Text("61k").tag(KeyboardLayoutPreset.keys61)
                Text("88 Keys").tag(KeyboardLayoutPreset.full88)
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
                let screenX = tip.normalizedPoint.x * geo.size.width
                let screenY = tip.normalizedPoint.y * geo.size.height
                
                Circle()
                    .stroke(Color.cyan, lineWidth: 2)
                    .background(Circle().fill(Color.white.opacity(0.6)))
                    .frame(width: 16, height: 16)
                    .position(x: screenX, y: screenY)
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
                
                Section(header: Text("Touch & Hit Accuracy (Anti-False Trigger)")) {
                    HStack {
                        Text("Touch Sensitivity")
                        Slider(value: $coordinator.tapDetector.sensitivity, in: 0.1...1.0)
                    }
                    HStack {
                        Text("Contact Height (cm)")
                        Slider(
                            value: Binding(
                                get: { Double(coordinator.tapDetector.contactThresholdMeters * 100.0) },
                                set: {
                                    coordinator.tapDetector.contactThresholdMeters = Float($0) / 100.0
                                    coordinator.tapDetector.releaseThresholdMeters = Float($0) * 1.6 / 100.0
                                }
                            ),
                            in: 0.5...3.0,
                            step: 0.2
                        )
                        Text(String(format: "%.1f cm", coordinator.tapDetector.contactThresholdMeters * 100.0))
                            .font(.caption)
                    }
                    Text("Finger must come within this physical distance of the table to trigger sound. Prevents ghost hits in mid-air.")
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
                }
            }
            .navigationTitle("AR Piano Settings")
            .navigationBarItems(trailing: Button("Done") { dismiss() })
        }
    }
}
