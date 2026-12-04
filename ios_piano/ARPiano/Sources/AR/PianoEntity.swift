import Foundation
import RealityKit
import UIKit

/// The 3D keyboard: thin, flat keys that lie directly on the real surface.
///
/// The keys are deliberately almost flat (a few millimetres): the fingers hit the real
/// table, so tall virtual keys would only hide them. Built once at real piano size;
/// resizing is done by scaling `root`, never by rebuilding meshes.
final class PianoBoard {
    let root = Entity()
    let model: PianoKeyboardModel

    /// Size in meters at scale 1.0.
    let baseWidth: Float
    let baseDepth: Float

    private static let plateHeight: Float = 0.001
    private static let whiteKeyHeight: Float = 0.003
    private static let blackKeyHeight: Float = 0.006

    private var keyEntities: [String: ModelEntity] = [:]
    private var pressedNotes = Set<String>()
    private var guideNote: String?

    private var whiteMaterial: Material
    private var blackMaterial: Material
    private var pressedWhiteMaterial: Material
    private var pressedBlackMaterial: Material
    private var guideMaterial: Material

    init(model: PianoKeyboardModel, opacity: Float) {
        self.model = model
        self.baseWidth = model.baseWidth
        self.baseDepth = model.baseDepth

        whiteMaterial = Self.makeMaterial(UIColor(white: 0.97, alpha: 1.0), opacity: opacity)
        blackMaterial = Self.makeMaterial(UIColor(white: 0.07, alpha: 1.0), opacity: min(1.0, opacity + 0.15))
        pressedWhiteMaterial = Self.makeMaterial(UIColor.systemGreen, opacity: 0.95, glow: true)
        pressedBlackMaterial = Self.makeMaterial(UIColor.systemTeal, opacity: 0.95, glow: true)
        guideMaterial = Self.makeMaterial(UIColor.systemOrange, opacity: 0.95, glow: true)

        build()
    }

    // MARK: - Build

    private static func makeMaterial(_ color: UIColor, opacity: Float, glow: Bool = false) -> Material {
        var material = PhysicallyBasedMaterial()
        material.baseColor = PhysicallyBasedMaterial.BaseColor(tint: color)
        material.roughness = PhysicallyBasedMaterial.Roughness(floatLiteral: 0.45)
        material.metallic = PhysicallyBasedMaterial.Metallic(floatLiteral: 0.0)
        if glow {
            material.emissiveColor = PhysicallyBasedMaterial.EmissiveColor(color: color)
            material.emissiveIntensity = 0.8
        }
        if opacity < 0.99 {
            let clamped = max(0.05, opacity)
            material.blending = .transparent(opacity: PhysicallyBasedMaterial.Opacity(floatLiteral: clamped))
        }
        return material
    }

    private func build() {
        let whiteWidth = baseWidth / Float(max(1, model.whiteKeys.count))

        // Dark base plate so the keys read well on any table.
        let plateMesh = MeshResource.generateBox(
            width: baseWidth + 0.008,
            height: Self.plateHeight,
            depth: baseDepth + 0.008
        )
        let plate = ModelEntity(
            mesh: plateMesh,
            materials: [Self.makeMaterial(UIColor(white: 0.03, alpha: 1.0), opacity: 0.55)]
        )
        plate.position = SIMD3<Float>(0.0, Self.plateHeight * 0.5, 0.0)
        root.addChild(plate)

        // All white keys share one mesh, all black keys another.
        let whiteMesh = MeshResource.generateBox(
            width: whiteWidth * 0.94,
            height: Self.whiteKeyHeight,
            depth: baseDepth,
            cornerRadius: 0.0008
        )
        for key in model.whiteKeys {
            let entity = ModelEntity(mesh: whiteMesh, materials: [whiteMaterial])
            entity.position = SIMD3<Float>(
                (key.centerU - 0.5) * baseWidth,
                Self.plateHeight + Self.whiteKeyHeight * 0.5,
                0.0
            )
            root.addChild(entity)
            keyEntities[key.name] = entity

            if key.name.hasPrefix("C") {
                addLabel(key.name, to: entity)
            }
        }

        if let sample = model.blackKeys.first {
            let blackDepth = (sample.v1 - sample.v0) * baseDepth
            let blackMesh = MeshResource.generateBox(
                width: (sample.u1 - sample.u0) * baseWidth,
                height: Self.blackKeyHeight,
                depth: blackDepth,
                cornerRadius: 0.0008
            )
            for key in model.blackKeys {
                let entity = ModelEntity(mesh: blackMesh, materials: [blackMaterial])
                entity.position = SIMD3<Float>(
                    (key.centerU - 0.5) * baseWidth,
                    Self.plateHeight + Self.blackKeyHeight * 0.5,
                    (key.centerV - 0.5) * baseDepth
                )
                root.addChild(entity)
                keyEntities[key.name] = entity
            }
        }
    }

