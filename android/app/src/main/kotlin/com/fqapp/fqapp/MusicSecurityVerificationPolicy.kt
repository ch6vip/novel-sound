package com.fqapp.fqapp

import java.net.URI
import java.util.Locale

/** Matches MusicPhoneProtocol.safeSecurityUrl. Tencent CAPTCHA assets may use
 * its official CDN, but those hosts never become top-level destinations. */
internal object MusicSecurityVerificationPolicy {
    private val navigationRoots = setOf("qq.com", "tencentmusic.com")
    private val resourceRoots = navigationRoots + setOf("gtimg.com", "qcloud.com")

    fun allowsNavigation(raw: String): Boolean = allows(raw, navigationRoots)
    fun allowsResource(raw: String): Boolean = allows(raw, resourceRoots)

    private fun allows(raw: String, roots: Set<String>): Boolean {
        if (raw.isEmpty() || raw.length > 8192 || raw.any { it <= ' ' || it == '\u007f' || it == '\\' }) {
            return false
        }
        return try {
            val uri = URI(raw)
            val host = uri.host?.lowercase(Locale.ROOT) ?: return false
            uri.scheme.equals("https", ignoreCase = true) &&
                (uri.port == -1 || uri.port == 443) && uri.rawUserInfo == null &&
                roots.any { host == it || host.endsWith(".$it") }
        } catch (_: Exception) {
            false
        }
    }
}
