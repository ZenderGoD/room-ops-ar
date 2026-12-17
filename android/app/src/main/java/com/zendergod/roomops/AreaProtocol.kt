package com.zendergod.roomops

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.DataInputStream
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Exact cross-platform wire protocol parity with iOS LocalAreaTransport.swift.
 * Speaks 4-byte big-endian UInt32 length-prefixed JSON over Bonjour/NSD _roomops-ar._tcp.
 */
object AreaConstants {
    const val SERVICE_TYPE = "_roomops-ar._tcp."
    const val MAX_PLAYERS = 8
    const val MAX_PACKET_BYTES = 8192
    const val PEER_TIMEOUT_SECONDS = 6.0
}

@Serializable
enum class SquadTeam(val label: String) {
    @SerialName("FFA") FFA("FFA"),
    @SerialName("ALPHA") ALPHA("ALPHA"),
    @SerialName("BRAVO") BRAVO("BRAVO")
}

@Serializable
data class AreaPlayer(
    val id: String,
    val name: String,
    val team: SquadTeam = SquadTeam.FFA,
    val hp: Int = 100,
    val kills: Int = 0,
    val deaths: Int = 0,
    val headshots: Int = 0,
    val score: Int = 0,
    val isHost: Boolean = false,
    val respawnUntil: Double? = null
) {
    val isAlive: Boolean get() = hp > 0
}

@Serializable
enum class AreaPacketKind {
    @SerialName("hello") HELLO,
    @SerialName("roomState") ROOM_STATE,
    @SerialName("startMatch") START_MATCH,
    @SerialName("combatHit") COMBAT_HIT,
    @SerialName("combatEvent") COMBAT_EVENT,
    @SerialName("ping") PING,
    @SerialName("pong") PONG,
    @SerialName("leave") LEAVE
}

@Serializable
data class AreaPacket(
    val kind: AreaPacketKind,
    val senderId: String,
    val senderName: String? = null,
    val team: SquadTeam? = null,
    val roomName: String? = null,
    val players: List<AreaPlayer>? = null,
    val targetId: String? = null,
    val damage: Int? = null,
    val isHeadshot: Boolean? = null,
    val isKill: Boolean? = null,
    val feedText: String? = null,
    val matchActive: Boolean? = null,
    val timeRemaining: Int? = null,
    val teamMode: Boolean? = null,
    val clientNanos: Long? = null
)

object AreaFraming {
    val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
        explicitNulls = false
    }

    fun encodeFrame(packet: AreaPacket): ByteArray {
        val body = json.encodeToString(packet).toByteArray(Charsets.UTF_8)
        require(body.size <= AreaConstants.MAX_PACKET_BYTES) {
            "Packet exceeds ${AreaConstants.MAX_PACKET_BYTES} bytes (${body.size})"
        }
        val out = ByteBuffer.allocate(4 + body.size).order(ByteOrder.BIG_ENDIAN)
        out.putInt(body.size)
        out.put(body)
        return out.array()
    }

    fun readFrame(input: InputStream): AreaPacket? {
        val dis = DataInputStream(input)
        val len = try {
            dis.readInt()
        } catch (_: Exception) {
            return null
        }
        if (len <= 0 || len > AreaConstants.MAX_PACKET_BYTES) return null
        val buf = ByteArray(len)
        return try {
            dis.readFully(buf)
            json.decodeFromString<AreaPacket>(String(buf, Charsets.UTF_8))
        } catch (_: Exception) {
            null
        }
    }
}
