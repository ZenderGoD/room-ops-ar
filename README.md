# Room Ops AR

**Real-world camera First-Person Shooter & 2–8 Player Local-Area AR Laser Tag for iOS & iPadOS.**

Point your iPhone or iPad down your hallway, room, or office — play solo against 3D ARKit tactical drones, tag real people with on-device Apple Vision headshot detection, or host a **2–8 player real-time Free-for-All / Squads match** with zero cloud servers over local Wi-Fi and Apple peer-to-peer networking (AWDL).

---

## Features

- **3 Playable Modes:**
  1. **Bot Breach (Solo AR):** 3D armored drones anchor inside your real room (ARKit plane tracking + person depth occlusion), strafe around you, telegraph attacks, fire back (red edge damage flash + haptic kick), and explode into sparks.
  2. **Live Tag (Camera Laser Tag):** On-device Apple Vision (`VNDetectHumanRectanglesRequest`) locks onto real people in real time with body hits and gold headshot multipliers.
  3. **Area Ops (2–8 Players, FFA or Squads):** Zero-server local-area multiplayer using Apple `Network.framework` (`NWListener` + `NWBrowser` + `NWConnection` over `_roomops-ar._tcp`).
- **Low-Latency Local-Area Networking (Inspired by [ALO](https://github.com/theShyamsindhia/ALO)):**
  - `includePeerToPeer = true` (Apple AWDL) + `TCP_NODELAY` + TCP keepalive — discovers and links nearby iPhones & iPads on the same Wi-Fi LAN **or directly peer-to-peer in the area without internet or a cloud server**.
  - Host-authoritative match state, 4-byte length-prefixed packet framing, monotonic `mach_absolute_time` RTT ping indicator (`ms`), 6-second stale-peer pruning, 3-second respawns, live mid-match scoreboard, and ranked Victory screen.
- **60fps Optimizations & Tactile Feel:**
  - Pre-allocated GPU `MeshResource` & `Material` pools in RealityKit (zero per-shot allocation spikes).
  - Background Vision inference queue (only active in Live Tag / Area Ops — zero Vision CPU cost in Bot Breach).
  - 3 weapons (**ARC-7** auto rifle, **PULSE-9** pistol, **BREACH-12** shotgun) with 3D sway, ADS zoom, recoil kick, muzzle flash, tracer bolts, procedural `AVAudioEngine` SFX, and CoreHaptics recoil.

## Architecture

```
Sources/
├── RoomOpsApp.swift          # App entry, phase routing, roomops://play deep link
├── Models.swift              # GameStore state, weapons, modes, hit/damage/scoring logic
├── LocalAreaTransport.swift  # Network.framework AWDL + Bonjour 2–8P host/client + RTT clock
├── ARFPSView.swift           # RealityKit 3D weapon rig, pooled tracers/sparks, ARKit drones
├── VisionTracker.swift       # Throttled background Apple Vision person & headshot tracker
├── SoundHaptics.swift        # Zero-asset procedural AVAudioEngine SFX + CoreHaptics
├── GameHUDView.swift         # Crosshair, hit-markers, damage flash, scoreboard, controls
└── MenuAndResultsViews.swift # Responsive portrait/landscape Lobby, Area Radar & Victory screen
```

## Build & Run (Xcode 15+ / iOS 17+)

```bash
brew install xcodegen
git clone https://github.com/ZenderGoD/room-ops-ar.git
cd room-ops-ar
xcodegen generate

# Build for iOS Simulator (3D Arena Preview)
xcodebuild -project RoomOpsAR.xcodeproj -scheme RoomOpsAR -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' build

# Build & sign for your physical iPhone / iPad (replace YOUR_TEAM_ID)
xcodebuild -project RoomOpsAR.xcodeproj -scheme RoomOpsAR -configuration Release \
  -destination 'generic/platform=iOS' DEVELOPMENT_TEAM=YOUR_TEAM_ID -allowProvisioningUpdates build
```

## License

MIT — see [LICENSE](LICENSE).
