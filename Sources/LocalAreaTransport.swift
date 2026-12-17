import Darwin
import Foundation
import Network
import UIKit

/// ALO-inspired low-latency local-area networking parameters (Wi-Fi LAN + Apple AWDL peer-to-peer).
enum AreaNetworkParameters {
    static let serviceType = "_roomops-ar._tcp"
    static let maxPlayers = 8
    static let maxPacketBytes = 8192
    static let peerTimeoutSeconds: TimeInterval = 6.0

    static func tcp() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true // TCP_NODELAY for instant sub-5ms shot/hit delivery
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        let params = NWParameters(tls: nil, tcp: tcp)
        params.allowLocalEndpointReuse = true
        params.includePeerToPeer = true // Apple AWDL: works in the area even without router/internet
        return params
    }
}

/// Monotonic nanosecond clock for drift-free RTT & heartbeat timing (modeled on ALO's MonotonicClock).
enum AreaClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    static func nowNanos() -> UInt64 {
        let ticks = mach_absolute_time()
        return UInt64(Double(ticks) * Double(timebase.numer) / Double(timebase.denom))
    }

    static func nowSeconds() -> Double {
        Double(nowNanos()) / 1_000_000_000.0
    }
}

enum SquadTeam: String, Codable, CaseIterable, Identifiable {
    case ffa = "FFA"
    case alpha = "ALPHA"
    case bravo = "BRAVO"

    var id: String { rawValue }
}

struct AreaPlayer: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    var team: SquadTeam
    var hp: Int
    var kills: Int
    var deaths: Int
    var headshots: Int
    var score: Int
    var isHost: Bool
    var respawnUntil: Double? // monotonic host seconds or wall epoch

    var isAlive: Bool { hp > 0 }
}

struct DiscoveredRoom: Identifiable, Equatable {
    let id: String
    let name: String
    let playerCountText: String
    let modeText: String
    let endpoint: NWEndpoint

    static func == (lhs: DiscoveredRoom, rhs: DiscoveredRoom) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.playerCountText == rhs.playerCountText && lhs.modeText == rhs.modeText
    }
}

enum AreaRole: String {
    case idle
    case hosting
    case client
}

/// Wire packet exchanged over length-prefixed TCP + AWDL connections.
struct AreaPacket: Codable {
    enum Kind: String, Codable {
        case hello          // client -> host: join request with player name & team
        case roomState      // host -> all: authoritative 2..8 player roster + timer + phase
        case startMatch     // host -> all: start countdown / deploy
        case combatHit      // shooter -> host: shooter tagged a target (damage, headshot, targetId?)
        case combatEvent    // host -> all: authoritative hit/kill/respawn banner + damage to victim
        case ping           // client -> host: RTT measurement
        case pong           // host -> client: RTT reply
        case leave          // graceful disconnect
    }

    let kind: Kind
    var senderId: String
    var senderName: String?
    var team: SquadTeam?
    var roomName: String?
    var players: [AreaPlayer]?
    var targetId: String?
    var damage: Int?
    var isHeadshot: Bool?
    var isKill: Bool?
    var feedText: String?
    var matchActive: Bool?
    var timeRemaining: Int?
    var teamMode: Bool?
    var clientNanos: UInt64?
}

/// Real-time 2–8 player local-area transport using Network.framework (Bonjour + AWDL peer-to-peer).
final class LocalAreaTransport: ObservableObject {
    @Published var role: AreaRole = .idle
    @Published var discoveredRooms: [DiscoveredRoom] = []
    @Published var players: [AreaPlayer] = []
    @Published var roomName: String = ""
    @Published var statusText: String = "Scanning area…"
    @Published var rttMs: Int?
    @Published var isTeamMode: Bool = false

    let localPlayerId: String = UUID().uuidString.prefix(8).description
    var localPlayerName: String = UIDevice.current.name
    var localTeam: SquadTeam = .alpha