    /// Flat note name ("C4") printed at the player end of a white key.
    private func addLabel(_ text: String, to keyEntity: ModelEntity) {
        // Generate at a comfortable font size and scale down: tiny fonts tessellate badly.
        let fontSize: CGFloat = 0.1
        let scale: Float = 0.085
        let mesh = MeshResource.generateText(
            text,
            extrusionDepth: 0.002,
            font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
            containerFrame: .zero,
            alignment: .center,
            lineBreakMode: .byTruncatingTail
        )
        let label = ModelEntity(mesh: mesh, materials: [UnlitMaterial(color: UIColor(white: 0.25, alpha: 1.0))])
        label.scale = SIMD3<Float>(repeating: scale)
        // Lay the text flat: its "up" points away from the player, its face points to the sky.
        label.orientation = simd_quatf(angle: -Float.pi / 2.0, axis: SIMD3<Float>(1.0, 0.0, 0.0))

        // After the rotation a mesh point (x, y, z) ends up at (x, z, -y).
        let center = mesh.bounds.center
        let rotatedCenter = SIMD3<Float>(center.x, center.z, -center.y) * scale
        let target = SIMD3<Float>(0.0, Self.whiteKeyHeight * 0.5 + 0.0003, baseDepth * 0.5 - 0.016)
        label.position = target - rotatedCenter
        keyEntity.addChild(label)
    }

    // MARK: - State

    func setPressed(_ noteName: String, isPressed: Bool) {
        if isPressed {
            pressedNotes.insert(noteName)
        } else {
            pressedNotes.remove(noteName)
        }
        refresh(noteName)
    }

    func releaseAllKeys() {
        let notes = pressedNotes
        pressedNotes.removeAll()
        for note in notes {
            refresh(note)
        }
    }

    func setGuideNote(_ noteName: String?) {
        guard noteName != guideNote else { return }
        let previous = guideNote
        guideNote = noteName
        if let previous = previous { refresh(previous) }
        if let noteName = noteName { refresh(noteName) }
    }

    func setOpacity(_ opacity: Float) {
        whiteMaterial = Self.makeMaterial(UIColor(white: 0.97, alpha: 1.0), opacity: opacity)
        blackMaterial = Self.makeMaterial(UIColor(white: 0.07, alpha: 1.0), opacity: min(1.0, opacity + 0.15))
        for name in keyEntities.keys {
            refresh(name)
        }
    }

    private func refresh(_ noteName: String) {
        guard let entity = keyEntities[noteName] else { return }
        let isBlack = model.keysByName[noteName]?.isBlack ?? false

        let material: Material
        if pressedNotes.contains(noteName) {
            material = isBlack ? pressedBlackMaterial : pressedWhiteMaterial
        } else if noteName == guideNote {
            material = guideMaterial
        } else {
            material = isBlack ? blackMaterial : whiteMaterial
        }
        entity.model?.materials = [material]
    }
}
