package com.fqapp.fqapp

import com.fqapp.fqapp.readaloud.ReadAloudEffectDexInspector
import com.fqapp.fqapp.readaloud.ReadAloudEffectSecurity
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.File
import java.nio.file.Files

/** Data inspection only. No test loads or executes a third-party class. */
class ReadAloudEffectSecurityTest {
    private val root = Files.createTempDirectory("read-aloud-effect-security-").toFile()
    private val digest = "a".repeat(64)
    private val installed = File(root, "read-aloud-effects/theme-${digest.take(16)}/package.zip")

    @After fun clean() { root.deleteRecursively() }

    private fun rejects(action: () -> Unit) {
        var rejected = false
        try { action() } catch (_: IllegalArgumentException) { rejected = true }
        assertTrue("Input must be rejected", rejected)
    }

    @Test fun onlyThePrivateInstalledPackageLocationIsAccepted() {
        assertEquals(installed.canonicalFile, ReadAloudEffectSecurity.archive(root, installed.path, digest))
        rejects { ReadAloudEffectSecurity.archive(root, File(root, "package.zip").path, digest) }
        rejects { ReadAloudEffectSecurity.archive(root, File(root.parentFile, "outside/package.zip").path, digest) }
        rejects { ReadAloudEffectSecurity.archive(root, File(root, "read-aloud-effects-other/theme-${digest.take(16)}/package.zip").path, digest) }
        rejects { ReadAloudEffectSecurity.archive(root, File(installed.parentFile, "other.zip").path, digest) }
        rejects { ReadAloudEffectSecurity.archive(root, installed.path, "b".repeat(64)) }
    }

    @Test fun canonicalTraversalCannotReachAnotherPrivateDirectory() {
        rejects { ReadAloudEffectSecurity.archive(root, File(root, "read-aloud-effects/../../private/package.zip").path, digest) }
        rejects { ReadAloudEffectSecurity.archive(root, "relative/package.zip", digest) }
    }

    @Test fun approvalIsBoundToBothTheCanonicalPathAndTheEntireDigest() {
        val first = ReadAloudEffectSecurity.approvalKey(installed, digest)
        val second = ReadAloudEffectSecurity.approvalKey(File(root, "another/package.zip"), digest)
        assertFalse(first == second)
        assertFalse(first == ReadAloudEffectSecurity.approvalKey(installed, "b".repeat(64)))
        assertEquals(64, first.length)
        assertFalse(first.contains(root.path))
    }

    @Test fun digestAndEntryClassHaveBoundedFixedSyntax() {
        ReadAloudEffectSecurity.requireDigest(digest)
        ReadAloudEffectSecurity.requireEntryClass("org.example.effect.Plugin")
        rejects { ReadAloudEffectSecurity.requireDigest("A".repeat(64)) }
        rejects { ReadAloudEffectSecurity.requireDigest("a".repeat(63)) }
        rejects { ReadAloudEffectSecurity.requireEntryClass("org.example.Plugin()") }
        rejects { ReadAloudEffectSecurity.requireEntryClass("io.legado.effect.api.Plugin") }
        rejects { ReadAloudEffectSecurity.requireEntryClass("com.fqapp.internal.Plugin") }
    }

    @Test fun onlyBoundedStringParametersCrossTheRendererBoundary() {
        assertEquals(mapOf("intensity" to "45"), ReadAloudEffectSecurity.values(mapOf("intensity" to "45")))
        rejects { ReadAloudEffectSecurity.values(mapOf("bad/key" to "1")) }
        rejects { ReadAloudEffectSecurity.values(mapOf("amount" to 12)) }
        rejects { ReadAloudEffectSecurity.values(mapOf("amount" to "a".repeat(257))) }
        rejects { ReadAloudEffectSecurity.values((1..33).associate { "key$it" to "1" }) }
    }

    @Test fun transportDigestCoversTheSameBytesThatAreCopied() {
        val content = "immutable effect archive".toByteArray()
        val received = mutableListOf<Byte>()
        val (actual, bytes) = ReadAloudEffectSecurity.digest(ByteArrayInputStream(content)) { data, length ->
            received.addAll(data.take(length))
        }
        assertEquals(ReadAloudEffectSecurity.sha256(content), actual)
        assertEquals(content.size, bytes)
        assertEquals(content.toList(), received)
        rejects { ReadAloudEffectSecurity.digest(ByteArrayInputStream(byteArrayOf())) }
    }

    @Test fun malformedAndNonContiguousDexContainersAreRejectedWithoutLoadingClasses() {
        val entry = "org.example.effect.Plugin"
        val api = "Lio/legado/effect/api/EffectThemePlugin;"
        val namespace = "Lio/legado/effect/api/"
        rejects { ReadAloudEffectDexInspector.validate(emptyMap(), entry, api, namespace) }
        rejects { ReadAloudEffectDexInspector.validate(mapOf("classes2.dex" to ByteArray(112)), entry, api, namespace) }
        rejects { ReadAloudEffectDexInspector.validate(mapOf("classes.dex" to ByteArray(112)), entry, api, namespace) }
    }
}
