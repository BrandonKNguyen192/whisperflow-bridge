package com.whisperbridge

import org.junit.Assert.*
import org.junit.Test
import java.nio.ByteBuffer
import java.util.Base64

class BleWireTest {
    @Test fun swiftHelloOpensOnlyWithPairedProfile() {
        // Created by BLESecurity.seal(.ack) using a synthetic test profile.
        val hello = Base64.getDecoder().decode("AluPKQGJkfVzGqUQjhGHywfqS5+/IRAa4OXsYbSI52hAv/0vFeAv30K6124nq77KZsHk6Ek2JW445vTWVxbR4+MgF4an1+eGJf2s+w5vY4YzFw==")
        val result = BleWire("interop-fixture").openAck(hello)
        assertTrue(result.contains("Test Mac") && result.contains("hello"))
        assertThrows(Exception::class.java) { BleWire("other").openAck(hello) }
        assertThrows(IllegalArgumentException::class.java) { BleWire("") }
    }

    @Test fun framingWorksAtSmallAndLargeMtus() {
        val bytes = BleWire("fixture").seal("test 💬".repeat(600))
        for (mtu in listOf(23, 185, 517)) {
            val frames = BleWire.frames(bytes, 0x8172, mtu)
            val result = java.io.ByteArrayOutputStream()
            frames.forEachIndexed { index, frame ->
                assertTrue(frame.size <= minOf(mtu - 3, 512))
                val buffer = ByteBuffer.wrap(frame)
                assertEquals(2, buffer.get().toInt())
                assertEquals(0x8172, buffer.short.toInt() and 65535)
                assertEquals(index, buffer.short.toInt())
                assertEquals(frames.size, buffer.short.toInt())
                result.write(frame, 7, frame.size - 7)
            }
            assertArrayEquals(bytes, result.toByteArray())
        }
        assertThrows(IllegalArgumentException::class.java) { BleWire.frames(ByteArray(65537), 1, 185) }
    }

    @Test fun distinctPairingRoutes() {
        val paired = Pairing.parse("whisperbridge://pair?transport=bluetooth&name=My%20Mac&token=a%2Bb%26c")!!
        assertTrue(paired.bluetooth)
        assertEquals("a+b&c", paired.token)
        assertEquals("My Mac", paired.name)
        assertTrue(paired.host.isEmpty())
        assertNull(Pairing.parse("whisperbridge://pair?transport=bluetooth"))
        assertNull(Pairing.parse("whisperbridge://pair?port=0&host=host"))
        assertFalse(Pairing.parse("whisperbridge://pair?host=10.0.0.2&token=a")!!.bluetooth)
        assertEquals("Tailscale", ProfileManager.Profile("Air", "100.81.0.2", 9877, "a").route)
        assertEquals("Wi-Fi", ProfileManager.Profile("Air", "192.168.1.3", 9877, "a").route)
        assertTrue(ProfileManager.Profile("Air", "", 9877, "a", true).configured)
    }
}
