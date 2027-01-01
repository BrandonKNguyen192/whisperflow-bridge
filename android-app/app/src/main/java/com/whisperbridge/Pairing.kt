package com.whisperbridge

import java.net.URI
import java.net.URLDecoder

/** Parses a pairing payload (from a scanned QR or a deep link) into host/port/token. */
object Pairing {
    /** True for the Tailscale CGNAT range 100.64.0.0/10. */
    fun isTailscale(host: String): Boolean {
        val parts = host.split(".")
        if (parts.size != 4) return false
        val a = parts[0].toIntOrNull() ?: return false
        val b = parts[1].toIntOrNull() ?: return false
        return a == 100 && b in 64..127
    }

    fun labelFor(host: String, suggestedName: String = ""): String {
        val cleaned = suggestedName
            .filter { it.isLetterOrDigit() || it == ' ' || it == '-' || it == '_' || it == '.' }
            .trim()
            .take(24)
        if (cleaned.isNotEmpty()) return cleaned
        return if (isTailscale(host)) "Tailscale" else "MacBook Pro"
    }

    data class Parsed(val host: String, val port: Int, val token: String, val name: String = "", val bluetooth: Boolean = false)

    fun parse(text: String): Parsed? {
        val t = text.trim()
        if (t.isEmpty()) return null
        if ("://" !in t) {
            if (t.count { it == ':' } != 1 || t.any { it.isWhitespace() }) return null
            val port = t.substringAfter(':').toIntOrNull() ?: return null
            val host = t.substringBefore(':')
            return if (host.isNotBlank() && port in 1..65535) Parsed(host, port, "") else null
        }
        return try {
            val uri = URI(t)
            val query = uri.rawQuery.orEmpty().split("&").associate {
                val value = it.substringAfter("=", "").replace("+", "%2B")
                it.substringBefore("=") to URLDecoder.decode(value, "UTF-8")
            }
            val bluetooth = uri.scheme == "whisperbridge" && query["transport"].equals("bluetooth", true)
            val token = query["token"].orEmpty()
            val name = query["name"].orEmpty()
            val host: String
            val port: Int
            when (uri.scheme) {
                "whisperbridge" -> {
                    if (uri.host != "pair") return null
                    port = (query["port"] ?: "9877").toIntOrNull() ?: return null
                    host = if (bluetooth) "" else query["host"].orEmpty().trim()
                }
                "http", "https" -> {
                    host = uri.host ?: return null
                    port = if (uri.port == -1) 9877 else uri.port
                }
                else -> return null
            }
            if (port !in 1..65535 || (if (bluetooth) token.isBlank() else host.isBlank())) return null
            Parsed(host, port, token, name, bluetooth)
        } catch (_: Exception) {
            null
        }
    }
}
