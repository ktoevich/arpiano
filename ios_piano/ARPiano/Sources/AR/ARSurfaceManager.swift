import Foundation
import ARKit
import RealityKit
import UIKit

enum PlacementState {
    /// No horizontal surface under the screen centre yet – the piano is hidden.
    case searching
    /// The piano follows the surface under the screen centre, waiting to be placed.
    case preview
    /// The piano is fixed on the surface and playable.
    case placed
}

/// Owns the ARView / ARSession and keeps the keyboard glued to a real horizontal surface.
///
/// The piano is only ever positioned from a raycast against a detected surface
/// (LiDAR-backed plane geometry first, plane estimate second). When there is no
/// surface it is hidden – it is never parked at a guessed position in the air.
final class ARSurfaceManager {
    let arView: ARView

    private(set) var board: PianoBoard?
    private(set) var state: PlacementState = .searching

    /// True on devices that deliver LiDAR scene depth (needed for finger touch detection).
    let supportsSceneDepth: Bool

    /// Real hands drawn in front of the virtual keys (person segmentation).
    var handOcclusion: Bool = true

    // Pose of the keyboard centre in world space.
    private var position = SIMD3<Float>(0.0, 0.0, 0.0)
    private var facingYaw: Float = 0.0     // keyboard turned toward the camera
    private var userYaw: Float = 0.0       // extra rotation from gestures / the 180° button
    private(set) var scale: Float = 1.0

    private var lastHitTime: TimeInterval = 0.0

    // One fixed anchor at the world origin; the board is moved underneath it.
    private let worldAnchor = AnchorEntity(world: SIMD3<Float>(0.0, 0.0, 0.0))

    static let minScale: Float = 0.5
    static let maxScale: Float = 2.5

    init() {
        arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        supportsSceneDepth = ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)

