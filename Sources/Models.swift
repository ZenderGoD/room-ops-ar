import Foundation
import CoreGraphics
import SwiftUI
import UIKit

enum GameMode: String, CaseIterable, Identifiable {
    case botBreach = "Bot Breach"
    case liveTag = "Live Tag"
    case areaOps = "Area Ops (2-8P)"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .botBreach:
            return "Fight 3D drones with real chair/wall cover & dodgable plasma fire"
        case .liveTag:
            return "Solo camera laser tag with pixel-accurate person cover & headshots"
        case .areaOps:
            return "Real-time 2–8 player local-area FFA or Squads (Wi-Fi + Apple P2P)"
        }
    }

    var icon: String {
        switch self {
        case .botBreach: return "scope"
        case .liveTag: return "person.crop.viewfinder"
        case .areaOps: return "antenna.radiowaves.left.and.right"
        }
    }

    var targetKills: Int {
        switch self {
        case .botBreach: return 10
        case .liveTag: return 8
        case .areaOps: return 15
        }
    }
}

enum WeaponType: String, CaseIterable, Identifiable {
    case rifle = "ARC-7"
    case pistol = "PULSE-9"
    case shotgun = "BREACH-12"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .rifle: return "Rifle"
        case .pistol: return "Pistol"
        case .shotgun: return "Shotgun"
        }
    }

    var magazineSize: Int {
        switch self {
        case .rifle: return 30
        case .pistol: return 12
        case .shotgun: return 6
        }
    }

    var damage: Int {
        switch self {
        case .rifle: return 34
        case .pistol: return 45
        case .shotgun: return 95
        }
    }

    var fireInterval: TimeInterval {
        switch self {
        case .rifle: return 0.13
        case .pistol: return 0.28
        case .shotgun: return 0.65
        }
    }

    var reloadDuration: TimeInterval {
        switch self {
        case .rifle: return 1.25
        case .pistol: return 0.95
        case .shotgun: return 1.55
        }
    }

    var isAutomatic: Bool { self == .rifle }

    var accentColor: Color {
        switch self {
        case .rifle: return Color(red: 0.22, green: 0.85, blue: 1.0)
        case .pistol: return Color(red: 0.62, green: 0.45, blue: 1.0)
        case .shotgun: return Color(red: 1.0, green: 0.56, blue: 0.22)
        }
    }
}

enum MatchPhase: Equatable {
    case menu
    case playing
    case victory
    case defeat
}

struct DetectedPerson: Identifiable, Equatable {
    let id = UUID()
    let boundingBox: CGRect
    let headPoint: CGPoint
    let confidence: Float
}

struct HitFeedback: Equatable {
    let id = UUID()
    let isHeadshot: Bool
    let isKill: Bool
    let isCoverBlock: Bool
    let label: String
}

@MainActor
final class GameStore: ObservableObject {
    @Published var phase: MatchPhase = .menu
    @Published var mode: GameMode = .botBreach
    @Published var weapon: WeaponType = .rifle
    @Published var callsign: String = UIDevice.current.name
    @Published var hostRoomName: String = ""
    @Published var preferTeams: Bool = false
    @Published var selectedTargetId: String?
    @Published var showScoreboard: Bool = false

    @Published var hp: Int = 100
    @Published var isRespawning: Bool = false
    @Published var ammo: Int = 30
    @Published var isReloading: Bool = false
    @Published var reloadProgress: Double = 0
    @Published var isADS: Bool = false
    @Published var isFiring: Bool = false

    // Real-world cover state (v2)
    @Published var isInCover: Bool = false
    @Published var coverSurfaceCount: Int = 0
    @Published var showCoverGrid: Bool = false
    @Published var centerPixelIsPerson: Bool? = nil
    @Published var shotsBlockedByCover: Int = 0
    @Published var enemyBoltsBlocked: Int = 0
    @Published var tagCoverTriggerCount: Int = 0

