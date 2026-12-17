import SwiftUI
import RealityKit
import ARKit
import Combine
import UIKit

/// Fullscreen RealityKit AR FPS renderer with 3D first-person weapon rig, muzzle flash,
/// tracers, 3D tactical bots (Bot Breach), and real-time Vision person tracking (Live Tag / Duel).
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
        nonisolated private let vision = VisionTracker()
        nonisolated private let visionActiveLock = NSLock()
        nonisolated(unsafe) private var _visionActive = false

        private var cameraAnchor: AnchorEntity?
        private var weaponPivot: Entity?
        private var weaponModelRoot: Entity?
        private var muzzleFlash: ModelEntity?
        private var worldAnchor: AnchorEntity?

        private var bots: [BotDrone] = []
        private var tracers: [TracerBolt] = []
        private var sparks: [SparkBurst] = []

        private var sceneSub: Cancellable?
        private var elapsed: Float = 0
        private var recoilAmount: Float = 0
        private var muzzleTimer: Float = 0
        private var reloadTilt: Float = 0
        private var botSpawnTimer: Float = 0

        private var lastFireCount = 0
        private var lastWeaponSwitch = 0
        private var lastPhase: MatchPhase = .menu

        // Pre-allocated shared GPU meshes & materials (zero per-shot allocation for silky 60fps)
        private let sharedTracerMesh = MeshResource.generateBox(size: [0.014, 0.014, 0.34])
        private let sharedTracerMat = UnlitMaterial(color: UIColor(red: 0.35, green: 0.94, blue: 1.0, alpha: 1))
        private let sharedSparkMesh = MeshResource.generateSphere(radius: 0.025)
        private let sharedGoldSparkMat = UnlitMaterial(color: UIColor(red: 1.0, green: 0.82, blue: 0.2, alpha: 1))
        private let sharedRedSparkMat = UnlitMaterial(color: UIColor(red: 1.0, green: 0.28, blue: 0.35, alpha: 1))
        private let sharedArmorMat = SimpleMaterial(color: UIColor(red: 0.13, green: 0.15, blue: 0.20, alpha: 1), roughness: 0.28, isMetallic: true)
        private let sharedCoreMat = UnlitMaterial(color: UIColor(red: 1.0, green: 0.20, blue: 0.32, alpha: 1))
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
            let head: ModelEntity
            let hpBar: ModelEntity
            var hp: Int
            let maxHp: Int
            var basePos: SIMD3<Float>
            var phaseOffset: Float
            var attackTimer: Float
            var hitFlash: Float
        }

        struct TracerBolt {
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
                if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) {
                    config.frameSemantics.insert(.personSegmentationWithDepth)
                }
                arView.session.delegate = self
                arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])
            } else {
                buildSimulatorArena(in: arView)
            }

            // World anchor for bots/tracers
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

            // Studio directional fill light so weapon metal gleams cleanly
            let lightEntity = DirectionalLight()
            lightEntity.light.intensity = 1400
            lightEntity.light.color = .white
            lightEntity.look(at: [0, 0, -1], from: [0.3, 0.8, 0.4], relativeTo: nil)
            camAnchor.addChild(lightEntity)

            sceneSub = arView.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
                self?.onFrame(dt: Float(event.deltaTime))
            }
        }

        private func buildSimulatorArena(in arView: ARView) {
            let arena = AnchorEntity(world: .zero)
            // Tactical concrete floor grid + hallway walls so Simulator matches the reel's corridor feel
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

            // Neon floor guide rails
            let railMat = UnlitMaterial(color: UIColor(red: 0.18, green: 0.75, blue: 0.98, alpha: 0.55))
            for x in [-1.6, 1.6] as [Float] {
                let rail = ModelEntity(mesh: .generateBox(size: [0.03, 0.01, 10]), materials: [railMat])
                rail.position = [x, -1.19, -3.5]
                arena.addChild(rail)
            }
            arView.scene.addAnchor(arena)

            // Non-AR camera looking straight down the corridor
            let cam = PerspectiveCamera()
            cam.camera.fieldOfViewInDegrees = 62
            let camHolder = AnchorEntity(world: [0, 0, 0])
            camHolder.addChild(cam)
            arView.scene.addAnchor(camHolder)
        }

        private func rebuildWeaponMesh(for weapon: WeaponType) {
            weaponModelRoot?.removeFromParent()
            muzzleFlash?.removeFromParent()
            guard let pivot = weaponPivot else { return }

            let root = Entity()
            let gunMetal = SimpleMaterial(color: UIColor(red: 0.14, green: 0.17, blue: 0.22, alpha: 1), roughness: 0.32, isMetallic: true)
            let darkPolymer = SimpleMaterial(color: UIColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1), roughness: 0.65, isMetallic: false)
            let accentUI: UIColor = {
                switch weapon {
                case .rifle: return UIColor(red: 0.22, green: 0.85, blue: 1.0, alpha: 1)
                case .pistol: return UIColor(red: 0.65, green: 0.45, blue: 1.0, alpha: 1)
                case .shotgun: return UIColor(red: 1.0, green: 0.56, blue: 0.22, alpha: 1)
                }
            }()
            let glowMat = UnlitMaterial(color: accentUI)

            // Receiver & Barrel scaled per weapon archetype
            let bodyLen: Float = weapon == .rifle ? 0.34 : (weapon == .shotgun ? 0.38 : 0.20)
            let bodyH: Float = weapon == .shotgun ? 0.068 : 0.056
            let receiver = ModelEntity(mesh: .generateBox(size: [0.044, bodyH, bodyLen], cornerRadius: 0.008), materials: [gunMetal])
            root.addChild(receiver)

            let barrelLen: Float = weapon == .pistol ? 0.12 : 0.22
            let barrel = ModelEntity(mesh: .generateBox(size: [0.022, 0.024, barrelLen], cornerRadius: 0.004), materials: [darkPolymer])
            barrel.position = [0, 0.012, -(bodyLen * 0.5 + barrelLen * 0.35)]
            root.addChild(barrel)

            // Glowing tactical side rails
            for side in [-1, 1] as [Float] {
                let strip = ModelEntity(mesh: .generateBox(size: [0.005, 0.007, bodyLen * 0.72]), materials: [glowMat])
                strip.position = [side * 0.023, 0.010, -0.02]
                root.addChild(strip)
            }

            // Reflex sight housing + glowing reticle dot
            let opticBase = ModelEntity(mesh: .generateBox(size: [0.026, 0.022, 0.055], cornerRadius: 0.004), materials: [darkPolymer])
            opticBase.position = [0, bodyH * 0.5 + 0.012, 0.02]
            root.addChild(opticBase)
            let opticDot = ModelEntity(mesh: .generateSphere(radius: 0.004), materials: [glowMat])
            opticDot.position = [0, bodyH * 0.5 + 0.014, 0.02]
            root.addChild(opticDot)

            // Angled magazine & tactical foregrip / gloved hand silhouette
            let mag = ModelEntity(mesh: .generateBox(size: [0.024, 0.095, 0.036], cornerRadius: 0.004), materials: [darkPolymer])
            mag.position = [0, -0.065, -0.03]
            mag.orientation = simd_quatf(angle: 0.18, axis: [1, 0, 0])
            root.addChild(mag)

            let grip = ModelEntity(mesh: .generateBox(size: [0.032, 0.085, 0.042], cornerRadius: 0.008), materials: [darkPolymer])
            grip.position = [0, -0.06, 0.09]
            grip.orientation = simd_quatf(angle: -0.28, axis: [1, 0, 0])
            root.addChild(grip)

            // Muzzle flash star at barrel tip
            let flashMat = UnlitMaterial(color: UIColor(red: 1.0, green: 0.88, blue: 0.48, alpha: 0.95))
            let flash = ModelEntity(mesh: .generateSphere(radius: 0.042), materials: [flashMat])
            flash.scale = [1.0, 1.0, 2.2]
            flash.position = [0, 0.012, -(bodyLen * 0.5 + barrelLen * 0.88)]
            flash.isEnabled = false
            root.addChild(flash)

            pivot.addChild(root)
            weaponModelRoot = root
            muzzleFlash = flash
        }

        func syncState() {
            if store.weaponSwitchCount != lastWeaponSwitch {
                lastWeaponSwitch = store.weaponSwitchCount
                rebuildWeaponMesh(for: store.weapon)
            }
            if store.phase != lastPhase {
                lastPhase = store.phase
                visionActiveLock.lock()
                _visionActive = (store.phase == .playing) && (store.mode == .liveTag || store.mode == .areaOps)
                visionActiveLock.unlock()
                if store.phase == .playing {
                    clearBots()
                    if store.mode == .botBreach {
                        spawnBot(initialIndex: 0)
                        spawnBot(initialIndex: 1)
                        spawnBot(initialIndex: 2)
                    }
                } else {
                    clearBots()
                }
            }
            if store.fireTriggerCount != lastFireCount {
                lastFireCount = store.fireTriggerCount
                handleShotVisualsAndHitscan()
            }
        }

        private func handleShotVisualsAndHitscan() {
            recoilAmount = min(1.0, recoilAmount + (store.weapon == .shotgun ? 0.95 : 0.45))
            muzzleTimer = 0.055
            muzzleFlash?.isEnabled = true

            guard let arView, let worldAnchor else { return }
            let camTransform = arView.cameraTransform
            let camPos = camTransform.translation
            let forward = normalize(-SIMD3<Float>(camTransform.matrix.columns.2.x, camTransform.matrix.columns.2.y, camTransform.matrix.columns.2.z))

            // Spawn visible neon tracer bolt from gun barrel toward crosshair ray (pooled GPU mesh/mat)
            let startPos = camPos + forward * 0.45 + SIMD3<Float>(0.08, -0.06, 0)
            let bolt = ModelEntity(mesh: sharedTracerMesh, materials: [sharedTracerMat])
            bolt.position = startPos
            bolt.look(at: camPos + forward * 10.0, from: startPos, relativeTo: nil)
            worldAnchor.addChild(bolt)
            tracers.append(TracerBolt(entity: bolt, velocity: forward * 28.0, life: 0.24))

            // Ray-check 3D bots in Bot Breach mode
            if store.mode == .botBreach {
                var bestIdx: Int?
                var bestDist: Float = 99
                var hitHead = false
                var hitPoint = camPos + forward * 3.0

                let hitPad: Float = store.weapon == .shotgun ? 0.36 : 0.22
                for (idx, bot) in bots.enumerated() {
                    let headPos = bot.root.position + SIMD3<Float>(0, 0.22, 0)
                    let bodyPos = bot.root.position

                    if let dHead = raySphereDistance(origin: camPos, dir: forward, center: headPos, radius: 0.16 + hitPad * 0.45), dHead < bestDist {
                        bestDist = dHead
                        bestIdx = idx
                        hitHead = true
                        hitPoint = camPos + forward * dHead
                    } else if let dBody = raySphereDistance(origin: camPos, dir: forward, center: bodyPos, radius: 0.25 + hitPad), dBody < bestDist {
                        bestDist = dBody
                        bestIdx = idx
                        hitHead = false
                        hitPoint = camPos + forward * dBody
                    }
                }

                if let idx = bestIdx {
                    spawnImpactSparks(at: hitPoint, gold: hitHead)
                    let dmg = hitHead ? Int(Double(store.weapon.damage) * 2.0) : store.weapon.damage
                    bots[idx].hp -= dmg
                    bots[idx].hitFlash = 0.16
                    let killed = bots[idx].hp <= 0
                    if killed {
                        spawnImpactSparks(at: bots[idx].root.position, gold: true)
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

        private func spawnImpactSparks(at pos: SIMD3<Float>, gold: Bool) {
            guard let worldAnchor else { return }
            let root = Entity()
            root.position = pos
            let mat = gold ? sharedGoldSparkMat : sharedRedSparkMat
            for _ in 0..<6 {
                let s = ModelEntity(mesh: sharedSparkMesh, materials: [mat])
                s.position = [Float.random(in: -0.14...0.14), Float.random(in: -0.14...0.14), Float.random(in: -0.14...0.14)]
                root.addChild(s)
            }
            worldAnchor.addChild(root)
            sparks.append(SparkBurst(root: root, life: 0.22))
        }

        private func spawnBot(initialIndex: Int? = nil) {
            guard let arView, let worldAnchor else { return }
            let cam = arView.cameraTransform
            let camPos = cam.translation
            let forward = normalize(-SIMD3<Float>(cam.matrix.columns.2.x, 0, cam.matrix.columns.2.z))
            let right = normalize(SIMD3<Float>(cam.matrix.columns.0.x, 0, cam.matrix.columns.0.z))

            let angle: Float
            if let idx = initialIndex {
                angle = [-0.28, 0.0, 0.28][idx % 3]
            } else {
                angle = Float.random(in: -0.58...0.58)
            }
            let dist = Float.random(in: 2.2...3.8)
            let dir = normalize(forward * cos(angle) + right * sin(angle))
            let pos = camPos + dir * dist + SIMD3<Float>(0, Float.random(in: -0.12...0.24), 0)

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

            worldAnchor.addChild(root)
            bots.append(BotDrone(
                root: root,
                body: body,
                head: head,
                hpBar: hpBar,
                hp: 100,
                maxHp: 100,
                basePos: pos,
                phaseOffset: Float.random(in: 0...6.28),
                attackTimer: Float.random(in: 3.4...5.8),
                hitFlash: 0
            ))
            Task { @MainActor in
                store.activeBots = bots.count
            }
        }

        private func clearBots() {
            for b in bots { b.root.removeFromParent() }
            bots.removeAll()
            Task { @MainActor in
                store.activeBots = 0
            }
        }

        private func onFrame(dt: Float) {
            let safeDt = min(dt, 0.05)
            elapsed += safeDt

            // Muzzle flash decay
            if muzzleTimer > 0 {
                muzzleTimer -= safeDt
                if muzzleTimer <= 0 {
                    muzzleFlash?.isEnabled = false
                }
            }

            // Smooth weapon sway, ADS centering, recoil kick, and reload tilt
            recoilAmount = max(0, recoilAmount - safeDt * 5.2)
            let targetReloadTilt: Float = store.isReloading ? 0.55 : 0.0
            reloadTilt += (targetReloadTilt - reloadTilt) * min(1, safeDt * 10)

            if let pivot = weaponPivot {
                let bobX = sin(elapsed * 2.4) * (store.isADS ? 0.002 : 0.005)
                let bobY = cos(elapsed * 4.8) * (store.isADS ? 0.0015 : 0.004)
                let baseX: Float = store.isADS ? 0.0 : 0.14
                let baseY: Float = store.isADS ? -0.095 : -0.135
                let baseZ: Float = (store.isADS ? -0.27 : -0.34) + recoilAmount * 0.045
                pivot.position = SIMD3<Float>(baseX + bobX, baseY + bobY - reloadTilt * 0.06, baseZ)

                let pitch = recoilAmount * 0.16 - reloadTilt * 0.65
                let roll = reloadTilt * 0.45
                pivot.orientation = simd_quatf(angle: pitch, axis: [1, 0, 0]) * simd_quatf(angle: roll, axis: [0, 0, 1])
            }

            // Update tracer bolts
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

            // Update 3D tactical bots in Bot Breach
            guard store.phase == .playing, store.mode == .botBreach, let arView else { return }
            let camPos = arView.cameraTransform.translation

            if bots.count < 3 {
                botSpawnTimer += safeDt
                if botSpawnTimer >= 1.4 {
                    botSpawnTimer = 0
                    spawnBot()
                }
            }

            for i in bots.indices {
                let p = elapsed * 1.35 + bots[i].phaseOffset
                let strafe = SIMD3<Float>(sin(p) * 0.42, sin(p * 1.7) * 0.14, cos(p * 0.7) * 0.18)
                bots[i].root.position = bots[i].basePos + strafe
                bots[i].root.look(at: camPos, from: bots[i].root.position, relativeTo: nil)

                if bots[i].hitFlash > 0 {
                    bots[i].hitFlash -= safeDt
                    bots[i].root.scale = SIMD3<Float>(repeating: 1.08)
                } else {
                    bots[i].root.scale = SIMD3<Float>(repeating: 1.0)
                }

                bots[i].attackTimer -= safeDt
                if bots[i].attackTimer <= 0 {
                    bots[i].attackTimer = Float.random(in: 3.6...6.0)
                    Task { @MainActor in
                        store.takeDamage(12, source: "DRONE LASER")
                    }
                }
            }
        }

        // MARK: - ARSessionDelegate (Vision Real-Person Laser Tag)
        nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
            visionActiveLock.lock()
            let active = _visionActive
            visionActiveLock.unlock()
            guard active else { return }
            let buffer = frame.capturedImage
            vision.process(pixelBuffer: buffer, orientation: .up) { [weak self] people in
                Task { @MainActor in
                    self?.store.detectedPeople = people
                }
            }
        }
    }
}
