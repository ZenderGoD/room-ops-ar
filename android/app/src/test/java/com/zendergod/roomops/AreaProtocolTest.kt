package com.zendergod.roomops

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

class AreaProtocolTest {

    @Test
    fun roundTripFrameMatchesIosBigEndianFormat() {
        val original = AreaPacket(
            kind = AreaPacketKind.COMBAT_EVENT,
            senderId = "a1b2c3d4",
            senderName = "Pixel",
            players = listOf(
                AreaPlayer(id = "host1", name = "iPad", team = SquadTeam.ALPHA, hp = 66, kills = 3, deaths = 1, headshots = 1, score = 425, isHost = true),
                AreaPlayer(id = "a1b2c3d4", name = "Pixel", team = SquadTeam.BRAVO, hp = 100, kills = 4, deaths = 0, headshots = 2, score = 600, isHost = false)
            ),
            targetId = "host1",
            damage = 34,
            isHeadshot = false,
            isKill = false,
            feedText = "Pixel hit iPad -34",
            matchActive = true,
            timeRemaining = 74,
            teamMode = true
        )

        val frame = AreaFraming.encodeFrame(original)
        val headerLen = ByteBuffer.wrap(frame, 0, 4).order(ByteOrder.BIG_ENDIAN).int
        assertEquals(frame.size - 4, headerLen)
        assertTrue(headerLen <= AreaConstants.MAX_PACKET_BYTES)

        val decoded = AreaFraming.readFrame(ByteArrayInputStream(frame))
        assertNotNull(decoded)
        assertEquals(original, decoded)

        // Ensure default values are serialized so Swift Codable never hits keyNotFound
        val jsonText = String(frame, 4, headerLen, Charsets.UTF_8)
        assertTrue(jsonText.contains("\"hp\":100"))
        assertTrue(jsonText.contains("\"deaths\":0"))
        assertTrue(jsonText.contains("\"isHost\":false"))
    }

    @Test
    fun decodesRawIosJsonPayloadCleanly() {
        // Exact JSON structure produced by Swift JSONEncoder on iOS LocalAreaTransport.swift
        val iosJson = """{"kind":"roomState","senderId":"ios99","roomName":"Hallway","players":[{"id":"ios99","name":"iPhone","team":"FFA","hp":100,"kills":2,"deaths":0,"headshots":1,"score":350,"isHost":true}],"matchActive":true,"timeRemaining":82,"teamMode":false}"""
        val bytes = iosJson.toByteArray(Charsets.UTF_8)
        val framed = ByteBuffer.allocate(4 + bytes.size).order(ByteOrder.BIG_ENDIAN).putInt(bytes.size).put(bytes).array()

        val pkt = AreaFraming.readFrame(ByteArrayInputStream(framed))
        assertNotNull(pkt)
        assertEquals(AreaPacketKind.ROOM_STATE, pkt!!.kind)
        assertEquals("Hallway", pkt.roomName)
        assertEquals(1, pkt.players?.size)
        assertEquals("iPhone", pkt.players?.first()?.name)
        assertEquals(SquadTeam.FFA, pkt.players?.first()?.team)
    }

    @Test
    fun rejectsOversizedCorruptHeader() {
        val badHeader = ByteBuffer.allocate(8).order(ByteOrder.BIG_ENDIAN).putInt(AreaConstants.MAX_PACKET_BYTES + 1).putInt(0).array()
        assertNull(AreaFraming.readFrame(ByteArrayInputStream(badHeader)))
    }
}