    @Published var kills: Int = 0
    @Published var headshots: Int = 0
    @Published var shotsFired: Int = 0
    @Published var shotsHit: Int = 0
    @Published var score: Int = 0
    @Published var timeRemaining: Int = 60

    @Published var damageFlashOpacity: Double = 0
    @Published var hitFeedback: HitFeedback?
    @Published var killFeed: [String] = []
    @Published var detectedPeople: [DetectedPerson] = []
    @Published var activeBots: Int = 0
    @Published var isSimulatorMode: Bool = false

    @Published var fireTriggerCount: Int = 0
    @Published var reloadTriggerCount: Int = 0
    @Published var weaponSwitchCount: Int = 0

    let sound = SoundHaptics()
    let area = LocalAreaTransport()

    private var matchTimer: Timer?
    private var autoFireTimer: Timer?
    private var reloadTimer: Timer?
    private var lastShotTime: Date = .distantPast

    var accuracyPercent: Int {
        guard shotsFired > 0 else { return 100 }
        return min(100, Int((Double(shotsHit) / Double(shotsFired)) * 100.0))
    }

    var xpEarned: Int {
        kills * 15 + headshots * 10 + enemyBoltsBlocked * 5 + (phase == .victory ? 30 : 10)
    }

    var rankedPlayers: [AreaPlayer] {
        area.players.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.kills > $1.kills
        }
    }

    var rivalPlayers: [AreaPlayer] {
        let myId = area.localPlayerId
        let myTeam = area.players.first(where: { $0.id == myId })?.team ?? .ffa
        return area.players.filter { p in
            p.id != myId && (!area.isTeamMode || p.team != myTeam)
        }
    }

    init() {
        area.startBrowsing()
        area.onMatchStarted = { [weak self] in
            Task { @MainActor in
                self?.beginPlaying(networkDriven: true)
            }
        }
        area.onTimerTick = { [weak self] rem in
            Task { @MainActor in
                self?.timeRemaining = rem
                self?.syncLocalPlayerVitalsFromArea()
            }
        }
        area.onMatchEnded = { [weak self] list in
            Task { @MainActor in
                guard let self else { return }
                let topId = list.sorted { $0.score > $1.score }.first?.id
                self.finishMatch(victory: topId == self.area.localPlayerId)
            }
        }
        area.onAuthoritativeHit = { [weak self] victimId, dmg, isHead, killed, feed in
            Task { @MainActor in
                guard let self else { return }
                self.pushFeed(feed)
                self.syncLocalPlayerVitalsFromArea()
                if victimId == self.area.localPlayerId {
                    self.triggerDamageFX(amount: dmg, killed: killed)
                } else {
                    self.sound.playHit(headshot: isHead, killed: killed)
                    self.showHitBanner(isHead: isHead, isKill: killed, isCover: false, label: isHead ? "HEADSHOT" : (killed ? "ELIMINATED" : "TAG -\(dmg)"))
                }
            }
        }
    }

    func hostAreaRoom() {
        mode = .areaOps
        area.startHosting(roomName: hostRoomName, playerName: callsign, teamMode: preferTeams)
    }

    func joinAreaRoom(_ room: DiscoveredRoom) {
        mode = .areaOps
        area.join(room: room, playerName: callsign)
    }

    func triggerTagCover() {
        tagCoverTriggerCount += 1
        sound.playCoverTagged()
    }

    func startMatch(selectedMode: GameMode? = nil) {
        if let m = selectedMode { mode = m }
        if mode == .areaOps {
            if area.role == .idle {
                area.startHosting(roomName: hostRoomName, playerName: callsign, teamMode: preferTeams)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    self?.area.hostStartMatch(durationSeconds: 90)
                }
            } else if area.role == .hosting {
                area.hostStartMatch(durationSeconds: 90)
            }
            return
        }
        beginPlaying(networkDriven: false)
    }

    private func beginPlaying(networkDriven: Bool) {
        hp = 100
        isRespawning = false
        ammo = weapon.magazineSize
        isReloading = false
        reloadProgress = 0
        isADS = false
        isFiring = false
        showScoreboard = false
        isInCover = false
        shotsBlockedByCover = 0
        enemyBoltsBlocked = 0
        kills = 0
        headshots = 0
        shotsFired = 0
        shotsHit = 0
        score = 0
        timeRemaining = networkDriven ? 90 : 75
        damageFlashOpacity = 0
        hitFeedback = nil
        killFeed = ["DEPLOYED · \(mode.rawValue.uppercased()) · USE COVER!"]
        phase = .playing
        sound.playDeploy()
        if !networkDriven {
            startClock()
        } else {
            matchTimer?.invalidate()
            matchTimer = nil
        }
    }

    func returnToMenu() {
        stopTimers()
        isFiring = false
        isADS = false
        showScoreboard = false
        phase = .menu
    }

    func selectWeapon(_ next: WeaponType) {
        guard next != weapon else { return }
        reloadTimer?.invalidate()
        isReloading = false
        reloadProgress = 0
        weapon = next
        ammo = next.magazineSize
        weaponSwitchCount += 1
        sound.playReloadTick()
    }

    func beginFiring() {
        guard phase == .playing, !isRespawning else { return }
        isFiring = true
        attemptShot()
        if weapon.isAutomatic {
            autoFireTimer?.invalidate()
            autoFireTimer = Timer.scheduledTimer(withTimeInterval: weapon.fireInterval, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.isFiring, self.phase == .playing, !self.isRespawning else { return }
                    self.attemptShot()
                }
            }
        }
    }

    func endFiring() {
        isFiring = false
        autoFireTimer?.invalidate()
        autoFireTimer = nil
    }

    func attemptShot() {
        guard phase == .playing, !isReloading, !isRespawning else { return }
        let now = Date()
        guard now.timeIntervalSince(lastShotTime) >= weapon.fireInterval * 0.88 else { return }

        if ammo <= 0 {
            triggerReload()
            return
        }

        lastShotTime = now
        ammo -= 1
        shotsFired += 1
        fireTriggerCount += 1
        sound.playShot(for: weapon)

        if mode == .liveTag || mode == .areaOps {
            evaluateVisionShot()
        }

        if ammo == 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
                self?.triggerReload()
            }
        }
    }

    func triggerReload() {
        guard phase == .playing, !isReloading, ammo < weapon.magazineSize else { return }
        isReloading = true
        reloadProgress = 0
        reloadTriggerCount += 1
        sound.playReloadTick()

        let start = Date()
        let dur = weapon.reloadDuration
        reloadTimer?.invalidate()
        reloadTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self else { timer.invalidate(); return }
                let elapsed = Date().timeIntervalSince(start)
                self.reloadProgress = min(1.0, elapsed / dur)
                if elapsed >= dur {
                    timer.invalidate()
                    self.ammo = self.weapon.magazineSize
                    self.isReloading = false
                    self.reloadProgress = 0
                    self.sound.playReloadDone()
                }
            }
        }
    }

    func registerHit(headshot: Bool, killed: Bool, targetName: String = "TARGET") {
        shotsHit += 1
        let pts = (headshot ? 150 : 75) + (killed ? 100 : 0)
        score += pts
        if headshot { headshots += 1 }
        if killed {
            kills += 1
            pushFeed(headshot ? "HEADSHOT · \(targetName) +\(pts)" : "TAGGED · \(targetName) +\(pts)")
        }
        sound.playHit(headshot: headshot, killed: killed)
        showHitBanner(
            isHead: headshot,
            isKill: killed,
            isCover: false,
            label: headshot ? "HEADSHOT +\(pts)" : (killed ? "ELIMINATED +\(pts)" : "+\(pts)")
        )
        if mode != .areaOps && kills >= mode.targetKills {
            finishMatch(victory: true)
        }
    }

    func registerCoverBlock(byEnemy: Bool) {
        sound.playCoverBlock()
        if byEnemy {
            enemyBoltsBlocked += 1
            pushFeed("COVER BLOCKED ENEMY LASER!")
            showHitBanner(isHead: false, isKill: false, isCover: true, label: "COVER SAVED YOU")
        } else {
            shotsBlockedByCover += 1
            pushFeed("SHOT BLOCKED BY COVER — PEEK OUT!")
            showHitBanner(isHead: false, isKill: false, isCover: true, label: "BLOCKED BY COVER")
        }
    }

    func takeDamage(_ amount: Int, source: String = "INCOMING FIRE") {
        guard phase == .playing else { return }
        hp = max(0, hp - amount)
        pushFeed("\(source) -\(amount) HP")
        triggerDamageFX(amount: amount, killed: hp == 0)
        if hp <= 0 && mode != .areaOps {
            finishMatch(victory: false)
        }
    }

    private func triggerDamageFX(amount: Int, killed: Bool) {
        damageFlashOpacity = killed ? 0.95 : 0.78
        sound.playDamage()
        if killed && mode == .areaOps {
            isRespawning = true
            endFiring()
        }
        withAnimation(.easeOut(duration: 0.45)) {
            damageFlashOpacity = 0
        }
    }

    private func syncLocalPlayerVitalsFromArea() {
        guard mode == .areaOps,
              let me = area.players.first(where: { $0.id == area.localPlayerId }) else { return }
        hp = me.hp
        kills = me.kills
        headshots = me.headshots
        score = me.score
        isRespawning = !me.isAlive
    }

    private func showHitBanner(isHead: Bool, isKill: Bool, isCover: Bool, label: String) {
        let fb = HitFeedback(isHeadshot: isHead, isKill: isKill, isCoverBlock: isCover, label: label)
        hitFeedback = fb
        let currentId = fb.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.60) { [weak self] in
            if self?.hitFeedback?.id == currentId {
                self?.hitFeedback = nil
            }
        }
    }

    private func evaluateVisionShot() {
        let center = CGPoint(x: 0.5, y: 0.5)
        let headRadius: CGFloat = weapon == .shotgun ? 0.14 : (isADS ? 0.08 : 0.10)
        let pad: CGFloat = weapon == .shotgun ? 0.08 : 0.03

        for person in detectedPeople {
            let expanded = person.boundingBox.insetBy(dx: -pad, dy: -pad)
            let dx = center.x - person.headPoint.x
            let dy = center.y - person.headPoint.y
            let isHead = hypot(dx, dy) <= headRadius
            if isHead || expanded.contains(center) {
                // Pixel-accurate cover check: if a chair/table is in front of the person at center pixel, block the shot!
                if centerPixelIsPerson == false {
                    registerCoverBlock(byEnemy: false)
                    return
                }
                let dmg = isHead ? Int(Double(weapon.damage) * 1.8) : weapon.damage
                shotsHit += 1
                if mode == .areaOps {
                    area.reportShotHit(targetId: selectedTargetId, damage: dmg, headshot: isHead)
                } else {
                    registerHit(headshot: isHead, killed: isHead || weapon == .shotgun || shotsHit % 2 == 1, targetName: "PLAYER")
                }
                return
            }
        }
    }

    func pushFeed(_ entry: String) {
        killFeed.insert(entry, at: 0)
        if killFeed.count > 3 {
            killFeed = Array(killFeed.prefix(3))
        }
    }

    private func startClock() {
        matchTimer?.invalidate()
        matchTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.phase == .playing else { return }
                self.timeRemaining -= 1
                if self.timeRemaining <= 0 {
                    self.finishMatch(victory: self.kills >= max(3, self.mode.targetKills / 2))
                }
            }
        }
    }

    private func finishMatch(victory: Bool) {
        stopTimers()
        isFiring = false
        isRespawning = false
        phase = victory ? .victory : .defeat
        if victory {
            sound.playVictory()
        } else {
            sound.playDamage()
        }
    }

    private func stopTimers() {
        matchTimer?.invalidate(); matchTimer = nil
        autoFireTimer?.invalidate(); autoFireTimer = nil
        reloadTimer?.invalidate(); reloadTimer = nil
    }
}
