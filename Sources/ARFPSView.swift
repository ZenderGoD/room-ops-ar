import SwiftUI
import RealityKit
import ARKit
import Combine
import UIKit

/// Fullscreen RealityKit AR FPS renderer (v2) with:
/// - 3-Layer Real-World Cover Engine:
///   1) LiDAR Scene Mesh occlusion + physics (automatic on Pro devices)
///   2) Auto-detected ARPlane occlusion + physics colliders (works on iPad Air 5 & iPhone 15 Plus!)
///   3) 1-tap `TAG CHAIR` solid furniture occlusion + physics cover anchor
/// - Real flying 3D enemy plasma bolts + charge-up laser telegraph (duck behind a chair and watch lasers spark off it!)
/// - Pixel-accurate person-segmentation matte cover check in Live Tag & Area Ops
struct ARFPSView: UIViewRepresentable {
    @ObservedObject var store: GameStore

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store)
    }

    func makeUIView(context: Context) -> ARView {
        let supported = ARWorldTrackingConfiguration.isSupported
        let arView: ARView
        if supported {
            arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        } else {
            arView = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
            arView.environment.background = .color(UIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1))
        }
        arView.renderOptions.insert(.disableMotionBlur)
        context.coordinator.setup(arView: arView, isAR: supported)
        return arView
    }

    func updateUIView(_ uiView: ARView, context: Context) {
        context.coordinator.syncState()
    }

    @MainActor
    final class Coordinator: NSObject, ARSessionDelegate {
        private let store: GameStore
        private weak var arView: ARView?
        private var isAR = false
        private var hasLiDAR = false
        nonisolated private let vision = VisionTracker()
        nonisolated private let visionActiveLock = NSLock()
        nonisolated(unsafe) private var _visionActive = false
        nonisolated(unsafe) private var _cameraOrient: CGImagePropertyOrientation = .up

        private let coverCollisionGroup = CollisionGroup(rawValue: 1 << 2)
        private var cameraAnchor: AnchorEntity?
        private var weaponPivot: Entity?
        private var weaponModelRoot: Entity?
        private var muzzleFlash: ModelEntity?
        private var worldAnchor: AnchorEntity?

        // Real-world plane cover colliders + user-tagged chair cover boxes
        private var planeCoverEntities: [UUID: (anchor: AnchorEntity, occluder: ModelEntity, grid: ModelEntity)] = [:]
        private var taggedCovers: [(anchor: AnchorEntity, grid: ModelEntity, flashTimer: Float)] = []

        private var bots: [BotDrone] = []
        private var tracers: [TracerBolt] = []
        private var enemyBolts: [EnemyBolt] = []
        private var sparks: [SparkBurst] = []

        private var sceneSub: Cancellable?
        private var elapsed: Float = 0
        private var recoilAmount: Float = 0
        private var muzzleTimer: Float = 0
        private var reloadTilt: Float = 0
        private var botSpawnTimer: Float = 0
        private var coverCheckTimer: Float = 0

        private var lastFireCount = 0
        private var lastWeaponSwitch = 0
        private var lastTagCoverCount = 0
        private var lastShowCoverGrid = false
        private var lastPhase: MatchPhase = .menu

        // Pre-allocated shared GPU meshes & materials (zero per-shot allocation for silky 60fps)
        private let sharedTracerMesh = MeshResource.generateBox(size: [0.014, 0.014, 0.34])
        private let sharedTracerMat = UnlitMaterial(color: UIColor(red: 0.35, green: 0.94, blue: 1.0, alpha: 1))
        private let sharedEnemyBoltMesh = MeshResource.generateSphere(radius: 0.055)
        private let sharedEnemyBoltMat = UnlitMaterial(color: UIColor(red: 1.0, green: 0.16, blue: 0.24, alpha: 1))
        private let sharedBeamMesh = MeshResource.generateBox(size: [0.008, 0.008, 1.0])
        private let sharedBeamMat = UnlitMaterial(color: UIColor(red: 1.0, green: 0.22, blue: 0.22, alpha: 0.72))
        private let sharedSparkMesh = MeshResource.generateSphere(radius: 0.024)
        private let sharedGoldSparkMat = UnlitMaterial(color: UIColor(red: 1.0, green: 0.82, blue: 0.2, alpha: 1))
        private let sharedRedSparkMat = UnlitMaterial(color: UIColor(red: 1.0, green: 0.28, blue: 0.35, alpha: 1))
        private let sharedCyanSparkMat = UnlitMaterial(color: UIColor(red: 0.25, green: 0.92, blue: 1.0, alpha: 1))
        private let sharedOcclusionMat = OcclusionMaterial()
        private let sharedGridMat = UnlitMaterial(color: UIColor(red: 0.15, green: 0.85, blue: 1.0, alpha: 0.20))
        private let sharedArmorMat = SimpleMaterial(color: UIColor(red: 0.13, green: 0.15, blue: 0.20, alpha: 1), roughness: 0.28, isMetallic: true)
        private let sharedCoreMat = UnlitMaterial(color: UIColor(red: 1.0, green: 0.20, blue: 0.32, alpha: 1))
        private let sharedChargeCoreMat = UnlitMaterial(color: UIColor(red: 1.0, green: 0.92, blue: 0.35, alpha: 1))
        private let sharedHeadMat = SimpleMaterial(color: UIColor(red: 0.95, green: 0.72, blue: 0.22, alpha: 1), roughness: 0.25, isMetallic: true)
        private let sharedHpMat = UnlitMaterial(color: UIColor(red: 0.25, green: 0.95, blue: 0.55, alpha: 1))
        private let sharedBotBodyMesh = MeshResource.generateBox(size: [0.30, 0.34, 0.22], cornerRadius: 0.05)
        private let sharedBotEyeMesh = MeshResource.generateSphere(radius: 0.075)
        private let sharedBotHeadMesh = MeshResource.generateSphere(radius: 0.10)
        private let sharedBotWingMesh = MeshResource.generateBox(size: [0.12, 0.05, 0.14], cornerRadius: 0.015)
        private let sharedBotHpMesh = MeshResource.generateBox(size: [0.34, 0.032, 0.01])

        struct BotDrone {
            let id = UUID()
            let root: Entity
            let body: ModelEntity
            let eye: ModelEntity
            let head: ModelEntity
            let hpBar: ModelEntity
            let telegraphBeam: ModelEntity
            var hp: Int
            let maxHp: Int
            var basePos: SIMD3<Float>
            var phaseOffset: Float
            var attackTimer: Float
            var chargeTimer: Float // > 0 means charging up laser telegraph before firing
            var lockedTargetPos: SIMD3<Float>
            var hitFlash: Float
        }

        struct TracerBolt {
            let entity: ModelEntity
            let velocity: SIMD3<Float>
            var life: Float
        }

        struct EnemyBolt {
            let entity: ModelEntity
            let velocity: SIMD3<Float>
            var life: Float
        }

        struct SparkBurst {
            let root: Entity
            var life: Float
        }

        init(store: GameStore) {
            self.store = store
        }

        func setup(arView: ARView, isAR: Bool) {
            self.arView = arView
            self.isAR = isAR
            Task { @MainActor in
                store.isSimulatorMode = !isAR
            }

            if isAR {
                let config = ARWorldTrackingConfiguration()
                config.planeDetection = [.horizontal, .vertical]
                config.environmentTexturing = .automatic

                // Layer 1: LiDAR real-time room mesh occlusion + physics on Pro devices
                if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
                    config.sceneReconstruction = .mesh
                    arView.environment.sceneUnderstanding.options.insert([.occlusion, .physics])
                    hasLiDAR = true
                }

                // Layer 3: Person segmentation (works on iPad Air 5 M1 & iPhone 15 Plus!)
                if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) {
                    config.frameSemantics.insert(.personSegmentationWithDepth)
                } else if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentation) {
                    config.frameSemantics.insert(.personSegmentation)
                }

                arView.session.delegate = self
                arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])
            } else {
                buildSimulatorArena(in: arView)
            }

            // World anchor for bots/tracers/enemy bolts
            let wAnchor = AnchorEntity(world: .zero)
            arView.scene.addAnchor(wAnchor)
            worldAnchor = wAnchor

            // Camera-locked first-person weapon rig
            let camAnchor = AnchorEntity(.camera)
            let pivot = Entity()
            pivot.position = SIMD3<Float>(0.15, -0.14, -0.34)
            camAnchor.addChild(pivot)
            arView.scene.addAnchor(camAnchor)
            cameraAnchor = camAnchor
            weaponPivot = pivot
            rebuildWeaponMesh(for: store.weapon)

            let lightEntity = DirectionalLight()
            lightEntity.light.intensity = 1500
            lightEntity.light.color = .white
            lightEntity.look(at: [0, 0, -1], from: [0.3, 0.8, 0.4], relativeTo: nil)
            camAnchor.addChild(lightEntity)

            sceneSub = arView.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
                self?.onFrame(dt: Float(event.deltaTime))
            }
        }

        private func buildSimulatorArena(in arView: ARView) {
            let arena = AnchorEntity(world: .zero)
            let floorMat = SimpleMaterial(color: UIColor(red: 0.11, green: 0.13, blue: 0.17, alpha: 1), roughness: 0.75, isMetallic: false)
            let floor = ModelEntity(mesh: .generatePlane(width: 14, depth: 18), materials: [floorMat])
            floor.position = [0, -1.2, -4]
            arena.addChild(floor)

            let wallMat = SimpleMaterial(color: UIColor(red: 0.16, green: 0.18, blue: 0.23, alpha: 1), roughness: 0.85, isMetallic: false)
            let backWall = ModelEntity(mesh: .generateBox(size: [10, 4.5, 0.2]), materials: [wallMat])
            backWall.position = [0, 1.0, -7.2]
            arena.addChild(backWall)

            let leftWall = ModelEntity(mesh: .generateBox(size: [0.2, 4.5, 14]), materials: [wallMat])
            leftWall.position = [-3.6, 1.0, -3.5]
            arena.addChild(leftWall)

            let rightWall = ModelEntity(mesh: .generateBox(size: [0.2, 4.5, 14]), materials: [wallMat])
            rightWall.position = [3.6, 1.0, -3.5]
            arena.addChild(rightWall)

            // Real tactical cover crate in Simulator so cover blocking works visually in previews too
            let crateMat = SimpleMaterial(color: UIColor(red: 0.20, green: 0.24, blue: 0.30, alpha: 1), roughness: 0.6, isMetallic: true)
            let crateSize: SIMD3<Float> = [0.95, 1.05, 0.45]
            let crate = ModelEntity(mesh: .generateBox(size: crateSize, cornerRadius: 0.04), materials: [crateMat])
            crate.position = [-1.05, -0.68, -2.1]
            crate.collision = CollisionComponent(
                shapes: [.generateBox(size: crateSize)],
                mode: .default,
                filter: CollisionFilter(group: coverCollisionGroup, mask: .all)
            )
            arena.addChild(crate)

            let railMat = UnlitMaterial(color: UIColor(red: 0.18, green: 0.75, blue: 0.98, alpha: 0.55))
            for x in [-1.6, 1.6] as [Float] {
                let rail = ModelEntity(mesh: .generateBox(size: [0.03, 0.01, 10]), materials: [railMat])
                rail.position = [x, -1.19, -3.5]
                arena.addChild(rail)
            }
            arView.scene.addAnchor(arena)

            let cam = PerspectiveCamera()
            cam.camera.fieldOfViewInDegrees = 62
            let camHolder = AnchorEntity(world: [0, 0, 0])
            camHolder.addChild(cam)
            arView.scene.addAnchor(camHolder)
            Task { @MainActor in store.coverSurfaceCount = 1 }
        }

        private func rebuildWeaponMesh(for weapon: WeaponType) {
            weaponModelRoot?.removeFromParent()
            muzzleFlash?.removeFromParent()
            guard let pivot = weaponPivot else { return }

            let root = Entity()
            let gunMetal = SimpleMaterial(color: UIColor(red: 0.15, green: 0.18, blue: 0.24, alpha: 1), roughness: 0.28, isMetallic: true)
            let darkPolymer = SimpleMaterial(color: UIColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1), roughness: 0.62, isMetallic: false)
            let accentUI: UIColor = {
                switch weapon {
                case .rifle: return UIColor(red: 0.22, green: 0.85, blue: 1.0, alpha: 1)
                case .pistol: return UIColor(red: 0.65, green: 0.45, blue: 1.0, alpha: 1)
                case .shotgun: return UIColor(red: 1.0, green: 0.56, blue: 0.22, alpha: 1)
                }
            }()
            let glowMat = UnlitMaterial(color: accentUI)

            let bodyLen: Float = weapon == .rifle ? 0.34 : (weapon == .shotgun ? 0.38 : 0.20)
            let bodyH: Float = weapon == .shotgun ? 0.068 : 0.056
            let receiver = ModelEntity(mesh: .generateBox(size: [0.046, bodyH, bodyLen], cornerRadius: 0.008), materials: [gunMetal])
            root.addChild(receiver)

            let barrelLen: Float = weapon == .pistol ? 0.12 : 0.24
            let barrel = ModelEntity(mesh: .generateBox(size: [0.022, 0.024, barrelLen], cornerRadius: 0.004), materials: [darkPolymer])
            barrel.position = [0, 0.012, -(bodyLen * 0.5 + barrelLen * 0.35)]
            root.addChild(barrel)

            // Tactical suppressor / muzzle brake tip
            let muzzleTip = ModelEntity(mesh: .generateBox(size: [0.028, 0.028, 0.045], cornerRadius: 0.006), materials: [gunMetal])
            muzzleTip.position = [0, 0.012, -(bodyLen * 0.5 + barrelLen * 0.82)]
            root.addChild(muzzleTip)

            // Glowing tactical side rails
            for side in [-1, 1] as [Float] {
                let strip = ModelEntity(mesh: .generateBox(size: [0.005, 0.007, bodyLen * 0.76]), materials: [glowMat])
                strip.position = [side * 0.024, 0.010, -0.02]
                root.addChild(strip)
            }

            // Holographic reflex sight housing + glowing reticle dot
            let opticBase = ModelEntity(mesh: .generateBox(size: [0.028, 0.024, 0.058], cornerRadius: 0.004), materials: [darkPolymer])
            opticBase.position = [0, bodyH * 0.5 + 0.012, 0.02]
            root.addChild(opticBase)
            let opticDot = ModelEntity(mesh: .generateSphere(radius: 0.0045), materials: [glowMat])
            opticDot.position = [0, bodyH * 0.5 + 0.015, 0.02]
            root.addChild(opticDot)

            let mag = ModelEntity(mesh: .generateBox(size: [0.024, 0.095, 0.036], cornerRadius: 0.004), materials: [darkPolymer])
            mag.position = [0, -0.065, -0.03]
            mag.orientation = simd_quatf(angle: 0.18, axis: [1, 0, 0])
            root.addChild(mag)

            let grip = ModelEntity(mesh: .generateBox(size: [0.032, 0.085, 0.042], cornerRadius: 0.008), materials: [darkPolymer])
            grip.position = [0, -0.06, 0.09]
            grip.orientation = simd_quatf(angle: -0.28, axis: [1, 0, 0])
            root.addChild(grip)

            let flashMat = UnlitMaterial(color: UIColor(red: 1.0, green: 0.88, blue: 0.48, alpha: 0.95))
            let flash = ModelEntity(mesh: .generateSphere(radius: 0.044), materials: [flashMat])
            flash.scale = [1.0, 1.0, 2.3]
            flash.position = [0, 0.012, -(bodyLen * 0.5 + barrelLen * 0.95)]
            flash.isEnabled = false
            root.addChild(flash)

            pivot.addChild(root)
            weaponModelRoot = root
            muzzleFlash = flash
        }

        func syncState() {
            let orient = VisionTracker.currentCameraOrientation()
            visionActiveLock.lock()
            _cameraOrient = orient
            visionActiveLock.unlock()

            if store.weaponSwitchCount != lastWeaponSwitch {
                lastWeaponSwitch = store.weaponSwitchCount
                rebuildWeaponMesh(for: store.weapon)
            }
            if store.tagCoverTriggerCount != lastTagCoverCount {
                lastTagCoverCount = store.tagCoverTriggerCount
                tagCoverUnderCrosshair()
            }
            if store.showCoverGrid != lastShowCoverGrid {
                lastShowCoverGrid = store.showCoverGrid
                updateCoverGridVisibility()
            }
            if store.phase != lastPhase {
                lastPhase = store.phase
                visionActiveLock.lock()
                _visionActive = (store.phase == .playing) && (store.mode == .liveTag || store.mode == .areaOps)
                visionActiveLock.unlock()
                if store.phase == .playing {
                    clearCombatEntities()
                    if store.mode == .botBreach {
                        spawnBot(initialIndex: 0)
                        spawnBot(initialIndex: 1)
                        spawnBot(initialIndex: 2)
                    }
                } else {
                    clearCombatEntities()
                }
            }
            if store.fireTriggerCount != lastFireCount {
                lastFireCount = store.fireTriggerCount
                handleShotVisualsAndHitscan()
            }
        }

        /// 1-tap `TAG CHAIR` button: anchors a solid Occlusion + Physics cover box right on the chair/table you're aiming at!
        private func tagCoverUnderCrosshair() {
            guard let arView else { return }
            let center = CGPoint(x: arView.bounds.midX, y: arView.bounds.midY)
            let cam = arView.cameraTransform
            let forward = normalize(-SIMD3<Float>(cam.matrix.columns.2.x, cam.matrix.columns.2.y, cam.matrix.columns.2.z))

            let worldPos: SIMD3<Float>
            if isAR, let hit = arView.raycast(from: center, allowing: .estimatedPlane, alignment: .any).first {
                let t = hit.worldTransform.columns.3
                worldPos = SIMD3<Float>(t.x, t.y + 0.40, t.z)
            } else {
                worldPos = cam.translation + forward * 1.45 + SIMD3<Float>(0, -0.25, 0)
            }

            let boxSize: SIMD3<Float> = [0.78, 1.05, 0.32]
            let anchor = AnchorEntity(world: worldPos)

            // Invisible depth-occluder + solid physics blocker
            let occluder = ModelEntity(mesh: .generateBox(size: boxSize), materials: [sharedOcclusionMat])
            occluder.collision = CollisionComponent(
                shapes: [.generateBox(size: boxSize)],
                mode: .default,
                filter: CollisionFilter(group: coverCollisionGroup, mask: .all)
            )
            // Face the camera horizontally so chair back aligns naturally with player
            let lookTarget = SIMD3<Float>(cam.translation.x, worldPos.y, cam.translation.z)
            occluder.look(at: lookTarget, from: .zero, relativeTo: anchor)
            anchor.addChild(occluder)

            // Visible glowing cyan tactical outline (flashes for 1.6s when placed, or stays visible when GRID is toggled on)
            let grid = ModelEntity(mesh: .generateBox(size: boxSize + SIMD3<Float>(0.015, 0.015, 0.015)), materials: [sharedGridMat])
            grid.orientation = occluder.orientation
            anchor.addChild(grid)

            arView.scene.addAnchor(anchor)
            taggedCovers.append((anchor: anchor, grid: grid, flashTimer: 1.6))
            refreshCoverCount()
            store.pushFeed("CHAIR COVER LOCKED · DUCK BEHIND IT!")
        }

        private func updateCoverGridVisibility() {
            for entry in planeCoverEntities.values {
                entry.grid.isEnabled = store.showCoverGrid
            }
            for entry in taggedCovers {
                entry.grid.isEnabled = store.showCoverGrid || entry.flashTimer > 0
            }
        }

        private func refreshCoverCount() {
            let count = planeCoverEntities.count + taggedCovers.count + (hasLiDAR ? 1 : 0) + (isAR ? 0 : 1)
            Task { @MainActor in
                store.coverSurfaceCount = count
            }
        }

        /// Checks whether real-world cover (LiDAR mesh, ARPlanes, or tagged chairs) blocks the ray between two 3D world points.
        private func firstCoverHit(from start: SIMD3<Float>, to end: SIMD3<Float>, in arView: ARView) -> SIMD3<Float>? {
            let mask: CollisionGroup = hasLiDAR ? .all : coverCollisionGroup
            let hits = arView.scene.raycast(from: start, to: end, query: .nearest, mask: mask)
            for hit in hits {
                let dFromStart = simd_distance(start, hit.position)
                let segLen = simd_distance(start, end)
                if dFromStart > 0.14 && dFromStart < segLen - 0.10 {
                    return hit.position
                }
            }
            return nil
        }

        private func handleShotVisualsAndHitscan() {
            recoilAmount = min(1.0, recoilAmount + (store.weapon == .shotgun ? 0.95 : 0.45))
            muzzleTimer = 0.055
            muzzleFlash?.isEnabled = true

            guard let arView, let worldAnchor else { return }
            let camTransform = arView.cameraTransform
            let camPos = camTransform.translation
            let forward = normalize(-SIMD3<Float>(camTransform.matrix.columns.2.x, camTransform.matrix.columns.2.y, camTransform.matrix.columns.2.z))

            let startPos = camPos + forward * 0.45 + SIMD3<Float>(store.isADS ? 0.0 : 0.08, -0.06, 0)
            let bolt = ModelEntity(mesh: sharedTracerMesh, materials: [sharedTracerMat])
            bolt.position = startPos
            bolt.look(at: camPos + forward * 10.0, from: startPos, relativeTo: nil)
            worldAnchor.addChild(bolt)
            tracers.append(TracerBolt(entity: bolt, velocity: forward * 30.0, life: 0.22))

            // Ray-check real-world cover FIRST so shots can't cheat through solid chairs/walls!
            let maxRange: Float = 14.0
            let coverHitPos = firstCoverHit(from: camPos, to: camPos + forward * maxRange, in: arView)
            let coverDist = coverHitPos.map { simd_distance(camPos, $0) } ?? Float.greatestFiniteMagnitude

            if store.mode == .botBreach {
                var bestIdx: Int?
                var bestDist: Float = 99
                var hitHead = false
                var hitPoint = camPos + forward * 3.0

                let hitPad: Float = store.weapon == .shotgun ? 0.34 : 0.20
                for (idx, bot) in bots.enumerated() {
                    let headPos = bot.root.position + SIMD3<Float>(0, 0.24, 0)
                    let bodyPos = bot.root.position

                    if let dHead = raySphereDistance(origin: camPos, dir: forward, center: headPos, radius: 0.15 + hitPad * 0.45), dHead < bestDist {
                        bestDist = dHead
                        bestIdx = idx
                        hitHead = true
                        hitPoint = camPos + forward * dHead
                    } else if let dBody = raySphereDistance(origin: camPos, dir: forward, center: bodyPos, radius: 0.24 + hitPad), dBody < bestDist {
                        bestDist = dBody
                        bestIdx = idx
                        hitHead = false
                        hitPoint = camPos + forward * dBody
                    }
                }

                // If a chair or wall is closer than the drone, the shot slams into the cover instead!
                if let idx = bestIdx {
                    if coverDist < bestDist, let cPos = coverHitPos {
                        spawnImpactSparks(at: cPos, kind: .cyan)
                        Task { @MainActor in
                            store.registerCoverBlock(byEnemy: false)
                        }
                        return
                    }

                    spawnImpactSparks(at: hitPoint, kind: hitHead ? .gold : .red)
                    let dmg = hitHead ? Int(Double(store.weapon.damage) * 2.0) : store.weapon.damage
                    bots[idx].hp -= dmg
                    bots[idx].hitFlash = 0.16
                    let killed = bots[idx].hp <= 0
                    if killed {
                        spawnImpactSparks(at: bots[idx].root.position, kind: .gold)
                        bots[idx].telegraphBeam.removeFromParent()
                        bots[idx].root.removeFromParent()
                        bots.remove(at: idx)
                    } else {
                        let frac = max(0.05, Float(bots[idx].hp) / Float(bots[idx].maxHp))
                        bots[idx].hpBar.scale = [frac, 1, 1]
                    }
                    Task { @MainActor in
                        store.activeBots = bots.count
                        store.registerHit(headshot: hitHead, killed: killed, targetName: "DRONE")
                    }
                } else if let cPos = coverHitPos, coverDist < 8.0 {
                    // Missed drone, hit real wall/chair — spark right on the surface!
                    spawnImpactSparks(at: cPos, kind: .cyan)
                }
            }
        }

        private func raySphereDistance(origin: SIMD3<Float>, dir: SIMD3<Float>, center: SIMD3<Float>, radius: Float) -> Float? {
            let oc = origin - center
            let b = dot(oc, dir)
            let c = dot(oc, oc) - radius * radius
            let disc = b * b - c
            guard disc >= 0 else { return nil }
            let t = -b - sqrt(disc)
            return t > 0.2 ? t : nil
        }

        private enum SparkKind { case gold, red, cyan }

        private func spawnImpactSparks(at pos: SIMD3<Float>, kind: SparkKind) {
            guard let worldAnchor else { return }
            let root = Entity()
            root.position = pos
            let mat: RealityKit.Material = {
                switch kind {
                case .gold: return sharedGoldSparkMat
                case .red: return sharedRedSparkMat
                case .cyan: return sharedCyanSparkMat
                }
            }()
            for _ in 0..<7 {
                let s = ModelEntity(mesh: sharedSparkMesh, materials: [mat])
                s.position = [Float.random(in: -0.14...0.14), Float.random(in: -0.14...0.14), Float.random(in: -0.14...0.14)]
                root.addChild(s)
            }
            worldAnchor.addChild(root)
            sparks.append(SparkBurst(root: root, life: 0.25))
        }

        private func spawnBot(initialIndex: Int? = nil) {
            guard let arView, let worldAnchor else { return }
            let cam = arView.cameraTransform
            let camPos = cam.translation
            let forward = normalize(-SIMD3<Float>(cam.matrix.columns.2.x, 0, cam.matrix.columns.2.z))
            let right = normalize(SIMD3<Float>(cam.matrix.columns.0.x, 0, cam.matrix.columns.0.z))

            let angle: Float
            if let idx = initialIndex {
                angle = [-0.30, 0.0, 0.30][idx % 3]
            } else {
                angle = Float.random(in: -0.65...0.65)
            }
            let desiredDist = Float.random(in: 2.4...4.0)
            let dir = normalize(forward * cos(angle) + right * sin(angle))
            var pos = camPos + dir * desiredDist + SIMD3<Float>(0, Float.random(in: -0.05...0.28), 0)

            // Keep drone inside the real room (don't spawn behind a wall!)
            if let wallHit = firstCoverHit(from: camPos, to: pos, in: arView) {
                let wallDist = simd_distance(camPos, wallHit)
                if wallDist > 1.35 {
                    pos = camPos + dir * (wallDist - 0.55) + SIMD3<Float>(0, 0.15, 0)
                }
            }

            let root = Entity()
            root.position = pos

            let body = ModelEntity(mesh: sharedBotBodyMesh, materials: [sharedArmorMat])
            root.addChild(body)

            let eye = ModelEntity(mesh: sharedBotEyeMesh, materials: [sharedCoreMat])
            eye.position = [0, 0.02, 0.11]
            root.addChild(eye)

            let head = ModelEntity(mesh: sharedBotHeadMesh, materials: [sharedHeadMat])
            head.position = [0, 0.25, 0]
            root.addChild(head)

            for side in [-1, 1] as [Float] {
                let wing = ModelEntity(mesh: sharedBotWingMesh, materials: [sharedArmorMat])
                wing.position = [side * 0.23, 0.04, 0]
                root.addChild(wing)
            }

            let hpBar = ModelEntity(mesh: sharedBotHpMesh, materials: [sharedHpMat])
            hpBar.position = [0, 0.42, 0]
            root.addChild(hpBar)

            // Red targeting laser telegraph beam (shown for 0.7s before drone fires!)
            let beam = ModelEntity(mesh: sharedBeamMesh, materials: [sharedBeamMat])
            beam.isEnabled = false
            worldAnchor.addChild(beam)

            worldAnchor.addChild(root)
            bots.append(BotDrone(
                root: root,
                body: body,
                eye: eye,
                head: head,
                hpBar: hpBar,
                telegraphBeam: beam,
                hp: 100,
                maxHp: 100,
                basePos: pos,
                phaseOffset: Float.random(in: 0...6.28),
                attackTimer: Float.random(in: 2.6...4.6),
                chargeTimer: 0,
                lockedTargetPos: camPos,
                hitFlash: 0
            ))
            Task { @MainActor in
                store.activeBots = bots.count
            }
        }

        private func spawnEnemyPlasmaBolt(from origin: SIMD3<Float>, toward target: SIMD3<Float>) {
            guard let worldAnchor else { return }
            let dir = normalize(target - origin)
            let bolt = ModelEntity(mesh: sharedEnemyBoltMesh, materials: [sharedEnemyBoltMat])
            bolt.scale = [0.9, 0.9, 2.8]
            bolt.position = origin + dir * 0.22
            bolt.look(at: target, from: bolt.position, relativeTo: nil)
            worldAnchor.addChild(bolt)
            enemyBolts.append(EnemyBolt(entity: bolt, velocity: dir * 8.6, life: 1.4))
            store.sound.playEnemyShot()
        }

        private func clearCombatEntities() {
            for b in bots {
                b.telegraphBeam.removeFromParent()
                b.root.removeFromParent()
            }
            bots.removeAll()
            for eb in enemyBolts { eb.entity.removeFromParent() }
            enemyBolts.removeAll()
            Task { @MainActor in
                store.activeBots = 0
                store.isInCover = false
            }
        }

        private func onFrame(dt: Float) {
            let safeDt = min(dt, 0.05)
            elapsed += safeDt

            if muzzleTimer > 0 {
                muzzleTimer -= safeDt
                if muzzleTimer <= 0 { muzzleFlash?.isEnabled = false }
            }

            // Fade temporary placement flash on tagged chair covers
            for i in taggedCovers.indices {
                if taggedCovers[i].flashTimer > 0 {
                    taggedCovers[i].flashTimer = max(0, taggedCovers[i].flashTimer - safeDt)
                    if taggedCovers[i].flashTimer == 0 && !store.showCoverGrid {
                        taggedCovers[i].grid.isEnabled = false
                    }
                }
            }

            // Smooth weapon sway, ADS centering, recoil kick, and reload tilt
            recoilAmount = max(0, recoilAmount - safeDt * 5.2)
            let targetReloadTilt: Float = store.isReloading ? 0.55 : 0.0
            reloadTilt += (targetReloadTilt - reloadTilt) * min(1, safeDt * 10)

            if let pivot = weaponPivot {
                let bobX = sin(elapsed * 2.4) * (store.isADS ? 0.0015 : 0.005)
                let bobY = cos(elapsed * 4.8) * (store.isADS ? 0.0012 : 0.004)
                let baseX: Float = store.isADS ? 0.0 : 0.14
                let baseY: Float = store.isADS ? -0.092 : -0.135
                let baseZ: Float = (store.isADS ? -0.25 : -0.34) + recoilAmount * 0.045
                pivot.position = SIMD3<Float>(baseX + bobX, baseY + bobY - reloadTilt * 0.06, baseZ)

                let pitch = recoilAmount * 0.16 - reloadTilt * 0.65
                let roll = reloadTilt * 0.45
                pivot.orientation = simd_quatf(angle: pitch, axis: [1, 0, 0]) * simd_quatf(angle: roll, axis: [0, 0, 1])
            }

            // Update player tracers
            for i in stride(from: tracers.count - 1, through: 0, by: -1) {
                tracers[i].entity.position += tracers[i].velocity * safeDt
                tracers[i].life -= safeDt
                if tracers[i].life <= 0 {
                    tracers[i].entity.removeFromParent()
                    tracers.remove(at: i)
                }
            }

            // Update impact sparks
            for i in stride(from: sparks.count - 1, through: 0, by: -1) {
                sparks[i].life -= safeDt
                sparks[i].root.scale *= 1.0 + safeDt * 3.0
                if sparks[i].life <= 0 {
                    sparks[i].root.removeFromParent()
                    sparks.remove(at: i)
                }
            }

            guard store.phase == .playing, store.mode == .botBreach, let arView else { return }
            let camPos = arView.cameraTransform.translation

            // Update flying 3D enemy plasma bolts — chairs & walls ACTUALLY STOP THEM!
            for i in stride(from: enemyBolts.count - 1, through: 0, by: -1) {
                let prevPos = enemyBolts[i].entity.position
                let nextPos = prevPos + enemyBolts[i].velocity * safeDt
                enemyBolts[i].life -= safeDt

                // Check real-world cover collision along this frame's flight segment
                if let hitPos = firstCoverHit(from: prevPos, to: nextPos, in: arView) {
                    spawnImpactSparks(at: hitPos, kind: .cyan)
                    enemyBolts[i].entity.removeFromParent()
                    enemyBolts.remove(at: i)
                    Task { @MainActor in
                        store.registerCoverBlock(byEnemy: true)
                    }
                    continue
                }

                enemyBolts[i].entity.position = nextPos

                // Hit player only if bolt physically reaches player head/torso unobstructed
                if simd_distance(nextPos, camPos) < 0.42 {
                    enemyBolts[i].entity.removeFromParent()
                    enemyBolts.remove(at: i)
                    Task { @MainActor in
                        store.takeDamage(14, source: "DRONE PLASMA")
                    }
                    continue
                }

                if enemyBolts[i].life <= 0 {
                    enemyBolts[i].entity.removeFromParent()
                    enemyBolts.remove(at: i)
                }
            }

            if bots.count < 3 {
                botSpawnTimer += safeDt
                if botSpawnTimer >= 1.5 {
                    botSpawnTimer = 0
                    spawnBot()
                }
            }

            // Periodic `IN COVER` check (true when every drone's sightline is blocked by a chair/wall!)
            coverCheckTimer += safeDt
            let shouldRefreshCover = coverCheckTimer >= 0.14
            if shouldRefreshCover { coverCheckTimer = 0 }
            var anyBotHasSight = false

            for i in bots.indices {
                let p = elapsed * 1.35 + bots[i].phaseOffset
                let strafe = SIMD3<Float>(sin(p) * 0.52, sin(p * 1.7) * 0.14, cos(p * 0.7) * 0.22)
                bots[i].root.position = bots[i].basePos + strafe
                bots[i].root.look(at: camPos, from: bots[i].root.position, relativeTo: nil)

                if bots[i].hitFlash > 0 {
                    bots[i].hitFlash -= safeDt
                    bots[i].root.scale = SIMD3<Float>(repeating: 1.08)
                } else {
                    bots[i].root.scale = SIMD3<Float>(repeating: 1.0)
                }

                let botOrigin = bots[i].root.position
                let sightBlockedPos = firstCoverHit(from: botOrigin, to: camPos, in: arView)
                let hasLOS = (sightBlockedPos == nil)
                if hasLOS { anyBotHasSight = true }

                if bots[i].chargeTimer > 0 {
                    bots[i].chargeTimer -= safeDt
                    bots[i].eye.model?.materials = [sharedChargeCoreMat]

                    // Show visible red telegraph laser stopping at cover if player ducked behind chair!
                    let beamEnd = sightBlockedPos ?? camPos
                    let dist = max(0.05, simd_distance(botOrigin, beamEnd))
                    bots[i].telegraphBeam.isEnabled = true
                    bots[i].telegraphBeam.position = (botOrigin + beamEnd) * 0.5
                    bots[i].telegraphBeam.scale = [1, 1, dist]
                    bots[i].telegraphBeam.look(at: beamEnd, from: bots[i].telegraphBeam.position, relativeTo: nil)

                    if bots[i].chargeTimer <= 0 {
                        bots[i].telegraphBeam.isEnabled = false
                        bots[i].eye.model?.materials = [sharedCoreMat]
                        // Fire a real 3D plasma bolt toward where the player was — ducking behind cover blocks it!
                        spawnEnemyPlasmaBolt(from: botOrigin, toward: bots[i].lockedTargetPos)
                    }
                } else {
                    bots[i].telegraphBeam.isEnabled = false
                    bots[i].attackTimer -= safeDt
                    if bots[i].attackTimer <= 0 {
                        if hasLOS {
                            // Start 0.65s visible telegraph charge before firing!
                            bots[i].chargeTimer = 0.65
                            bots[i].lockedTargetPos = camPos + SIMD3<Float>(0, -0.08, 0)
                            bots[i].attackTimer = Float.random(in: 3.4...5.4)
                            store.sound.playDroneCharge()
                        } else {
                            // Player is hidden behind cover — drone waits briefly and keeps flanking!
                            bots[i].attackTimer = 0.85
                        }
                    }
                }
            }

            if shouldRefreshCover {
                let inCoverNow = !bots.isEmpty && !anyBotHasSight
                if store.isInCover != inCoverNow {
                    Task { @MainActor in store.isInCover = inCoverNow }
                }
            }
        }

        // MARK: - ARSessionDelegate (Auto-Detected Planes as Real Cover + Vision Person Matte)
        nonisolated func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
            let planes = anchors.compactMap { $0 as? ARPlaneAnchor }
            guard !planes.isEmpty else { return }
            Task { @MainActor [weak self] in
                for plane in planes { self?.upsertPlaneCover(plane) }
            }
        }

        nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
            let planes = anchors.compactMap { $0 as? ARPlaneAnchor }
            guard !planes.isEmpty else { return }
            Task { @MainActor [weak self] in
                for plane in planes { self?.upsertPlaneCover(plane) }
            }
        }

        nonisolated func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
            let ids = anchors.compactMap { ($0 as? ARPlaneAnchor)?.identifier }
            guard !ids.isEmpty else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                for id in ids {
                    if let old = self.planeCoverEntities.removeValue(forKey: id) {
                        old.anchor.removeFromParent()
                    }
                }
                self.refreshCoverCount()
            }
        }

        private func upsertPlaneCover(_ plane: ARPlaneAnchor) {
            guard let arView else { return }
            // Skip floor/ceiling surfaces for cover blocking so only real walls, desks, tables, and chair surfaces block shots!
            if plane.classification == .floor || plane.classification == .ceiling { return }
            let ext = plane.planeExtent
            let w = max(0.20, ext.width)
            let d = max(0.20, ext.height)
            let thickness: Float = 0.06
            let size = SIMD3<Float>(w, thickness, d)
            let centerOffset = SIMD3<Float>(plane.center.x, plane.center.y, plane.center.z)

            if let existing = planeCoverEntities[plane.identifier] {
                existing.anchor.transform = Transform(matrix: plane.transform)
                existing.occluder.model?.mesh = .generateBox(size: size)
                existing.occluder.position = centerOffset
                existing.occluder.collision = CollisionComponent(
                    shapes: [.generateBox(size: size)],
                    mode: .default,
                    filter: CollisionFilter(group: coverCollisionGroup, mask: .all)
                )
                existing.grid.model?.mesh = .generateBox(size: size)
                existing.grid.position = centerOffset
                existing.grid.isEnabled = store.showCoverGrid
            } else {
                let anchor = AnchorEntity(world: plane.transform)
                let occluder = ModelEntity(mesh: .generateBox(size: size), materials: [sharedOcclusionMat])
                occluder.position = centerOffset
                occluder.collision = CollisionComponent(
                    shapes: [.generateBox(size: size)],
                    mode: .default,
                    filter: CollisionFilter(group: coverCollisionGroup, mask: .all)
                )
                anchor.addChild(occluder)

                let grid = ModelEntity(mesh: .generateBox(size: size), materials: [sharedGridMat])
                grid.position = centerOffset
                grid.isEnabled = store.showCoverGrid
                anchor.addChild(grid)

                arView.scene.addAnchor(anchor)
                planeCoverEntities[plane.identifier] = (anchor, occluder, grid)
                refreshCoverCount()
            }
        }

        nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
            visionActiveLock.lock()
            let active = _visionActive
            let orient = _cameraOrient
            visionActiveLock.unlock()
            guard active else { return }
            let buffer = frame.capturedImage
            let seg = frame.segmentationBuffer
            vision.process(pixelBuffer: buffer, segmentationBuffer: seg, orientation: orient) { [weak self] people, centerIsPerson in
                Task { @MainActor in
                    self?.store.detectedPeople = people
                    self?.store.centerPixelIsPerson = centerIsPerson
                }
            }
        }
    }
}
