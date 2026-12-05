import SwiftUI
import RealityKit
import ARKit
import UIKit

// MARK: - AR view + gestures

struct ARViewContainer: UIViewRepresentable {
    let coordinator: PianoAppCoordinator

    func makeUIView(context: Context) -> ARView {
        let arView = coordinator.surface.arView
        let handler = context.coordinator

        let tap = UITapGestureRecognizer(target: handler, action: #selector(GestureHandler.handleTap(_:)))
        let pinch = UIPinchGestureRecognizer(target: handler, action: #selector(GestureHandler.handlePinch(_:)))
        let rotation = UIRotationGestureRecognizer(target: handler, action: #selector(GestureHandler.handleRotation(_:)))
        pinch.delegate = handler
        rotation.delegate = handler

        arView.addGestureRecognizer(tap)
        arView.addGestureRecognizer(pinch)
        arView.addGestureRecognizer(rotation)
        return arView
    }

    func updateUIView(_ uiView: ARView, context: Context) {}

    func makeCoordinator() -> GestureHandler {
        GestureHandler(coordinator: coordinator)
    }

    final class GestureHandler: NSObject, UIGestureRecognizerDelegate {
        private let coordinator: PianoAppCoordinator
        private var pinchStartScale: Float = 1.0

        init(coordinator: PianoAppCoordinator) {
            self.coordinator = coordinator
        }

        /// Tap: place the piano (while previewing) or play the key under the finger.
        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            coordinator.handleScreenTap(at: gesture.location(in: gesture.view))
        }

        /// Pinch: resize the keyboard.
        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:
                pinchStartScale = coordinator.scale
            case .changed:
                coordinator.setScale(pinchStartScale * Float(gesture.scale))
            default:
                break
            }
        }

        /// Two-finger twist: rotate the keyboard on the table.
        @objc func handleRotation(_ gesture: UIRotationGestureRecognizer) {
            guard gesture.state == .changed else { return }
            // Clockwise on screen = negative rotation around the up axis.
            coordinator.rotatePiano(by: -Float(gesture.rotation))
            gesture.rotation = 0
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            let twoFinger: (UIGestureRecognizer) -> Bool = {
                $0 is UIPinchGestureRecognizer || $0 is UIRotationGestureRecognizer
            }
            return twoFinger(gestureRecognizer) && twoFinger(other)
        }
    }
}

// MARK: - Main screen

struct ContentView: View {
    @StateObject private var coordinator = PianoAppCoordinator()
    @State private var showSettings = false

    var body: some View {
        ZStack {
            ARViewContainer(coordinator: coordinator)
                .ignoresSafeArea()

            if coordinator.showFingers && coordinator.placement == .placed {
                FingerOverlayView(model: coordinator.overlay, showHeights: coordinator.showHeights)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            if coordinator.placement != .placed {
                CrosshairView(found: coordinator.placement == .preview)
                    .allowsHitTesting(false)
            }

            if let text = coordinator.calibrationText {
                Text(text)
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .foregroundColor(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 16))
                    .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                bottomBar
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheetView(coordinator: coordinator)
        }
        .onAppear {
            // Hands are on the table, not on the screen – never let the display sleep.
            UIApplication.shared.isIdleTimerDisabled = true
        }
    }

    // MARK: Top

    private var topBar: some View {
        HStack(alignment: .top, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(coordinator.statusIsGood ? Color.green : Color.orange)
                    .frame(width: 9, height: 9)
                Text(coordinator.statusText)
                    .font(.footnote.weight(.medium))
                    .foregroundColor(.white)
                    .lineLimit(2)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())

            if coordinator.trainer.isEnabled, let target = coordinator.trainer.targetNote {
                HStack(spacing: 6) {
                    Image(systemName: "music.note")
                    Text("Нота: \(target)")
                        .fontWeight(.bold)
                    Text(coordinator.trainer.progressText)
                        .foregroundColor(.white.opacity(0.7))
                }
                .font(.footnote)
                .foregroundColor(.orange)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
            }

            Spacer(minLength: 0)

            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 17))
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
            }
        }
    }

    // MARK: Bottom

    @ViewBuilder
    private var bottomBar: some View {
        if coordinator.placement == .placed {
            HStack(spacing: 8) {
                barButton("Переместить", icon: "arrow.up.and.down.and.arrow.left.and.right") {
                    coordinator.movePiano()
                }
                barButton("180°", icon: "arrow.triangle.2.circlepath") {
                    coordinator.flipPiano()
                }
                barButton(
                    "Тренер",
                    icon: "graduationcap.fill",
                    active: coordinator.trainer.isEnabled
                ) {
                    coordinator.trainer.isEnabled.toggle()
                }

                Spacer(minLength: 0)

                HStack(spacing: 4) {
                    sizeButton("minus") { coordinator.setScale(coordinator.scale / 1.05) }
                    Text("\(Int(coordinator.widthCm.rounded())) см")
                        .font(.footnote.monospacedDigit())
                        .foregroundColor(.white)
                        .frame(minWidth: 52)
                    sizeButton("plus") { coordinator.setScale(coordinator.scale * 1.05) }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: Capsule())
            }
        } else {
            HStack(spacing: 10) {
                Text("Щипок — размер, поворот двумя пальцами — угол")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.9))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())

                Spacer(minLength: 0)

                barButton("180°", icon: "arrow.triangle.2.circlepath") {
                    coordinator.flipPiano()
                }

                Button {
                    coordinator.placePiano()
                } label: {
                    Label("Поставить здесь", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(
                            coordinator.placement == .preview ? Color.green : Color.gray.opacity(0.6),
                            in: Capsule()
                        )
                }
                .disabled(coordinator.placement != .preview)
            }
        }
    }

    private func barButton(
        _ title: String,
        icon: String,
        active: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.footnote.weight(.medium))
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background {
                    if active {
                        Capsule().fill(Color.orange)
                    } else {
                        Capsule().fill(.ultraThinMaterial)
                    }
                }
        }
    }

    private func sizeButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 32, height: 30)
        }
    }
}

