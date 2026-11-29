import SwiftUI
import RealityKit
import ARKit

public struct ARViewContainer: UIViewRepresentable {
    @ObservedObject var coordinator: PianoAppCoordinator
    
    public func makeUIView(context: Context) -> ARView {
        let arView = coordinator.surfaceManager.arView
        
        // Add gesture for placing or tapping piano
        let tapGesture = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        arView.addGestureRecognizer(tapGesture)
        
        return arView
    }
    
    public func updateUIView(_ uiView: ARView, context: Context) {}
    
    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
    
    public class Coordinator: NSObject {
        let parent: ARViewContainer
        
        init(_ parent: ARViewContainer) {
            self.parent = parent
        }
        
        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            let location = gesture.location(in: gesture.view)
            parent.coordinator.handleScreenTap(at: location)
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
                
                if coordinator.trainer.isEnabled, let target = coordinator.trainer.targetNote {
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
            
            // Timbre Tag
            Text(coordinator.audio.currentTimbre.rawValue)
                .font(.caption)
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
        HStack(spacing: 16) {
            Button {
                coordinator.surfaceManager.repositionPianoAtCenter()
            } label: {
                Label("Anchor", systemImage: "arrow.down.to.line.compact")
                    .font(.caption)
                    .fontWeight(.medium)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.blue.opacity(0.8))
                    .foregroundColor(.white)
                    .cornerRadius(12)
            }
            
            Button {
                coordinator.trainer.isEnabled.toggle()
                coordinator.updateGuideHighlight()
            } label: {
                Label(coordinator.trainer.isEnabled ? "Training ON" : "Trainer", systemImage: "graduationcap.fill")
                    .font(.caption)
                    .fontWeight(.medium)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(coordinator.trainer.isEnabled ? Color.orange : Color.black.opacity(0.5))
                    .foregroundColor(.white)
                    .cornerRadius(12)
            }
            
            Spacer()
            
            // Octave Selector
            Picker("Octaves", selection: $coordinator.numOctaves) {
                Text("1 Oct").tag(1)
                Text("2 Oct").tag(2)
                Text("3 Oct").tag(3)
            }
            .pickerStyle(SegmentedPickerStyle())
            .frame(width: 150)
            .onChange(of: coordinator.numOctaves) { newOctaves in
                coordinator.rebuildKeyboard(octaves: newOctaves)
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
                    .frame(width: 18, height: 18)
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
                
                Section(header: Text("Touch & Tracking Sensitivity")) {
                    HStack {
                        Text("Sensitivity")
                        Slider(value: $coordinator.tapDetector.sensitivity, in: 0.1...1.0)
                    }
                    Text("Higher sensitivity allows lighter touches to trigger sound.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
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
