package com.whisperbridge

import java.nio.ByteBuffer
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** Same v2 envelope and big-endian notification header as BridgeBLECore. */
internal class BleWire(token: String) {
    companion object {
        val service: UUID = UUID.fromString("6E1B0001-7A3C-4F5D-9B21-57A1B7E0B4C1")
        val message: UUID = UUID.fromString("6E1B0002-7A3C-4F5D-9B21-57A1B7E0B4C1")
        val ack: UUID = UUID.fromString("6E1B0003-7A3C-4F5D-9B21-57A1B7E0B4C1")
        val cccd: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
        private const val VERSION: Byte = 2
        private const val HEADER = 7

        fun frames(payload: ByteArray, id: Int, mtu: Int): List<ByteArray> {
            require(id in 1..65535 && payload.size in 1..65536)
            val size = minOf(512, mtu - 3) - HEADER
            require(size > 0)
            val count = (payload.size + size - 1) / size
            return List(count) { index ->
                val offset = index * size
                val length = minOf(size, payload.size - offset)
                ByteBuffer.allocate(HEADER + length).put(VERSION).putShort(id.toShort())
                    .putShort(index.toShort()).putShort(count.toShort())
                    .put(payload, offset, length).array()
            }
        }
    }

    private val key: SecretKeySpec

    init {
        require(token.isNotBlank())
        // RFC 5869 HKDF-SHA256, one 32-byte output block.
        val hmac = Mac.getInstance("HmacSHA256")
        hmac.init(SecretKeySpec("whisperbridge".toByteArray(), "HmacSHA256"))
        val prk = hmac.doFinal(token.toByteArray())
        hmac.init(SecretKeySpec(prk, "HmacSHA256"))
        key = SecretKeySpec(hmac.doFinal("whisperbridge-ble-v2\u0001".toByteArray()), "AES")
    }

    fun seal(message: String): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        require(cipher.iv.size == 12)
        cipher.updateAAD("msg".toByteArray())
        return byteArrayOf(VERSION) + cipher.iv + cipher.doFinal(message.toByteArray())
    }

    fun openAck(data: ByteArray): String {
        require(data.size in 30..512 && data[0] == VERSION)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, data, 1, 12))
        cipher.updateAAD("ack".toByteArray())
        return cipher.doFinal(data, 13, data.size - 13).toString(Charsets.UTF_8)
    }
}