// MARK: - Overlays

/// Target mark in the screen centre: the piano is placed on the surface it points at.
struct CrosshairView: View {
    let found: Bool

    var body: some View {
        ZStack {
            Circle()
                .stroke(found ? Color.green : Color.white.opacity(0.8), lineWidth: 2)
                .frame(width: 34, height: 34)
            Circle()
                .fill(found ? Color.green : Color.white.opacity(0.8))
                .frame(width: 5, height: 5)
        }
    }
}

/// Fingertip markers: grey = away, yellow = hovering, orange = close, green = pressing.
struct FingerOverlayView: View {
    @ObservedObject var model: FingerOverlayModel
    let showHeights: Bool

    var body: some View {
        GeometryReader { geo in
            ForEach(model.dots) { dot in
                ZStack {
                    Circle()
                        .fill(color(for: dot.level).opacity(0.55))
                        .frame(width: 14, height: 14)
                    Circle()
                        .stroke(color(for: dot.level), lineWidth: 2)
                        .frame(width: 14, height: 14)
                    if showHeights, let mm = dot.heightMM {
                        Text("\(mm)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(.white)
                            .padding(.horizontal, 3)
                            .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
                            .offset(y: -17)
                    }
                }
                .position(x: dot.point.x * geo.size.width, y: dot.point.y * geo.size.height)
            }
        }
    }

    private func color(for level: FingerDot.Level) -> Color {
        switch level {
        case .away: return .gray
        case .hovering: return .yellow
        case .near: return .orange
        case .pressed: return .green
        }
    }
}

// MARK: - Settings

struct SettingsSheetView: View {
    @ObservedObject var coordinator: PianoAppCoordinator
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Клавиатура")) {
                    Picker("Раскладка", selection: $coordinator.preset) {
                        ForEach(KeyboardLayoutPreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Ширина на столе: \(Int(coordinator.widthCm.rounded())) см")
                        Slider(
                            value: Binding(
                                get: { coordinator.widthCm },
                                set: { coordinator.setWidthCm($0) }
                            ),
                            in: coordinator.widthRangeCm
                        )
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Непрозрачность клавиш: \(Int((coordinator.keyOpacity * 100).rounded()))%")
                        Slider(value: $coordinator.keyOpacity, in: 0.2...1.0)
                    }
                }

                Section(
                    header: Text("Касание пальцев (LiDAR)"),
                    footer: Text("Калибровка измеряет, как датчик видит ваши пальцы, лежащие на столе; дальше уровень стола для каждого пальца подстраивается сам во время игры. Если ноты срабатывают сами — уменьшите порог, если не срабатывают — увеличьте. Включите «Высоту в мм», чтобы видеть измерения: у лежащего пальца должно быть около 0. «Запись диагностики» 15 секунд сохраняет измерения в файл, которым можно поделиться.")
                ) {
                    Button {
                        dismiss()
                        coordinator.startCalibration()
                    } label: {
                        Label(
                            coordinator.isCalibrated ? "Откалибровать заново" : "Калибровка касания",
                            systemImage: "hand.point.down.fill"
                        )
                    }
                    .disabled(coordinator.placement != .placed)

                    if coordinator.isCalibrated {
                        Button("Сбросить калибровку", role: .destructive) {
                            coordinator.resetCalibration()
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Порог касания: \(Int(coordinator.touchThresholdMM.rounded())) мм")
                        Slider(value: $coordinator.touchThresholdMM, in: 3...25, step: 1)
                    }

                    Toggle("Показывать точки пальцев", isOn: $coordinator.showFingers)
                    Toggle("Высота в мм у точек", isOn: $coordinator.showHeights)
                    Toggle("Руки поверх клавиш", isOn: $coordinator.handOcclusion)

                    Button {
                        dismiss()
                        coordinator.startDiagnosticLog()
                    } label: {
                        Label("Запись диагностики (15 с)", systemImage: "waveform.path.ecg")
                    }
                    .disabled(coordinator.placement != .placed || coordinator.isLogging)

                    if let url = coordinator.logURL {
                        ShareLink(item: url) {
                            Label("Поделиться записью", systemImage: "square.and.arrow.up")
                        }
                    }
                }

                Section(header: Text("Звук")) {
                    Picker("Тембр", selection: $coordinator.timbre) {
                        ForEach(InstrumentTimbre.allCases) { timbre in
                            Text(timbre.title).tag(timbre)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Громкость: \(Int((coordinator.volume * 100).rounded()))%")
                        Slider(value: $coordinator.volume, in: 0.1...1.0)
                    }
                }

                Section(header: Text("Тренер мелодий")) {
                    Toggle("Подсвечивать следующую ноту", isOn: $coordinator.trainer.isEnabled)
                    Picker("Мелодия", selection: $coordinator.trainer.selectedSongIndex) {
                        ForEach(MelodyTrainer.availableSongs.indices, id: \.self) { index in
                            Text(MelodyTrainer.availableSongs[index].title).tag(index)
                        }
                    }
                }

                Section {
                    Button("Сбросить AR и найти стол заново", role: .destructive) {
                        dismiss()
                        coordinator.resetAR()
                    }
                }
            }
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
