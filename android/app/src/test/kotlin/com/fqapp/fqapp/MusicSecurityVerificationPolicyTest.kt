package com.fqapp.fqapp

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MusicSecurityVerificationPolicyTest {
    @Test
    fun permitsOnlyOfficialHttpsDestinationsWithTheDefaultPort() {
        for (url in listOf(
            "https://qq.com/", "https://ssl.captcha.qq.com/verify?session=opaque",
            "https://y.qq.com:443/verify", "https://tencentmusic.com/verify",
            "https://auth.tencentmusic.com/verify",
        )) {
            assertTrue(url, MusicSecurityVerificationPolicy.allowsNavigation(url))
        }
        for (url in listOf(
            "", "http://qq.com/", "https://qq.com:444/", "https://qq.com.evil.test/",
            "https://qq.com@evil.test/", "https://user@qq.com/", "https://evilqq.com/",
            "https://qq.com./", "https://qq.com\\@evil.test/", "https://qq.com/ verify",
            "https://qq.com/\nverify", "https://qq.com/\u0000verify", "https://127.0.0.1/",
            "file:///data/user/secret", "content://private/files", "javascript:alert(1)",
            "intent://verify/#Intent;scheme=qq;end", "data:text/html,hello",
            "https://qq.com/${"a".repeat(8192)}",
        )) {
            assertFalse(url, MusicSecurityVerificationPolicy.allowsNavigation(url))
            assertFalse(url, MusicSecurityVerificationPolicy.allowsResource(url))
        }
    }

    @Test
    fun officialCaptchaCdnAssetsNeverBecomeTopLevelDestinations() {
        for (url in listOf("https://captcha.gtimg.com/puzzle.png", "https://turing.captcha.qcloud.com/TCaptcha.js")) {
            assertTrue(MusicSecurityVerificationPolicy.allowsResource(url))
            assertFalse(MusicSecurityVerificationPolicy.allowsNavigation(url))
        }
        assertFalse(MusicSecurityVerificationPolicy.allowsResource("https://qcloud.com.evil.test/puzzle.png"))
        assertFalse(MusicSecurityVerificationPolicy.allowsResource("https://untrusted.test/puzzle.png"))
        assertFalse(MusicSecurityVerificationPolicy.allowsResource("http://captcha.gtimg.com/puzzle.png"))
    }
}
