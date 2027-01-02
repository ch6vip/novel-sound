package com.fqapp.fqapp

import com.sun.net.httpserver.HttpServer
import java.net.InetSocketAddress
import java.net.InetAddress
import java.util.Base64
import java.io.File
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicInteger
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationHttpTest {
    @Test fun rawAudioPublishesAfterMimeValidationAndJsonEnvelopesStayOutOfTheSpool() = serve { server, url ->
        val published = mutableListOf<Byte>()
        server.createContext("/json") { exchange ->
            val data = """{"data":{"audioUrl":"/audio"}}""".toByteArray()
            exchange.responseHeaders.add("Content-Type", "application/json")
            exchange.sendResponseHeaders(200, data.size.toLong())
            exchange.responseBody.use { it.write(data) }
        }
        server.createContext("/audio") { exchange ->
            exchange.responseHeaders.add("Content-Type", "audio/mpeg")
            exchange.sendResponseHeaders(200, audio.size.toLong())
            exchange.responseBody.use { it.write(audio) }
        }
        assertArrayEquals(audio, NativeNarrationHttp.fetch(recipe("$url/json"),
            onAudio = { published.addAll(it.toList()) }) {})
        assertArrayEquals(audio, published.toByteArray())
        published.clear()
        assertThrows(IllegalArgumentException::class.java) {
            NativeNarrationHttp.fetch(recipe("$url/audio").put("responseContentType", "audio/wav"),
                onAudio = { published.addAll(it.toList()) }) {}
        }
        assertTrue("wrong MIME must not publish even a header", published.isEmpty())
    }

    @Test fun anUnpublishedPartialHeaderCanRetryAndResetsTheGrowthProbe() = serve { server, url ->
        val count = AtomicInteger()
        val frame = byteArrayOf(0xff.toByte(), 0xfb.toByte(), 0x54, 0) + ByteArray(188)
        val data = frame + frame + frame
        server.createContext("/retry") { exchange ->
            exchange.responseHeaders.add("Content-Type", "audio/mpeg")
            exchange.sendResponseHeaders(200, data.size.toLong())
            if (count.incrementAndGet() == 1) {
                exchange.responseBody.write(data, 0, 1)
                exchange.close()
            } else exchange.responseBody.use { it.write(data) }
        }
        val root = Files.createTempDirectory("compressed-http-retry-").toFile()
        val stream = NativeNarrationEncodedStream(File(root, "audio.part"))
        try {
            assertArrayEquals(data, NativeNarrationHttp.fetch(recipe("$url/retry").put("retry", 1),
                onAudio = { stream.offer(it) }, streamReady = { stream.hasAudio },
                beforeRequest = { stream.resetUnpublished() }) {})
            assertEquals(2, count.get())
            stream.finish(); assertTrue(stream.hasAudio); assertFalse(stream.failed)
            assertEquals(data.size.toLong(), stream.byteCount)
        } finally { stream.close(); root.deleteRecursively() }
    }

    private val audio = byteArrayOf(73, 68, 51, 4)
    private fun serve(block: (HttpServer, String) -> Unit) {
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.start()
        try { block(server, "http://127.0.0.1:${server.address.port}") } finally { server.stop(0) }
    }
    private fun recipe(url: String) = JSONObject().put("url", url).put("method", "POST")
        .put("headers", JSONObject().put("content-type", "application/json; charset=gbk"))
        .put("allowLocalTarget", true).put("timeoutMs", 1000).put("retry", 0)
    @Test fun usesPreparedBytesWithoutReencoding() = serve { server, url ->
        val expected = byteArrayOf(0xd6.toByte(), 0xd0.toByte(), 0xce.toByte(), 0xc4.toByte())
        var received = byteArrayOf()
        var contentType: String? = null
        server.createContext("/tts") { exchange ->
            received = exchange.requestBody.readBytes()
            contentType = exchange.requestHeaders.getFirst("Content-Type")
            exchange.responseHeaders.add("Content-Type", "audio/mpeg")
            exchange.sendResponseHeaders(200, audio.size.toLong())
            exchange.responseBody.use { it.write(audio) }
        }
        val data = recipe("$url/tts").put("body", Base64.getEncoder().encodeToString(expected))
            .put("responseContentType", "audio/(mpeg|wav)")
        assertArrayEquals(audio, NativeNarrationHttp.fetch(data) {})
        assertArrayEquals(expected, received)
        assertEquals("application/json; charset=gbk", contentType)
    }
    @Test fun followsSameOriginJsonAudioUsingFreshGetHeaders() = serve { server, url ->
        var authorization: String? = "unexpected"
        server.createContext("/tts") { exchange ->
            val data = """{"data":{"audioUrl":"/audio"}}""".toByteArray()
            exchange.responseHeaders.add("Content-Type", "application/json")
            exchange.sendResponseHeaders(200, data.size.toLong())
            exchange.responseBody.use { it.write(data) }
        }
        server.createContext("/audio") { exchange ->
            authorization = exchange.requestHeaders.getFirst("Authorization")
            exchange.responseHeaders.add("Content-Type", "audio/mpeg")
            exchange.sendResponseHeaders(200, audio.size.toLong())
            exchange.responseBody.use { it.write(audio) }
        }
        val data = recipe("$url/tts")
        data.getJSONObject("headers").put("Authorization", "test-token")
        assertArrayEquals(audio, NativeNarrationHttp.fetch(data) {})
        assertNull(authorization)
    }
    @Test fun decodesInlineAudioAndChecksResponseMime() = serve { server, url ->
        server.createContext("/tts") { exchange ->
            val data = JSONObject().put("audio", "data:audio/mpeg;base64,${Base64.getEncoder().encodeToString(audio)}").toString().toByteArray()
            exchange.responseHeaders.add("Content-Type", "application/json")
            exchange.sendResponseHeaders(200, data.size.toLong())
            exchange.responseBody.use { it.write(data) }
        }
        assertArrayEquals(audio, NativeNarrationHttp.fetch(recipe("$url/tts")) {})
        assertThrows(IllegalArgumentException::class.java) {
            NativeNarrationHttp.fetch(recipe("$url/tts").put("responseContentType", "audio/wav")) {}
        }
    }
    @Test fun localPermissionDoesNotIncludeReservedOrMetadataAddresses() {
        assertFalse(NativeNarrationHttp.allowed(InetAddress.getByName("127.0.0.1"), false))
        assertTrue(NativeNarrationHttp.allowed(InetAddress.getByName("127.0.0.1"), true))
        assertFalse(NativeNarrationHttp.allowed(InetAddress.getByName("169.254.169.254"), true))
        assertFalse(NativeNarrationHttp.allowed(InetAddress.getByName("fd00:ec2::254"), true))
        assertFalse(NativeNarrationHttp.allowed(InetAddress.getByName("192.0.2.1"), true))
    }
    @Test fun jsonTimingAndExplicitAudioExtractionUseTheActualSynthesisText() = serve { server, url ->
        server.createContext("/marked") { exchange ->
            val data = JSONObject().put("payload", JSONObject().put("encoded", Base64.getEncoder().encodeToString(audio)))
                .put("words", org.json.JSONArray("""[{"word":"甲乙","start_ms":100,"end_ms":1700}]"""))
                .toString().toByteArray()
            exchange.responseHeaders.add("Content-Type", "application/json")
            exchange.sendResponseHeaders(200, data.size.toLong())
            exchange.responseBody.use { it.write(data) }
        }
        val marks = NativeNarrationSpeechMarks("甲乙")
        assertArrayEquals(audio, NativeNarrationHttp.fetch(recipe("$url/marked")
            .put("audioExtract", "$.payload.encoded").put("audioContentType", "audio/mpeg"), marks) {})
        assertArrayEquals(intArrayOf(100, 900), marks.complete())
    }
    @Test fun sseIsCollectedThroughTheValidatedHttpConnection() = serve { server, url ->
        server.createContext("/sse") { exchange ->
            val data = ("data: {\"audio\":\"${Base64.getEncoder().encodeToString(audio)}\"}\n\n" +
                "data: [DONE]\n\n").toByteArray()
            exchange.responseHeaders.add("Content-Type", "text/event-stream")
            exchange.sendResponseHeaders(200, data.size.toLong())
            exchange.responseBody.use { it.write(data) }
        }
        assertArrayEquals(audio, NativeNarrationHttp.fetch(recipe("$url/sse")) {})
    }
}
