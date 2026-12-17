package com.zendergod.roomops

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

data class DiscoveredRoom(
    val id: String,
    val name: String,
    val host: InetAddress,
    val port: Int,
    val playerCountText: String,
    val modeText: String
)

enum class AreaRole { IDLE, HOSTING, CLIENT }

/**
 * Android NSD (_roomops-ar._tcp) + TCP_NODELAY 2–8 player local-area transport.
 * Interoperates seamlessly with iOS/iPadOS Room Ops AR hosts and clients on the same Wi-Fi/hotspot.
 */
class LocalAreaTransport(context: Context) {
    private val appContext = context.applicationContext
    private val nsdManager = appContext.getSystemService(Context.NSD_SERVICE) as NsdManager
    private val wifiManager = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
    private var multicastLock: WifiManager.MulticastLock? = null

    val localPlayerId: String = UUID.randomUUID().toString().take(8)
    @Volatile var localPlayerName: String = Build.MODEL.ifBlank { "Android" }

    private val _role = MutableStateFlow(AreaRole.IDLE)
    val role: StateFlow<AreaRole> = _role.asStateFlow()

    private val _discoveredRooms = MutableStateFlow<List<DiscoveredRoom>>(emptyList())
    val discoveredRooms: StateFlow<List<DiscoveredRoom>> = _discoveredRooms.asStateFlow()

    private val _players = MutableStateFlow<List<AreaPlayer>>(emptyList())
    val players: StateFlow<List<AreaPlayer>> = _players.asStateFlow()

    private val _roomName = MutableStateFlow("")
    val roomName: StateFlow<String> = _roomName.asStateFlow()

    private val _statusText = MutableStateFlow("Scanning area…")
    val statusText: StateFlow<String> = _statusText.asStateFlow()

    private val _rttMs = MutableStateFlow<Int?>(null)
    val rttMs: StateFlow<Int?> = _rttMs.asStateFlow()

    private val _isTeamMode = MutableStateFlow(false)
    val isTeamMode: StateFlow<Boolean> = _isTeamMode.asStateFlow()

    var onMatchStarted: (() -> Unit)? = null
    var onMatchEnded: ((List<AreaPlayer>) -> Unit)? = null
    var onAuthoritativeHit: ((String, Int, Boolean, Boolean, String) -> Unit)? = null
    var onTimerTick: ((Int) -> Unit)? = null

    private val ioExecutor = Executors.newCachedThreadPool()
    private val scheduler = Executors.newSingleThreadScheduledExecutor()

    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private var registrationListener: NsdManager.RegistrationListener? = null
    private val discoveredMap = ConcurrentHashMap<String, DiscoveredRoom>()

    private var serverSocket: ServerSocket? = null
    private val hostClients = ConcurrentHashMap<String, ClientPeer>()
    private val authoritativeLock = Any()
    private val authoritativePlayers = mutableListOf<AreaPlayer>()
    @Volatile private var hostMatchActive = false
    @Volatile private var hostTimeRemaining = 90

    private var clientSocket: Socket? = null
    private var clientOut: OutputStream? = null
    private var heartbeatTask: ScheduledFuture<*>? = null
    private var matchClockTask: ScheduledFuture<*>? = null

    private data class ClientPeer(
        val socket: Socket,
        val out: OutputStream,
        @Volatile var lastSeenSec: Double
    )

    private fun nowSec(): Double = System.nanoTime() / 1_000_000_000.0

