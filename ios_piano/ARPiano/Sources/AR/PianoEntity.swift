import Foundation
import RealityKit
import UIKit

/// Manages 3D visual ModelEntities for piano keys, visual highlighting and key press animation.
public final class PianoEntity: Entity, HasAnchoring {
    public let model: PianoKeyboardModel
    
    public private(set) var keyEntities: [String: ModelEntity] = [:]
    public private(set) var initialYPositions: [String: Float] = [:]
    
    // Standard keyboard physical dimensions (meters)
    public let physicalWidth: Float
    public let physicalDepth: Float
    public let whiteKeyHeight: Float = 0.018
    public let blackKeyHeight: Float = 0.028
    
    public init(model: PianoKeyboardModel, physicalWidth: Float = 0.45) {
        self.model = model
        self.physicalWidth = physicalWidth
        // Standard aspect ratio for piano keys (depth ~ 15cm for 45cm 2-octave board)
        self.physicalDepth = physicalWidth * 0.35
        super.init()
        build3DKeyboard()
    }
    
    required init() {
        fatalError("Use init(model:physicalWidth:) instead")
    }
    
    private func build3DKeyboard() {
        let boardEntity = Entity()
        boardEntity.name = "PianoKeysContainer"
        
        let whiteMaterial = SimpleMaterial(color: UIColor(white: 0.96, alpha: 0.95), roughness: 0.2, isMetallic: false)
        let blackMaterial = SimpleMaterial(color: UIColor(white: 0.12, alpha: 0.98), roughness: 0.3, isMetallic: false)
        
        // 1. Generate White Keys
        for key in model.whiteKeys {
            let keyW = (key.u1 - key.u0) * physicalWidth
            let keyD = physicalDepth
            let mesh = MeshResource.generateBox(width: keyW * 0.96, height: whiteKeyHeight, depth: keyD, cornerRadius: 0.002)
            let keyEntity = ModelEntity(mesh: mesh, materials: [whiteMaterial])
            
            // Position centered in key slot
            let localX = (key.centerU - 0.5) * physicalWidth
            let localZ = (key.centerV - 0.5) * physicalDepth
            let localY = whiteKeyHeight * 0.5
            
            keyEntity.position = SIMD3<Float>(localX, localY, localZ)
            keyEntity.name = key.name
            
            boardEntity.addChild(keyEntity)
            keyEntities[key.name] = keyEntity
            initialYPositions[key.name] = localY
        }
        
        // 2. Generate Black Keys
        for key in model.blackKeys {
            let keyW = (key.u1 - key.u0) * physicalWidth
            let keyD = (key.v1 - key.v0) * physicalDepth
            let mesh = MeshResource.generateBox(width: keyW * 0.92, height: blackKeyHeight, depth: keyD, cornerRadius: 0.002)
            let keyEntity = ModelEntity(mesh: mesh, materials: [blackMaterial])
            
            let localX = (key.centerU - 0.5) * physicalWidth
            // Black keys are located at the back half of the keyboard
            let localZ = (key.centerV - 0.5) * physicalDepth
            let localY = blackKeyHeight * 0.5 + 0.002
            
            keyEntity.position = SIMD3<Float>(localX, localY, localZ)
            keyEntity.name = key.name
            
            boardEntity.addChild(keyEntity)
            keyEntities[key.name] = keyEntity
            initialYPositions[key.name] = localY
        }
        
        // Base plate (chassis)
        let baseMesh = MeshResource.generateBox(width: physicalWidth * 1.02, height: 0.008, depth: physicalDepth * 1.04, cornerRadius: 0.004)
        let baseMaterial = SimpleMaterial(color: UIColor(red: 0.15, green: 0.16, blue: 0.18, alpha: 1.0), roughness: 0.5, isMetallic: false)
        let baseEntity = ModelEntity(mesh: baseMesh, materials: [baseMaterial])
        baseEntity.position = SIMD3<Float>(0, 0.004, 0)
        boardEntity.addChild(baseEntity)
        
        addChild(boardEntity)
    }
    
    /// Visual and physical depression feedback when key is pressed
    public func setKeyPressed(_ noteName: String, isPressed: Bool) {
        guard let entity = keyEntities[noteName],
              let initialY = initialYPositions[noteName] else { return }
        
        let isBlack = model.keysByName[noteName]?.isBlack ?? false
        
        if isPressed {
            // Press down by ~4mm
            entity.position.y = initialY - 0.004
            let activeColor = isBlack ? UIColor.systemCyan : UIColor.systemGreen
            entity.model?.materials = [SimpleMaterial(color: activeColor, roughness: 0.1, isMetallic: false)]
        } else {
            // Return to resting position
            entity.position.y = initialY
            let defaultColor = isBlack ? UIColor(white: 0.12, alpha: 0.98) : UIColor(white: 0.96, alpha: 0.95)
            entity.model?.materials = [SimpleMaterial(color: defaultColor, roughness: 0.25, isMetallic: false)]
        }
    }
    
    /// Highlight key for melody guide mode
    public func highlightGuideKey(_ noteName: String?) {
        for (name, entity) in keyEntities {
            let isBlack = model.keysByName[name]?.isBlack ?? false
            if name == noteName {
                let guideColor = UIColor.systemOrange
                entity.model?.materials = [SimpleMaterial(color: guideColor, roughness: 0.1, isMetallic: false)]
            } else {
                let defaultColor = isBlack ? UIColor(white: 0.12, alpha: 0.98) : UIColor(white: 0.96, alpha: 0.95)
                entity.model?.materials = [SimpleMaterial(color: defaultColor, roughness: 0.25, isMetallic: false)]
            }
        }
    }
}