        arView.renderOptions.insert(.disableMotionBlur)
        arView.renderOptions.insert(.disableDepthOfField)
        arView.renderOptions.insert(.disableGroundingShadows)
        arView.scene.addAnchor(worldAnchor)
    }

    // MARK: - Session

    func runSession(reset: Bool) {
        guard ARWorldTrackingConfiguration.isSupported else { return }

        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal]
        config.environmentTexturing = .none

        var semantics: ARConfiguration.FrameSemantics = []
        if supportsSceneDepth {
            semantics.insert(.sceneDepth)
        }
        if handOcclusion {
            var withPeople = semantics
            withPeople.insert(.personSegmentationWithDepth)
            if ARWorldTrackingConfiguration.supportsFrameSemantics(withPeople) {
                semantics = withPeople
            }
        }
        config.frameSemantics = semantics

        if reset {
            state = .searching
            lastHitTime = 0.0
            board?.root.isEnabled = false
            arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        } else {
            arView.session.run(config)
        }
    }

    // MARK: - Board

    /// Replaces the keyboard model, keeping the current pose and key size.
    func setBoard(model: PianoKeyboardModel, opacity: Float) {
        board?.root.removeFromParent()
        let newBoard = PianoBoard(model: model, opacity: opacity)
        worldAnchor.addChild(newBoard.root)
        board = newBoard
        newBoard.root.isEnabled = (state != .searching)
        applyPose()
    }

    /// Keyboard rectangle in world space, available once the piano is placed.
    var pianoFrame: PianoFrame? {
        guard state == .placed, let board = board else { return nil }
        return currentFrame(board: board)
    }

    private func currentFrame(board: PianoBoard) -> PianoFrame {
        return PianoFrame(
            position: position,
            yaw: facingYaw + userYaw,
            width: board.baseWidth * scale,
            depth: board.baseDepth * scale
        )
    }

    var widthMeters: Float {
        return (board?.baseWidth ?? 0.0) * scale
    }

    private func applyPose() {
        guard let root = board?.root else { return }
        root.position = position
        root.orientation = simd_quatf(angle: facingYaw + userYaw, axis: SIMD3<Float>(0.0, 1.0, 0.0))
        root.scale = SIMD3<Float>(repeating: scale)
    }

    // MARK: - Placement

    /// Call every frame. While not placed, moves the piano onto the surface under the screen centre.
    func updatePreview(frame: ARFrame) {
        guard state != .placed, let board = board else { return }
        let bounds = arView.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }

        guard case .normal = frame.camera.trackingState else {
            loseSurfaceIfStale(now: frame.timestamp, board: board)
            return
        }

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        var hit = arView.raycast(from: center, allowing: .existingPlaneGeometry, alignment: .horizontal).first
        if hit == nil {
            hit = arView.raycast(from: center, allowing: .estimatedPlane, alignment: .horizontal).first
        }

        guard let result = hit else {
            loseSurfaceIfStale(now: frame.timestamp, board: board)
            return
        }

        let column = result.worldTransform.columns.3
        let target = SIMD3<Float>(column.x, column.y, column.z)
        let cameraColumn = frame.camera.transform.columns.3
        let camera = SIMD3<Float>(cameraColumn.x, cameraColumn.y, cameraColumn.z)

        let range = simd_distance(camera, target)
        guard range > 0.12, range < 4.0 else {
            loseSurfaceIfStale(now: frame.timestamp, board: board)
            return
        }

        // Turn the player edge of the keyboard toward the camera.
        // Straight above the surface the direction is undefined, so keep the last yaw there.
        let toCamera = SIMD2<Float>(camera.x - target.x, camera.z - target.z)
        let hasDirection = simd_length(toCamera) > 0.08
        let targetYaw = hasDirection ? atan2(toCamera.x, toCamera.y) : facingYaw

        if state == .searching {
            position = target
            facingYaw = targetYaw
        } else {
            position += (target - position) * 0.35
            facingYaw = Self.lerpAngle(facingYaw, targetYaw, 0.2)
        }

        lastHitTime = frame.timestamp
        state = .preview
        board.root.isEnabled = true
        applyPose()
    }

    private func loseSurfaceIfStale(now: TimeInterval, board: PianoBoard) {
        if state == .preview, now - lastHitTime > 0.6 {
            state = .searching
            board.root.isEnabled = false
        }
    }

    /// Fixes the piano where the preview currently shows it. Returns false if no surface was found yet.
    @discardableResult
    func place() -> Bool {
        guard state == .preview else { return false }
        state = .placed
        return true
    }

    /// Unpins the piano so it follows the screen centre again.
    func beginMove() {
        guard state == .placed else { return }
        state = .preview
    }

    func rotate(by radians: Float) {
        userYaw += radians
        // Keep the angle bounded.
        userYaw = atan2(sin(userYaw), cos(userYaw))
        applyPose()
    }

    func setScale(_ newScale: Float) {
        scale = max(Self.minScale, min(Self.maxScale, newScale))
        applyPose()
    }

    /// Shifts the placed piano straight up / down (used to follow the LiDAR-measured surface).
    func nudgeHeight(by delta: Float) {
        guard state == .placed else { return }
        position.y += delta
        applyPose()
    }

    // MARK: - Touch

    /// The key under a screen point (for playing by tapping the display).
    func key(atScreenPoint point: CGPoint) -> PianoKey? {
        guard state == .placed, let board = board,
              let ray = arView.ray(through: point) else { return nil }

        // Intersect the ray with the horizontal plane of the key tops.
        let planeY = position.y + 0.004 * scale
        guard abs(ray.direction.y) > 1e-5 else { return nil }
        let t = (planeY - ray.origin.y) / ray.direction.y
        guard t > 0 else { return nil }

        let frame = currentFrame(board: board)
        let local = frame.toLocal(ray.origin + ray.direction * t)
        let uv = frame.uv(local)
        return board.model.keyAt(u: uv.u, v: uv.v)
    }

    // MARK: - Helpers

    private static func lerpAngle(_ from: Float, _ to: Float, _ t: Float) -> Float {
        let delta = atan2(sin(to - from), cos(to - from))
        return from + delta * t
    }
}
