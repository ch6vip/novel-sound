package com.fqapp.fqapp

import java.io.ByteArrayInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Base64
import javax.net.ssl.SSLException
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.mockito.Mockito
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationStreamTest {
    private val audio = byteArrayOf(73, 68, 51, 4, 0, 0)
    @Test fun errorAndRejectedAudioEventsCannotPublishTheirSpeechMarks() {
        for (config in listOf(
            JSONObject(),
            JSONObject("""{"textRules":[{"matchPath":"code","notEquals":0,"errorPath":"message"}]}"""),
            JSONObject().put("maxAudioBytes", 1),
        )) {
            var published = 0
            val marks = NativeNarrationSpeechMarks("甲乙") { if (it != null) published++ }
            val protocol = NativeNarrationStreamProtocol(config, marks)
            val rejected = """{"audio":"AQI=","error":"rejected","code":1,"message":"rejected","chars":["甲","乙"],"charStartTimesMs":[100,900]}"""
            assertThrows(IllegalArgumentException::class.java) { protocol.text(rejected) }
            assertEquals(0, published)
            assertNull(marks.complete())
        }
    }
    @Test fun webSocketTlsFailuresKeepTheirTypeForTheNoRetryPolicy() {
        val socket = Mockito.mock(WebSocket::class.java)
        val failure = SSLException("TLS rejected")
        val client = Mockito.mock(OkHttpClient::class.java) { invocation ->
            if (invocation.method.name == "newWebSocket") {
                invocation.getArgument<WebSocketListener>(1).onFailure(socket, failure, null)
                socket
            } else {
                Mockito.RETURNS_DEFAULTS.answer(invocation)
            }
        }
        val actual = assertThrows(SSLException::class.java) {
            NativeNarrationStreams.websocket(client, Request.Builder().url("https://tts.example.org").build(), JSONObject(), null, 1000, trackCancel = null)
        }
        assertSame(failure, actual)
        Mockito.verify(socket).cancel()
    }
    @Test fun sseSupportsMultilineDataTimingFragmentsAndDone() {
        val marks = NativeNarrationSpeechMarks("甲乙")
        val data = ": heartbeat\r\n\r\n" + (0..1).joinToString("") { i ->
            "data: {\"audio\":\"${Base64.getEncoder().encodeToString(audio.copyOfRange(i * 3, (i + 1) * 3))}\",\n" +
                "data: \"words\":[{\"word\":\"${if (i == 0) "甲" else "乙"}\",\"start_ms\":${if (i == 0) 100 else 900}}]}\n\n"
        } + "data: [DONE]\n\n"
        assertArrayEquals(audio, NativeNarrationStreams.sse(ByteArrayInputStream(data.toByteArray()), JSONObject(), marks))
        assertArrayEquals(intArrayOf(100, 900), marks.complete())
    }
    @Test fun sseDeliversRawPcmBeforeReadingTheFinalEventAndCachesTheWholeWav() {
        val parts = mutableListOf<ByteArray>()
        val first = "data: {\"audio\":\"AQI=\"}\n\n".toByteArray()
        val last = "data: {\"audio\":\"AwQ=\"}\n\ndata: [DONE]\n\n".toByteArray()
        val input = object : ByteArrayInputStream(first + last) {
            override fun read(buffer: ByteArray, offset: Int, len: Int): Int {
                if (pos == first.size) assertArrayEquals(byteArrayOf(1, 2), parts.single())
                return super.read(buffer, offset, if (pos < first.size) minOf(len, first.size - pos) else len)
            }
        }
        val config = JSONObject("""{"pcm":{"sampleRate":16000}}""")
        val wav = NativeNarrationStreams.sse(input, config, null) { parts.add(it) }
        assertEquals(2, parts.size)
        assertArrayEquals(byteArrayOf(3, 4), parts.last())
        assertEquals("RIFF", String(wav, 0, 4, Charsets.US_ASCII))
        assertArrayEquals(byteArrayOf(1, 2, 3, 4), wav.copyOfRange(44, wav.size))
    }

    @Test fun mixedWebsocketFramesNeverExposeAnErrorEventOrOversizePayload() {
        val received = mutableListOf<ByteArray>()
        val protocol = NativeNarrationStreamProtocol(JSONObject().put("maxAudioBytes", 6)) { received.add(it) }
        protocol.binary(byteArrayOf(1, 2))
        protocol.text("""{"audio":"AwQ="}""")
        assertThrows(IllegalArgumentException::class.java) { protocol.binary(byteArrayOf(5, 6, 7)) }
        assertThrows(IllegalArgumentException::class.java) { protocol.text("""{"audio":"BQY=","error":"invalid"}""") }
        assertEquals(2, received.size)
        assertArrayEquals(byteArrayOf(1, 2), received[0])
        assertArrayEquals(byteArrayOf(3, 4), received[1])
    }

    @Test fun completionAndAudioLimitsAreEnforced() {
        val data = "data: {\"audio\":\"${Base64.getEncoder().encodeToString(audio)}\"}\n\n"
        assertThrows(IllegalArgumentException::class.java) {
            NativeNarrationStreams.sse(ByteArrayInputStream(data.toByteArray()), JSONObject().put("finishOnEof", false), null)
        }
        val protocol = NativeNarrationStreamProtocol(JSONObject().put("maxAudioBytes", 2))
        assertThrows(IllegalArgumentException::class.java) { protocol.binary(audio) }
    }
    @Test fun textRulesSupportPathsMessagesErrorsAndCompletion() {
        val config = JSONObject("""{"openMessages":[{"text":"甲"}],"textRules":[{"matchPath":"type","equals":"audio","audioPath":"$.chunks[0].data"},{"matchPath":"type","equals":"done","finish":true,"sendMessages":["ack"]},{"matchPath":"code","notEquals":0,"errorPath":"message"}]}""")
        val protocol = NativeNarrationStreamProtocol(config)
        assertEquals(listOf("{\"text\":\"甲\"}"), protocol.openMessages)
        protocol.text("""{"type":"audio","chunks":[{"data":"${Base64.getEncoder().encodeToString(audio)}"}]}""")
        assertEquals(listOf("ack"), protocol.text("""{"type":"done"}"""))
        assertTrue(protocol.finished)
        assertArrayEquals(audio, protocol.finishAudio())
        assertThrows(IllegalArgumentException::class.java) { protocol.text("""{"code":1,"message":"token=private"}""") }
        assertNull(NativeNarrationStreamProtocol.atPath(JSONObject("""{"a":[1]}"""), "$.a[0]junk"))
    }
    @Test fun pcmIsWrappedWithExactFrameLength() {
        val config = JSONObject("""{"pcm":{"sampleRate":16000}}""")
        val protocol = NativeNarrationStreamProtocol(config)
        protocol.binary(byteArrayOf(1, 0, 2, 0))
        val wav = protocol.finishAudio()
        assertEquals("RIFF", wav.copyOfRange(0, 4).toString(Charsets.US_ASCII))
        assertEquals(4, ByteBuffer.wrap(wav).order(ByteOrder.LITTLE_ENDIAN).getInt(40))
        val partial = NativeNarrationStreamProtocol(config)
        partial.binary(byteArrayOf(1))
        assertThrows(IllegalArgumentException::class.java) { partial.finishAudio() }
    }
}