    fun startBrowsing() {
        stopBrowsing()
        try {
            multicastLock = wifiManager?.createMulticastLock("RoomOpsNSD")?.apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (_: Exception) {}

        val listener = object : NsdManager.DiscoveryListener {
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                _statusText.value = "Area radar unavailable ($errorCode)"
            }
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onDiscoveryStarted(serviceType: String) {
                if (_role.value == AreaRole.IDLE) _statusText.value = "Scanning Wi-Fi area…"
            }
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                if (_role.value == AreaRole.HOSTING && serviceInfo.serviceName == _roomName.value) return
                resolveService(serviceInfo)
            }
            override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                discoveredMap.remove(serviceInfo.serviceName)
                publishDiscovered()
            }
        }
        discoveryListener = listener
        try {
            nsdManager.discoverServices(AreaConstants.SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (e: Exception) {
            _statusText.value = "Discovery error: ${e.message}"
        }
    }

    @Suppress("DEPRECATION")
    private fun resolveService(info: NsdServiceInfo) {
        try {
            nsdManager.resolveService(info, object : NsdManager.ResolveListener {
                override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}
                override fun onServiceResolved(resolved: NsdServiceInfo) {
                    val host = resolved.host ?: return
                    val port = resolved.port
                    if (port <= 0) return
                    val attrs = resolved.attributes
                    val count = attrs["players"]?.let { String(it, Charsets.UTF_8) } ?: "1/8"
                    val mode = attrs["mode"]?.let { String(it, Charsets.UTF_8) } ?: "FFA"
                    val room = DiscoveredRoom(
                        id = resolved.serviceName,
                        name = resolved.serviceName,
                        host = host,
                        port = port,
                        playerCountText = count,
                        modeText = mode
                    )
                    discoveredMap[room.id] = room
                    publishDiscovered()
                }
            })
        } catch (_: Exception) {}
    }

    private fun publishDiscovered() {
        val list = discoveredMap.values.sortedBy { it.name }
        _discoveredRooms.value = list
        if (_role.value == AreaRole.IDLE) {
            _statusText.value = if (list.isEmpty()) "No nearby rooms — Host one!" else "${list.size} room(s) in area"
        }
    }

    fun startHosting(roomName: String, playerName: String, teamMode: Boolean) {
        val cleanRoom = roomName.trim().ifEmpty { "${playerName.take(14)}'s Arena" }
        localPlayerName = playerName
        ioExecutor.execute {
            teardownConnectionsOnly()
            try {
                val ss = ServerSocket().apply {
                    reuseAddress = true
                    bind(InetSocketAddress(0))
                }
                serverSocket = ss
                synchronized(authoritativeLock) {
                    authoritativePlayers.clear()
                    authoritativePlayers.add(
                        AreaPlayer(
                            id = localPlayerId,
                            name = playerName,
                            team = if (teamMode) SquadTeam.ALPHA else SquadTeam.FFA,
                            isHost = true
                        )
                    )
                }
                hostMatchActive = false
                hostTimeRemaining = 90
                _isTeamMode.value = teamMode
                _roomName.value = cleanRoom
                _role.value = AreaRole.HOSTING
                publishPlayers()
                registerNsd(cleanRoom, ss.localPort, 1, teamMode)
                startHostHeartbeat()

                while (!ss.isClosed) {
                    val sock = try { ss.accept() } catch (_: Exception) { break }
                    sock.tcpNoDelay = true
                    sock.keepAlive = true
                    ioExecutor.execute { handleHostClientLoop(sock) }
                }
            } catch (e: Exception) {
                _statusText.value = "Host failed: ${e.message}"
                _role.value = AreaRole.IDLE
            }
        }
    }

    private fun registerNsd(roomName: String, port: Int, count: Int, teamMode: Boolean) {
        unregisterNsd()
        val info = NsdServiceInfo().apply {
            serviceName = roomName
            serviceType = AreaConstants.SERVICE_TYPE
            setPort(port)
            setAttribute("players", "$count/${AreaConstants.MAX_PLAYERS}")
            setAttribute("mode", if (teamMode) "SQUADS" else "FFA")
        }
        val reg = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(serviceInfo: NsdServiceInfo) {
                _roomName.value = serviceInfo.serviceName
                _statusText.value = "Hosting ${serviceInfo.serviceName} · $count/${AreaConstants.MAX_PLAYERS}"
            }
            override fun onRegistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                _statusText.value = "NSD register error ($errorCode)"
            }
            override fun onServiceUnregistered(serviceInfo: NsdServiceInfo) {}
            override fun onUnregistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}
        }
        registrationListener = reg
        try {
            nsdManager.registerService(info, NsdManager.PROTOCOL_DNS_SD, reg)
        } catch (_: Exception) {}
    }

    private fun unregisterNsd() {
        registrationListener?.let {
            try { nsdManager.unregisterService(it) } catch (_: Exception) {}
        }
        registrationListener = null
    }

    fun join(room: DiscoveredRoom, playerName: String) {
        localPlayerName = playerName
        ioExecutor.execute {
            teardownConnectionsOnly()
            try {
                val sock = Socket().apply {
                    tcpNoDelay = true
                    keepAlive = true
                    connect(InetSocketAddress(room.host, room.port), 6000)
                }
                clientSocket = sock
                val out = sock.getOutputStream()
                clientOut = out
                _role.value = AreaRole.CLIENT
                _roomName.value = room.name
                _statusText.value = "Connected to ${room.name}"

                sendFrame(out, AreaPacket(kind = AreaPacketKind.HELLO, senderId = localPlayerId, senderName = playerName))
                startClientPingLoop()

                val input = sock.getInputStream()
                while (!sock.isClosed) {
                    val pkt = AreaFraming.readFrame(input) ?: break
                    handlePacketOnClient(pkt)
                }
            } catch (e: Exception) {
                _statusText.value = "Connection lost: ${e.message ?: "disconnected"}"
            } finally {
                if (_role.value == AreaRole.CLIENT) {
                    _role.value = AreaRole.IDLE
                    _rttMs.value = null
                }
            }
        }
    }

    fun leaveRoom() {
        ioExecutor.execute {
            clientOut?.let { sendFrame(it, AreaPacket(kind = AreaPacketKind.LEAVE, senderId = localPlayerId)) }
            teardownConnectionsOnly()
            _role.value = AreaRole.IDLE
            _players.value = emptyList()
            _roomName.value = ""
            _rttMs.value = null
            publishDiscovered()
        }
    }

    fun stopAll() {
        stopBrowsing()
        ioExecutor.execute { teardownConnectionsOnly() }
        scheduler.shutdownNow()
    }

    private fun stopBrowsing() {
        discoveryListener?.let {
            try { nsdManager.stopServiceDiscovery(it) } catch (_: Exception) {}
        }
        discoveryListener = null
        try { multicastLock?.release() } catch (_: Exception) {}
        multicastLock = null
    }

    fun hostStartMatch(durationSeconds: Int = 90) {
        ioExecutor.execute {
            if (_role.value != AreaRole.HOSTING) return@execute
            val snapshot: List<AreaPlayer>
            synchronized(authoritativeLock) {
                for (i in authoritativePlayers.indices) {
                    authoritativePlayers[i] = authoritativePlayers[i].copy(
                        hp = 100, kills = 0, deaths = 0, headshots = 0, score = 0, respawnUntil = null
                    )
                }
                snapshot = authoritativePlayers.toList()
            }
            hostMatchActive = true
            hostTimeRemaining = durationSeconds
            broadcastFromHost(
                AreaPacket(
                    kind = AreaPacketKind.START_MATCH,
                    senderId = localPlayerId,
                    roomName = _roomName.value,
                    players = snapshot,
                    matchActive = true,
                    timeRemaining = durationSeconds,
                    teamMode = _isTeamMode.value
                )
            )
            publishPlayers()
            onMatchStarted?.invoke()
            startHostMatchClock()
        }
    }

    fun reportShotHit(targetId: String?, damage: Int, headshot: Boolean) {
        ioExecutor.execute {
            val pkt = AreaPacket(
                kind = AreaPacketKind.COMBAT_HIT,
                senderId = localPlayerId,
                senderName = localPlayerName,
                targetId = targetId,
                damage = damage,
                isHeadshot = headshot
            )
            if (_role.value == AreaRole.HOSTING) {
                processCombatHitOnHost(pkt)
            } else {
                clientOut?.let { sendFrame(it, pkt) }
            }
        }
    }

    private fun handleHostClientLoop(sock: Socket) {
        var peerId: String? = null
        try {
            val out = sock.getOutputStream()
            val input = sock.getInputStream()
            while (!sock.isClosed) {
                val pkt = AreaFraming.readFrame(input) ?: break
                peerId = pkt.senderId
                when (pkt.kind) {
                    AreaPacketKind.HELLO -> {
                        val accepted = synchronized(authoritativeLock) {
                            val exists = authoritativePlayers.any { it.id == pkt.senderId }
                            if (!exists && authoritativePlayers.size >= AreaConstants.MAX_PLAYERS) {
                                false
                            } else {
                                if (!exists) {
                                    val team = if (_isTeamMode.value) {
                                        val alpha = authoritativePlayers.count { it.team == SquadTeam.ALPHA }
                                        val bravo = authoritativePlayers.count { it.team == SquadTeam.BRAVO }
                                        if (alpha <= bravo) SquadTeam.ALPHA else SquadTeam.BRAVO
                                    } else SquadTeam.FFA
                                    authoritativePlayers.add(
                                        AreaPlayer(id = pkt.senderId, name = pkt.senderName ?: "Player", team = team)
                                    )
                                }
                                true
                            }
                        }
                        if (!accepted) {
                            sock.close()
                            return
                        }
                        hostClients[pkt.senderId] = ClientPeer(sock, out, nowSec())
                        broadcastRoomState()
                        publishPlayers()
                    }
                    AreaPacketKind.COMBAT_HIT -> {
                        hostClients[pkt.senderId]?.lastSeenSec = nowSec()
                        processCombatHitOnHost(pkt)
                    }
                    AreaPacketKind.PING -> {
                        hostClients[pkt.senderId]?.lastSeenSec = nowSec()
                        sendFrame(out, AreaPacket(kind = AreaPacketKind.PONG, senderId = localPlayerId, clientNanos = pkt.clientNanos))
                    }
                    AreaPacketKind.LEAVE -> break
                    else -> hostClients[pkt.senderId]?.lastSeenSec = nowSec()
                }
            }
        } catch (_: Exception) {
        } finally {
            peerId?.let { removePeerOnHost(it) }
            try { sock.close() } catch (_: Exception) {}
        }
    }

    private fun processCombatHitOnHost(pkt: AreaPacket) {
        if (!hostMatchActive) return
        var event: AreaPacket? = null
        var victimId = ""
        var dmg = 0
        var isHead = false
        var killed = false
        var feed = ""

        synchronized(authoritativeLock) {
            val sIdx = authoritativePlayers.indexOfFirst { it.id == pkt.senderId && it.isAlive }
            if (sIdx < 0) return
            val shooter = authoritativePlayers[sIdx]
            val teamMode = _isTeamMode.value
            val vIdx = if (pkt.targetId != null) {
                authoritativePlayers.indexOfFirst { it.id == pkt.targetId && it.id != shooter.id && it.isAlive }
            } else {
                authoritativePlayers.indexOfFirst { p ->
                    p.id != shooter.id && p.isAlive && (!teamMode || p.team != shooter.team)
                }
            }
            if (vIdx < 0) return

            val victim = authoritativePlayers[vIdx]
            dmg = (pkt.damage ?: 34).coerceIn(1, 150)
            isHead = pkt.isHeadshot == true
            val newHp = (victim.hp - dmg).coerceAtLeast(0)
            killed = newHp == 0
            val pts = (if (isHead) 150 else 75) + (if (killed) 100 else 0)

            authoritativePlayers[vIdx] = victim.copy(
                hp = newHp,
                deaths = victim.deaths + if (killed) 1 else 0,
                respawnUntil = if (killed) nowSec() + 3.0 else victim.respawnUntil
            )
            authoritativePlayers[sIdx] = shooter.copy(
                score = shooter.score + pts,
                headshots = shooter.headshots + if (isHead) 1 else 0,
                kills = shooter.kills + if (killed) 1 else 0
            )
            victimId = victim.id
            feed = if (killed) {
                "${shooter.name} ${if (isHead) "HEADSHOT" else "TAGGED"} ${victim.name} +$pts"
            } else {
                "${shooter.name} hit ${victim.name} -$dmg"
            }
            event = AreaPacket(
                kind = AreaPacketKind.COMBAT_EVENT,
                senderId = shooter.id,
                senderName = shooter.name,
                players = authoritativePlayers.toList(),
                targetId = victimId,
                damage = dmg,
                isHeadshot = isHead,
                isKill = killed,
                feedText = feed,
                matchActive = hostMatchActive,
                timeRemaining = hostTimeRemaining,
                teamMode = teamMode
            )
        }
        event?.let {
            broadcastFromHost(it)
            publishPlayers()
            onAuthoritativeHit?.invoke(victimId, dmg, isHead, killed, feed)
        }
    }

    private fun handlePacketOnClient(pkt: AreaPacket) {
        when (pkt.kind) {
            AreaPacketKind.ROOM_STATE -> {
                pkt.players?.let { list ->
                    _players.value = list
                    pkt.teamMode?.let { _isTeamMode.value = it }
                    _statusText.value = "In ${_roomName.value} · ${list.size}/${AreaConstants.MAX_PLAYERS}"
                    pkt.timeRemaining?.let { rem ->
                        onTimerTick?.invoke(rem)
                        if (pkt.matchActive == false && rem <= 0) onMatchEnded?.invoke(list)
                    }
                }
            }
            AreaPacketKind.START_MATCH -> {
                pkt.players?.let { list ->
                    _players.value = list
                    pkt.teamMode?.let { _isTeamMode.value = it }
                    pkt.timeRemaining?.let { onTimerTick?.invoke(it) }
                    onMatchStarted?.invoke()
                }
            }
            AreaPacketKind.COMBAT_EVENT -> {
                pkt.players?.let { list ->
                    _players.value = list
                    onAuthoritativeHit?.invoke(
                        pkt.targetId ?: "",
                        pkt.damage ?: 0,
                        pkt.isHeadshot == true,
                        pkt.isKill == true,
                        pkt.feedText ?: ""
                    )
                }
            }
            AreaPacketKind.PONG -> {
                val sent = pkt.clientNanos ?: return
                val now = System.nanoTime()
                if (now >= sent) _rttMs.value = ((now - sent) / 1_000_000L).toInt()
            }
            else -> {}
        }
    }

    private fun removePeerOnHost(pid: String) {
        hostClients.remove(pid)?.let { try { it.socket.close() } catch (_: Exception) {} }
        synchronized(authoritativeLock) {
            authoritativePlayers.removeAll { it.id == pid && !it.isHost }
        }
        broadcastRoomState()
        publishPlayers()
    }

    private fun broadcastRoomState() {
        val snap = synchronized(authoritativeLock) { authoritativePlayers.toList() }
        broadcastFromHost(
            AreaPacket(
                kind = AreaPacketKind.ROOM_STATE,
                senderId = localPlayerId,
                roomName = _roomName.value,
                players = snap,
                matchActive = hostMatchActive,
                timeRemaining = hostTimeRemaining,
                teamMode = _isTeamMode.value
            )
        )
    }

    private fun broadcastFromHost(pkt: AreaPacket) {
        val bytes = try { AreaFraming.encodeFrame(pkt) } catch (_: Exception) { return }
        for ((pid, peer) in hostClients) {
            try {
                synchronized(peer.out) {
                    peer.out.write(bytes)
                    peer.out.flush()
                }
            } catch (_: Exception) {
                removePeerOnHost(pid)
            }
        }
    }

    private fun sendFrame(out: OutputStream, pkt: AreaPacket) {
        try {
            val bytes = AreaFraming.encodeFrame(pkt)
            synchronized(out) {
                out.write(bytes)
                out.flush()
            }
        } catch (_: Exception) {}
    }

    private fun publishPlayers() {
        val snap = synchronized(authoritativeLock) { authoritativePlayers.toList() }
        _players.value = snap
        if (_role.value == AreaRole.HOSTING) {
            _statusText.value = "Hosting ${_roomName.value} · ${snap.size}/${AreaConstants.MAX_PLAYERS}"
        }
    }

    private fun startHostHeartbeat() {
        heartbeatTask?.cancel(false)
        heartbeatTask = scheduler.scheduleAtFixedRate({
            if (_role.value != AreaRole.HOSTING) return@scheduleAtFixedRate
            val now = nowSec()
            val stale = hostClients.entries.filter { now - it.value.lastSeenSec > AreaConstants.PEER_TIMEOUT_SECONDS }.map { it.key }
            stale.forEach { removePeerOnHost(it) }
            var changed = false
            synchronized(authoritativeLock) {
                for (i in authoritativePlayers.indices) {
                    val until = authoritativePlayers[i].respawnUntil
                    if (until != null && now >= until) {
                        authoritativePlayers[i] = authoritativePlayers[i].copy(hp = 100, respawnUntil = null)
                        changed = true
                    }
                }
            }
            if (changed) {
                broadcastRoomState()
                publishPlayers()
            }
        }, 1, 1, TimeUnit.SECONDS)
    }

    private fun startHostMatchClock() {
        matchClockTask?.cancel(false)
        matchClockTask = scheduler.scheduleAtFixedRate({
            if (!hostMatchActive) return@scheduleAtFixedRate
            hostTimeRemaining = (hostTimeRemaining - 1).coerceAtLeast(0)
            if (hostTimeRemaining == 0) {
                hostMatchActive = false
                matchClockTask?.cancel(false)
            }
            broadcastRoomState()
            onTimerTick?.invoke(hostTimeRemaining)
            if (hostTimeRemaining == 0) {
                val finalList = synchronized(authoritativeLock) { authoritativePlayers.toList() }
                onMatchEnded?.invoke(finalList)
            }
        }, 1, 1, TimeUnit.SECONDS)
    }

    private fun startClientPingLoop() {
        heartbeatTask?.cancel(false)
        heartbeatTask = scheduler.scheduleAtFixedRate({
            clientOut?.let {
                sendFrame(it, AreaPacket(kind = AreaPacketKind.PING, senderId = localPlayerId, clientNanos = System.nanoTime()))
            }
        }, 500, 1500, TimeUnit.MILLISECONDS)
    }

    private fun teardownConnectionsOnly() {
        heartbeatTask?.cancel(false); heartbeatTask = null
        matchClockTask?.cancel(false); matchClockTask = null
        unregisterNsd()
        try { serverSocket?.close() } catch (_: Exception) {}
        serverSocket = null
        try { clientSocket?.close() } catch (_: Exception) {}
        clientSocket = null
        clientOut = null
        for (peer in hostClients.values) {
            try { peer.socket.close() } catch (_: Exception) {}
        }
        hostClients.clear()
        synchronized(authoritativeLock) { authoritativePlayers.clear() }
        hostMatchActive = false
    }
}
