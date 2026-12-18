# Room Ops AR

**Real-world camera First-Person Shooter & 2–8 Player Local-Area AR Laser Tag for iOS, iPadOS & Android.**

Point your iPhone, iPad, or Android phone down your hallway, room, or office — play solo against tactical AR drones, tag real people with on-device Vision / ML Kit headshot detection, or host a **2–8 player real-time Free-for-All / Squads match** with zero cloud servers. **iOS and Android devices join the exact same room over local Wi-Fi or a mobile hotspot.**

---

## Features

- **3 Playable Modes (iOS + Android):**
  1. **Bot Breach (Solo AR with Real-World Cover):** 3-layer physical cover engine on iOS — LiDAR scene mesh occlusion & physics (Pro models), auto-detected ARKit wall/desk plane occluders, plus **1-tap `TAG CHAIR COVER`** to lock a solid occlusion + physics box onto any chair/sofa! Drones hide behind real furniture, telegraph with a visible red laser beam, and fire **dodgable 3D plasma bolts** that spark off your chair (`IN COVER` shield badge, `0` damage) — and your own shots spark off cover unless you peek out! (Android uses gyro-projected drones over live CameraX.)
  2. **Live Tag (Camera Laser Tag with Pixel-Accurate Cover):** On-device **Apple Vision** + **ARKit Person Segmentation Matte** (iOS) and **ML Kit Pose Detection** (Android) lock onto real people with body hits and gold headshot multipliers — on iOS, shooting a chair/table blocking someone's torso triggers **`BLOCKED BY COVER`** instead of shooting through furniture.
  3. **Area Ops (2–8 Players, FFA or Squads — Cross-Platform):** Zero-server local-area multiplayer over **`_roomops-ar._tcp`** (Bonjour / Android NSD) + **4-byte big-endian length-prefixed JSON over `TCP_NODELAY` sockets**.
- **Low-Latency Local-Area Networking (Inspired by [ALO](https://github.com/theShyamsindhia/ALO)):**
  - **iOS ↔ Android cross-play:** Same Wi-Fi network or one friend's phone hotspot — zero cloud servers, zero accounts, sub-15 ms LAN latency.
  - **iOS ↔ iOS router-free P2P:** Apple `Network.framework` (`includePeerToPeer = true`, AWDL) links nearby iPhones & iPads even with no Wi-Fi router.
  - Host-authoritative match state, monotonic RTT ping indicator (`ms`), 6-second stale-peer pruning, 3-second respawns, live mid-match scoreboard, and ranked Victory screen.
- **60fps Optimizations & Tactile Feel:**
  - Pre-allocated RealityKit GPU `MeshResource` & `Material` pools on iOS; throttled ~12.5 Hz background Vision/ML Kit inference (0% Vision CPU cost in Bot Breach).
  - 3 weapons (**ARC-7** auto rifle, **PULSE-9** pistol, **BREACH-12** shotgun) with gyro sway, ADS zoom, recoil kick, muzzle flash, tracer bolts, zero-asset procedural audio SFX, and tactile haptics.

## Architecture

```
Sources/                              # Native iOS / iPadOS (Swift 6 + RealityKit + Network.framework)
├── RoomOpsApp.swift                  # App entry, phase routing, roomops://play deep link
├── Models.swift                      # GameStore state, weapons, modes, hit/damage/scoring logic
├── LocalAreaTransport.swift          # Network.framework AWDL + Bonjour 2–8P host/client + RTT
├── ARFPSView.swift                   # RealityKit 3D weapon rig, pooled tracers/sparks, ARKit drones
├── VisionTracker.swift               # Throttled background Apple Vision person & headshot tracker
├── SoundHaptics.swift                # Zero-asset procedural AVAudioEngine SFX + CoreHaptics
├── GameHUDView.swift                 # Crosshair, hit-markers, damage flash, scoreboard, controls
└── MenuAndResultsViews.swift         # Responsive portrait/landscape Lobby, Area Radar & Victory

android/                              # Native Android (Kotlin + Jetpack Compose + CameraX + ML Kit)
└── app/src/
    ├── main/java/com/zendergod/roomops/
    │   ├── AreaProtocol.kt           # Exact cross-platform wire protocol parity with iOS
    │   ├── LocalAreaTransport.kt     # Android NSD (_roomops-ar._tcp) + TCP_NODELAY 2–8P host/client
    │   ├── GameState.kt              # 60fps game loop, weapons, gyro drones, hit/score authority
    │   ├── FpsOverlayCanvas.kt       # Compose Canvas weapon rig, drones, tracers, sparks, lock boxes
    │   ├── VisionTracker.kt          # Throttled (~12.5 Hz) ML Kit Pose Detection analyzer
    │   ├── SoundHaptics.kt           # Procedural AudioTrack PCM SFX + VibrationEffect haptics
    │   └── MainActivity.kt           # CameraX preview, gyroscope, responsive Lobby/HUD/Results
    └── test/java/com/zendergod/roomops/
        └── AreaProtocolTest.kt       # JUnit cross-platform iOS ↔ Android wire framing parity tests
```

## Build & Run — iOS / iPadOS (Xcode 15+ / iOS 17+)

```bash
brew install xcodegen
git clone https://github.com/ZenderGoD/room-ops-ar.git
cd room-ops-ar
xcodegen generate

# Build for iOS Simulator
xcodebuild -project RoomOpsAR.xcodeproj -scheme RoomOpsAR -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' build

# Build & sign for physical iPhone / iPad (replace YOUR_TEAM_ID)
xcodebuild -project RoomOpsAR.xcodeproj -scheme RoomOpsAR -configuration Release \
  -destination 'generic/platform=iOS' DEVELOPMENT_TEAM=YOUR_TEAM_ID -allowProvisioningUpdates build
```

## Build & Run — Android (Android 8.0+ / API 26+)

- **Pre-built APK:** Open the **Actions** tab → latest **Android APK & Protocol Tests** run → download **`RoomOpsAR-debug.apk`** and install on your Android phone.
- **Build locally (Android Studio / Gradle 8.11+ + JDK 17):**

```bash
cd android
gradle testDebugUnitTest assembleDebug
# APK output: android/app/build/outputs/apk/debug/app-debug.apk
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

## License

MIT — see [LICENSE](LICENSE).
