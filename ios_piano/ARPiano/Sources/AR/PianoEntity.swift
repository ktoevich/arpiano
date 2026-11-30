import Foundation
import RealityKit
import UIKit

/// Manages 3D visual ModelEntities for piano keys, visual highlighting, scale and key press animation.
public final class PianoEntity: Entity, HasAnchoring {
    public let model: PianoKeyboardModel
    
    public private(set) var keyEntities: [String: ModelEntity] = [:]
    public private(set) var initialYPositions: [String: Float] = [:]
    
    public var physicalWidth: Float
    public var physicalDepth: Float
    public let whiteKeyHeight: Float = 0.016
    public let blackKeyHeight: Float = 0.026
    
    private let boardContainer = Entity()
    
    public init(model: PianoKeyboardModel, physicalWidth: Float? = nil) {
        self.model = model
        let width = physicalWidth ?? model.preset.defaultWidth
        self.physicalWidth = width
        // Proportional key depth: ~14cm depth for 25-key, ~16cm for 88-key
        self.physicalDepth = min(0.20, max(0.12, width * (model.preset == .full88 ? 0.16 : 0.32)))
        super.init()
        addChild(boardContainer)
        build3DKeyboard()
    }
    
    required init() {
        fatalError("Use init(model:physicalWidth:) instead")
    }
    
    public func updateScale(newWidth: Float) {
        self.physicalWidth = max(0.25, min(2.0, newWidth))
        self.physicalDepth = min(0.20, max(0.12, physicalWidth * (model.preset == .full88 ? 0.16 : 0.32)))
        
        // Clear previous entities and rebuild
        boardContainer.children.removeAll()
        keyEntities.removeAll()
        initialYPositions.removeAll()
        build3DKeyboard()
    }
    
    private func build3DKeyboard() {
        let whiteMaterial = SimpleMaterial(color: UIColor(white: 0.96, alpha: 0.95), roughness: 0.2, isMetallic: false)
        let blackMaterial = SimpleMaterial(color: UIColor(white: 0.12, alpha: 0.98), roughness: 0.3, isMetallic: false)
        
        // 1. Generate White Keys
        for key in model.whiteKeys {
            let keyW = (key.u1 - key.u0) * physicalWidth
            let keyD = physicalDepth
            let mesh = MeshResource.generateBox(width: keyW * 0.96, height: whiteKeyHeight, depth: keyD, cornerRadius: 0.002)
            let keyEntity = ModelEntity(mesh: mesh, materials: [whiteMaterial])
            
            // Add CollisionComponent with box shape so arView.entity(at:) and hitTest detect touches!
            keyEntity.components.set(CollisionComponent(shapes: [.generateBox(width: keyW * 0.96, height: whiteKeyHeight * 2.0, depth: keyD)]))
            
            let localX = (key.centerU - 0.5) * physicalWidth
            let localZ = (key.centerV - 0.5) * physicalDepth
            let localY = whiteKeyHeight * 0.5
            
            keyEntity.position = SIMD3<Float>(localX, localY, localZ)
            keyEntity.name = key.name
            
            boardContainer.addChild(keyEntity)
            keyEntities[key.name] = keyEntity
            initialYPositions[key.name] = localY
        }
        
        // 2. Generate Black Keys
        for key in model.blackKeys {
            let keyW = (key.u1 - key.u0) * physicalWidth
            let keyD = (key.v1 - key.v0) * physicalDepth
            let mesh = MeshResource.generateBox(width: keyW * 0.92, height: blackKeyHeight, depth: keyD, cornerRadius: 0.002)
            let keyEntity = ModelEntity(mesh: mesh, materials: [blackMaterial])
            
            // Add CollisionComponent with box shape so touches and hits register!
            keyEntity.components.set(CollisionComponent(shapes: [.generateBox(width: keyW * 0.92, height: blackKeyHeight * 2.0, depth: keyD)]))
            
            let localX = (key.centerU - 0.5) * physicalWidth
            let localZ = (key.centerV - 0.5) * physicalDepth
            let localY = blackKeyHeight * 0.5 + 0.002
            
            keyEntity.position = SIMD3<Float>(localX, localY, localZ)
            keyEntity.name = key.name
            
            boardContainer.addChild(keyEntity)
            keyEntities[key.name] = keyEntity
            initialYPositions[key.name] = localY
        }
        
        // Base plate (chassis)
        let baseMesh = MeshResource.generateBox(width: physicalWidth * 1.02, height: 0.008, depth: physicalDepth * 1.04, cornerRadius: 0.004)
        let baseMaterial = SimpleMaterial(color: UIColor(red: 0.15, green: 0.16, blue: 0.18, alpha: 1.0), roughness: 0.5, isMetallic: false)
        let baseEntity = ModelEntity(mesh: baseMesh, materials: [baseMaterial])
        baseEntity.position = SIMD3<Float>(0, 0.004, 0)
        boardContainer.addChild(baseEntity)
    }
    
    public func setKeyPressed(_ noteName: String, isPressed: Bool) {
        guard let entity = keyEntities[noteName],
              let initialY = initialYPositions[noteName] else { return }
        
        let isBlack = model.keysByName[noteName]?.isBlack ?? false
        
        if isPressed {
            entity.position.y = initialY - 0.004
            let activeColor = isBlack ? UIColor.systemCyan : UIColor.systemGreen
            entity.model?.materials = [SimpleMaterial(color: activeColor, roughness: 0.1, isMetallic: false)]
        } else {
            entity.position.y = initialY
            let defaultColor = isBlack ? UIColor(white: 0.12, alpha: 0.98) : UIColor(white: 0.96, alpha: 0.95)
            entity.model?.materials = [SimpleMaterial(color: defaultColor, roughness: 0.25, isMetallic: false)]
        }
    }
    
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