    // Callbacks delivered on MainActor
    var onMatchStarted: (() -> Void)?
    var onMatchEnded: (([AreaPlayer]) -> Void)?
    var onAuthoritativeHit: ((String, Int, Bool, Bool, String) -> Void)? // (victimId, damage, headshot, killed, feed)
    var onTimerTick: ((Int) -> Void)?

    private let netQueue = DispatchQueue(label: "com.zendergod.roomops.net", qos: .userInteractive)
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var hostConnections: [String: NWConnection] = [:]
    private var peerLastSeen: [String: Double] = [:]
    private var clientConnection: NWConnection?
    private var heartbeatTimer: DispatchSourceTimer?
    private var hostMatchTimer: DispatchSourceTimer?

    private var authoritativePlayers: [AreaPlayer] = []
    private var hostMatchActive: Bool = false
    private var hostTimeRemaining: Int = 90

    // MARK: - Area Discovery (Always-on radar in lobby)
    func startBrowsing() {
        netQueue.async { [weak self] in
            guard let self else { return }
            self.browser?.cancel()
            let params = NWParameters()
            params.includePeerToPeer = true
            let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: AreaNetworkParameters.serviceType, domain: nil)
            let b = NWBrowser(for: descriptor, using: params)
            b.browseResultsChangedHandler = { [weak self] results, _ in
                guard let self else { return }
                var rooms: [DiscoveredRoom] = []
                for result in results {
                    if case let .service(name, _, _, _) = result.endpoint {
                        if self.role == .hosting && name == self.roomName { continue }
                        var countStr = "1/8"
                        var modeStr = "FFA"
                        if case let .bonjour(txt) = result.metadata {
                            if let p = txt["players"] { countStr = p }
                            if let m = txt["mode"] { modeStr = m }
                        }
                        rooms.append(DiscoveredRoom(
                            id: name,
                            name: name,
                            playerCountText: countStr,
                            modeText: modeStr,
                            endpoint: result.endpoint
                        ))
                    }
                }
                DispatchQueue.main.async {
                    self.discoveredRooms = rooms.sorted { $0.name < $1.name }
                    if self.role == .idle {
                        self.statusText = rooms.isEmpty ? "No nearby rooms yet — Host one!" : "\(rooms.count) room(s) in area"
                    }
                }
            }
            b.start(queue: self.netQueue)
            self.browser = b
        }
    }

    // MARK: - Host a 2–8 Player Room
    func startHosting(roomName: String, playerName: String, teamMode: Bool) {
        let cleanRoom = roomName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "\(playerName)'s Arena" : roomName
        localPlayerName = playerName
        netQueue.async { [weak self] in
            guard let self else { return }
            self.teardownConnectionsOnly()

            let hostPlayer = AreaPlayer(
                id: self.localPlayerId,
                name: playerName,
                team: teamMode ? .alpha : .ffa,
                hp: 100, kills: 0, deaths: 0, headshots: 0, score: 0,
                isHost: true, respawnUntil: nil
            )
            self.authoritativePlayers = [hostPlayer]
            self.hostMatchActive = false
            self.hostTimeRemaining = 90

            do {
                let l = try NWListener(using: AreaNetworkParameters.tcp())
                self.updateListenerService(l, roomName: cleanRoom, count: 1, teamMode: teamMode)
                l.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    DispatchQueue.main.async {
                        switch state {
                        case .ready:
                            self.role = .hosting
                            self.roomName = cleanRoom
                            self.isTeamMode = teamMode
                            self.players = self.authoritativePlayers
                            self.statusText = "Hosting \(cleanRoom) · 1/\(AreaNetworkParameters.maxPlayers)"
                        case .failed(let err):
                            self.statusText = "Host error: \(err.localizedDescription)"
                        default: break
                        }
                    }
                }
                l.newConnectionHandler = { [weak self] conn in
                    self?.acceptIncoming(conn)
                }
                l.start(queue: self.netQueue)
                self.listener = l
                self.startHostHeartbeat()
            } catch {
                DispatchQueue.main.async {
                    self.statusText = "Could not host: \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - Join a Nearby Room
    func join(room: DiscoveredRoom, playerName: String) {
        localPlayerName = playerName
        netQueue.async { [weak self] in
            guard let self else { return }
            self.teardownConnectionsOnly()

            let conn = NWConnection(to: room.endpoint, using: AreaNetworkParameters.tcp())
            self.clientConnection = conn
            conn.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    DispatchQueue.main.async {
                        self.role = .client
                        self.roomName = room.name
                        self.statusText = "Connected to \(room.name)"
                    }
                    let hello = AreaPacket(kind: .hello, senderId: self.localPlayerId, senderName: playerName, team: self.localTeam)
                    self.sendPacket(hello, over: conn)
                    self.receiveLoop(on: conn, peerIdHint: nil, isHostSide: false)
                    self.startClientPingLoop()
                case .failed, .cancelled:
                    DispatchQueue.main.async {
                        if self.role == .client {
                            self.role = .idle
                            self.statusText = "Disconnected from \(room.name)"
                            self.rttMs = nil
                        }
                    }
                default: break
                }
            }
            conn.start(queue: self.netQueue)
        }
    }

    func leaveRoom() {
        netQueue.async { [weak self] in
            guard let self else { return }
            if let conn = self.clientConnection {
                self.sendPacket(AreaPacket(kind: .leave, senderId: self.localPlayerId), over: conn)
            }
            self.teardownConnectionsOnly()
            DispatchQueue.main.async {
                self.role = .idle
                self.players = []
                self.roomName = ""
                self.rttMs = nil
                self.statusText = "Scanning area…"
            }
        }
    }

    func stopAll() {
        netQueue.async { [weak self] in
            self?.teardownConnectionsOnly()
            self?.browser?.cancel()
            self?.browser = nil
        }
    }

    // MARK: - Gameplay Actions (Host-Authoritative Real-Time Sync)
    func hostStartMatch(durationSeconds: Int = 90) {
        netQueue.async { [weak self] in
            guard let self, self.role == .hosting else { return }
            for i in self.authoritativePlayers.indices {
                self.authoritativePlayers[i].hp = 100
                self.authoritativePlayers[i].kills = 0
                self.authoritativePlayers[i].deaths = 0
                self.authoritativePlayers[i].headshots = 0
                self.authoritativePlayers[i].score = 0
                self.authoritativePlayers[i].respawnUntil = nil
            }
            self.hostMatchActive = true
            self.hostTimeRemaining = durationSeconds
            let pkt = AreaPacket(
                kind: .startMatch,
                senderId: self.localPlayerId,
                roomName: self.roomName,
                players: self.authoritativePlayers,
                matchActive: true,
                timeRemaining: durationSeconds,
                teamMode: self.isTeamMode
            )
            self.broadcastFromHost(pkt)
            self.publishPlayersToMain()
            DispatchQueue.main.async {
                self.onMatchStarted?()
            }
            self.startHostMatchClock()
        }
    }

    func reportShotHit(targetId: String?, damage: Int, headshot: Bool) {
        netQueue.async { [weak self] in
            guard let self else { return }
            let pkt = AreaPacket(
                kind: .combatHit,
                senderId: self.localPlayerId,
                senderName: self.localPlayerName,
                targetId: targetId,
                damage: damage,
                isHeadshot: headshot
            )
            if self.role == .hosting {
                self.processCombatHitOnHost(pkt)
            } else if let conn = self.clientConnection {
                self.sendPacket(pkt, over: conn)
            }
        }
    }

    // MARK: - Internal Host / Client Wire Loops
    private func acceptIncoming(_ conn: NWConnection) {
        conn.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.receiveLoop(on: conn, peerIdHint: nil, isHostSide: true)
            }
        }
        conn.start(queue: netQueue)
    }

    private func receiveLoop(on conn: NWConnection, peerIdHint: String?, isHostSide: Bool) {
        // Read 4-byte big-endian length header
        conn.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] headerData, _, isComplete, error in
            guard let self else { return }
            if error != nil || isComplete || headerData == nil || headerData!.count < 4 {
                if isHostSide, let pid = peerIdHint {
                    self.removePeerOnHost(pid)
                }
                return
            }
            let len = Int(headerData!.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian })
            guard len > 0, len <= AreaNetworkParameters.maxPacketBytes else {
                conn.cancel()
                return
            }
            conn.receive(minimumIncompleteLength: len, maximumLength: len) { [weak self] payload, _, done, err in
                guard let self else { return }
                if err != nil || done || payload == nil || payload!.count < len {
                    if isHostSide, let pid = peerIdHint {
                        self.removePeerOnHost(pid)
                    }
                    return
                }
                var nextHint = peerIdHint
                if let pkt = try? JSONDecoder().decode(AreaPacket.self, from: payload!) {
                    if isHostSide {
                        nextHint = pkt.senderId
                        self.handlePacketOnHost(pkt, from: conn)
                    } else {
                        self.handlePacketOnClient(pkt)
                    }
                }
                self.receiveLoop(on: conn, peerIdHint: nextHint, isHostSide: isHostSide)
            }
        }
    }

    private func handlePacketOnHost(_ pkt: AreaPacket, from conn: NWConnection) {
        peerLastSeen[pkt.senderId] = AreaClock.nowSeconds()
        switch pkt.kind {
        case .hello:
            if authoritativePlayers.count >= AreaNetworkParameters.maxPlayers && !authoritativePlayers.contains(where: { $0.id == pkt.senderId }) {
                conn.cancel()
                return
            }
            hostConnections[pkt.senderId] = conn
            if !authoritativePlayers.contains(where: { $0.id == pkt.senderId }) {
                let assignedTeam: SquadTeam = isTeamMode
                    ? (authoritativePlayers.filter { $0.team == .alpha }.count <= authoritativePlayers.filter { $0.team == .bravo }.count ? .alpha : .bravo)
                    : .ffa
                authoritativePlayers.append(AreaPlayer(
                    id: pkt.senderId,
                    name: pkt.senderName ?? "Player",
                    team: assignedTeam,
                    hp: 100, kills: 0, deaths: 0, headshots: 0, score: 0,
                    isHost: false, respawnUntil: nil
                ))
            }
            refreshListenerTXT()
            broadcastRoomState()
            publishPlayersToMain()

        case .combatHit:
            processCombatHitOnHost(pkt)

        case .ping:
            let pong = AreaPacket(kind: .pong, senderId: localPlayerId, clientNanos: pkt.clientNanos)
            sendPacket(pong, over: conn)

        case .leave:
            removePeerOnHost(pkt.senderId)

        default:
            break
        }
    }

    private func processCombatHitOnHost(_ pkt: AreaPacket) {
        guard hostMatchActive else { return }
        guard let shooterIdx = authoritativePlayers.firstIndex(where: { $0.id == pkt.senderId }),
              authoritativePlayers[shooterIdx].isAlive else { return }

        let shooter = authoritativePlayers[shooterIdx]
        // Resolve explicit targetId or nearest alive opponent (auto-picks rival in 1v1 or next alive opponent)
        let victimIdx: Int?
        if let explicit = pkt.targetId,
           let idx = authoritativePlayers.firstIndex(where: { $0.id == explicit && $0.id != shooter.id && $0.isAlive }) {
            victimIdx = idx
        } else {
            victimIdx = authoritativePlayers.indices.first(where: { idx in
                let p = authoritativePlayers[idx]
                if p.id == shooter.id || !p.isAlive { return false }
                if isTeamMode && p.team == shooter.team { return false }
                return true
            })
        }
        guard let vIdx = victimIdx else { return }

        let dmg = max(1, min(150, pkt.damage ?? 34))
        let isHead = pkt.isHeadshot ?? false
        authoritativePlayers[vIdx].hp = max(0, authoritativePlayers[vIdx].hp - dmg)
        let killed = authoritativePlayers[vIdx].hp == 0

        let pts = (isHead ? 150 : 75) + (killed ? 100 : 0)
        authoritativePlayers[shooterIdx].score += pts
        if isHead { authoritativePlayers[shooterIdx].headshots += 1 }
        if killed {
            authoritativePlayers[shooterIdx].kills += 1
            authoritativePlayers[vIdx].deaths += 1
            authoritativePlayers[vIdx].respawnUntil = AreaClock.nowSeconds() + 3.0
        }

        let vName = authoritativePlayers[vIdx].name
        let feed = killed
            ? "\(shooter.name) \(isHead ? "HEADSHOT" : "TAGGED") \(vName) +\(pts)"
            : "\(shooter.name) hit \(vName) -\(dmg)"

        let evt = AreaPacket(
            kind: .combatEvent,
            senderId: shooter.id,
            senderName: shooter.name,
            players: authoritativePlayers,
            targetId: authoritativePlayers[vIdx].id,
            damage: dmg,
            isHeadshot: isHead,
            isKill: killed,
            feedText: feed,
            matchActive: hostMatchActive,
            timeRemaining: hostTimeRemaining,
            teamMode: isTeamMode
        )
        broadcastFromHost(evt)
        publishPlayersToMain()
        let victimId = authoritativePlayers[vIdx].id
        DispatchQueue.main.async {
            self.onAuthoritativeHit?(victimId, dmg, isHead, killed, feed)
        }
    }

    private func handlePacketOnClient(_ pkt: AreaPacket) {
        switch pkt.kind {
        case .roomState:
            if let list = pkt.players {
                DispatchQueue.main.async {
                    self.players = list
                    if let tm = pkt.teamMode { self.isTeamMode = tm }
                    self.statusText = "In \(self.roomName) · \(list.count)/\(AreaNetworkParameters.maxPlayers)"
                    if let rem = pkt.timeRemaining { self.onTimerTick?(rem) }
                    if pkt.matchActive == false, let rem = pkt.timeRemaining, rem <= 0 {
                        self.onMatchEnded?(list)
                    }
                }
            }
        case .startMatch:
            if let list = pkt.players {
                DispatchQueue.main.async {
                    self.players = list
                    if let tm = pkt.teamMode { self.isTeamMode = tm }
                    if let rem = pkt.timeRemaining { self.onTimerTick?(rem) }
                    self.onMatchStarted?()
                }
            }
        case .combatEvent:
            if let list = pkt.players {
                let victim = pkt.targetId ?? ""
                let dmg = pkt.damage ?? 0
                let head = pkt.isHeadshot ?? false
                let kill = pkt.isKill ?? false
                let feed = pkt.feedText ?? ""
                DispatchQueue.main.async {
                    self.players = list
                    self.onAuthoritativeHit?(victim, dmg, head, kill, feed)
                }
            }
        case .pong:
            if let sent = pkt.clientNanos {
                let now = AreaClock.nowNanos()
                if now >= sent {
                    let ms = Int((now - sent) / 1_000_000)
                    DispatchQueue.main.async { self.rttMs = ms }
                }
            }
        default:
            break
        }
    }

    private func removePeerOnHost(_ pid: String) {
        hostConnections.removeValue(forKey: pid)?.cancel()
        peerLastSeen.removeValue(forKey: pid)
        authoritativePlayers.removeAll { $0.id == pid && !$0.isHost }
        refreshListenerTXT()
        broadcastRoomState()
        publishPlayersToMain()
    }

    private func refreshListenerTXT() {
        guard let l = listener else { return }
        updateListenerService(l, roomName: roomName, count: authoritativePlayers.count, teamMode: isTeamMode)
    }

    private func updateListenerService(_ l: NWListener, roomName: String, count: Int, teamMode: Bool) {
        var txt = NWTXTRecord()
        txt["players"] = "\(count)/\(AreaNetworkParameters.maxPlayers)"
        txt["mode"] = teamMode ? "SQUADS" : "FFA"
        l.service = NWListener.Service(name: roomName, type: AreaNetworkParameters.serviceType, domain: nil, txtRecord: txt)
    }

    private func broadcastRoomState() {
        let pkt = AreaPacket(
            kind: .roomState,
            senderId: localPlayerId,
            roomName: roomName,
            players: authoritativePlayers,
            matchActive: hostMatchActive,
            timeRemaining: hostTimeRemaining,
            teamMode: isTeamMode
        )
        broadcastFromHost(pkt)
    }

    private func broadcastFromHost(_ pkt: AreaPacket) {
        for conn in hostConnections.values {
            sendPacket(pkt, over: conn)
        }
    }

    private func sendPacket(_ pkt: AreaPacket, over conn: NWConnection) {
        guard let body = try? JSONEncoder().encode(pkt), body.count <= AreaNetworkParameters.maxPacketBytes else { return }
        var len = UInt32(body.count).bigEndian
        var frame = Data(bytes: &len, count: 4)
        frame.append(body)
        conn.send(content: frame, completion: .idempotent)
    }

    private func publishPlayersToMain() {
        let snapshot = authoritativePlayers
        DispatchQueue.main.async {
            self.players = snapshot
            if self.role == .hosting {
                self.statusText = "Hosting \(self.roomName) · \(snapshot.count)/\(AreaNetworkParameters.maxPlayers)"
            }
        }
    }

    private func startHostHeartbeat() {
        heartbeatTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: netQueue)
        t.schedule(deadline: .now() + 1.0, repeating: 1.0)
        t.setEventHandler { [weak self] in
            guard let self, self.role == .hosting else { return }
            let now = AreaClock.nowSeconds()
            // Prune timed-out peers (ALO 6.0s memberTimeout policy)
            let stale = self.peerLastSeen.filter { now - $0.value > AreaNetworkParameters.peerTimeoutSeconds }.map(\.key)
            for pid in stale { self.removePeerOnHost(pid) }
            // Process 3-second respawns
            var changed = false
            for i in self.authoritativePlayers.indices {
                if let until = self.authoritativePlayers[i].respawnUntil, now >= until {
                    self.authoritativePlayers[i].hp = 100
                    self.authoritativePlayers[i].respawnUntil = nil
                    changed = true
                }
            }
            if changed {
                self.broadcastRoomState()
                self.publishPlayersToMain()
            }
        }
        t.resume()
        heartbeatTimer = t
    }

    private func startHostMatchClock() {
        hostMatchTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: netQueue)
        t.schedule(deadline: .now() + 1.0, repeating: 1.0)
        t.setEventHandler { [weak self] in
            guard let self, self.hostMatchActive else { return }
            self.hostTimeRemaining = max(0, self.hostTimeRemaining - 1)
            if self.hostTimeRemaining == 0 {
                self.hostMatchActive = false
                t.cancel()
            }
            self.broadcastRoomState()
            let rem = self.hostTimeRemaining
            let finalList = self.authoritativePlayers
            DispatchQueue.main.async {
                self.onTimerTick?(rem)
                if rem == 0 {
                    self.onMatchEnded?(finalList)
                }
            }
        }
        t.resume()
        hostMatchTimer = t
    }

    private func startClientPingLoop() {
        heartbeatTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: netQueue)
        t.schedule(deadline: .now() + 0.5, repeating: 1.5)
        t.setEventHandler { [weak self] in
            guard let self, let conn = self.clientConnection else { return }
            let ping = AreaPacket(kind: .ping, senderId: self.localPlayerId, clientNanos: AreaClock.nowNanos())
            self.sendPacket(ping, over: conn)
        }
        t.resume()
        heartbeatTimer = t
    }

    private func teardownConnectionsOnly() {
        heartbeatTimer?.cancel(); heartbeatTimer = nil
        hostMatchTimer?.cancel(); hostMatchTimer = nil
        listener?.cancel(); listener = nil
        clientConnection?.cancel(); clientConnection = nil
        for conn in hostConnections.values { conn.cancel() }
        hostConnections.removeAll()
        peerLastSeen.removeAll()
        authoritativePlayers.removeAll()
        hostMatchActive = false
    }
}
