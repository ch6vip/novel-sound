package com.fqapp.fqapp

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.util.Base64
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*

/** Deliberately withhold the last event until the first PCM is readable. */
internal fun verifyScriptStreaming(dynamic: Boolean = false) {
    val instrumentation = InstrumentationRegistry.getInstrumentation()
    val context = instrumentation.targetContext
    fun <T> main(block: () -> T): T {
        val task = FutureTask(block)
        instrumentation.runOnMainSync(task)
        return task.get(10, TimeUnit.SECONDS)
    }
    val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
    val storageKey = NativeNarrationScriptGrant.RULES
    assertFalse("Use an isolated test installation without saved speech rules", prefs.contains(storageKey))
    val id = "test_" + UUID.randomUUID()
    val socket = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))
    val tail = CountDownLatch(1)
    val server = FutureTask {
        if (dynamic) socket.accept().use { client ->
            val input = client.getInputStream().bufferedReader()
            check(input.readLine() == "GET /voices HTTP/1.1")
            while (!input.readLine().isNullOrEmpty()) { /* headers */ }
            val body = """[{"id":"plain","name":"Plain"},{"id":"spoken","name":"Spoken"}]"""
            client.getOutputStream().write(("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n" +
                "Content-Length: ${body.length}\r\nConnection: close\r\n\r\n$body").toByteArray())
        }
        socket.accept().use { client ->
            val reader = client.getInputStream().bufferedReader()
            val path = reader.readLine()
            while (!reader.readLine().isNullOrEmpty()) { /* headers */ }
            val output = client.getOutputStream()
            output.write("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n".toByteArray())
            val pcm = Base64.getEncoder().encodeToString(ByteArray(32000) { 4 })
            output.write("data: {\"audio\":\"$pcm\"}\n\n".toByteArray())
            output.flush()
            check(tail.await(14, TimeUnit.SECONDS))
            output.write("data: {\"audio\":\"$pcm\"}\n\ndata: [DONE]\n\n".toByteArray())
            output.flush()
            path
        }
    }
    val rule = JSONObject().put("id", id).put("name", "fixture").put("allowLocalTarget", true)
        .put("url", "http://127.0.0.1:" + socket.localPort + "/")
        .put("script", """
            function options(){return [{key:'voice',defaultValue:'plain'}]}
            function synthesize(text,voice,params,opts) {
              return {url:'/voice/'+opts.voice+'/'+text+'/'+params.speed,
                      stream:{pcm:{sampleRate:16000,channels:1,bitsPerSample:16}}};
            }
        """.trimIndent())
    if (dynamic) rule.put("script", """
        function voices(){return JSON.parse(java.ajax('/voices'))}
        function synthesize(text,voice,params) {
          return {url:'/voice/'+voice.id+'/'+text+'/'+params.speed,
                  stream:{pcm:{sampleRate:16000,channels:1,bitsPerSample:16}}};
        }
    """.trimIndent())
    val approved = JSONObject(rule.toString()).put("_localScriptConsent", true)
    val manifest = JSONObject().put("httpSources", JSONObject().put(id, rule))
        .put("scriptSettings", JSONObject().put(id, JSONObject("""{"options":{"voice":"spoken"}}""")))
    val clip = NativeNarrationQueue.Clip(java.security.MessageDigest.getInstance("SHA-256")
        .digest(id.toByteArray()).joinToString("") { "%02x".format(it) }, 0, 4, JSONObject()
        .put("kind", "http").put("text", "book").put("scriptSource", id)
        .apply { if (dynamic) put("tone", "spoken") }
        .put("expression", JSONObject()).put("scriptRate", 1.2).toString())
    val audio = main { NativeNarrationAudio(context, Handler(Looper.getMainLooper()), bookId = id, manifest = manifest) }
    val first = CompletableFuture<File>()
    val complete = CompletableFuture<File>()
    val grant = JSONArray().put(approved).toString()
    try {
        check(prefs.edit().putString(storageKey, grant).commit())
        Thread(server, "native-script-fixture").apply { isDaemon = true; start() }
        main {
            audio.retain(setOf(clip.key))
            audio.obtain(clip) { file, failure ->
                if (file == null) first.completeExceptionally(IllegalStateException(failure))
                else first.complete(file)
            }
        }
        val file = first.get(40, TimeUnit.SECONDS)
        assertTrue("PCM must be readable before SSE completion", file.length() >= 32044)
        main {
            assertNotNull(audio.streaming(file))
            assertFalse(audio.cached(clip))
            audio.awaitStreamingFile(file) { cached, failure ->
                if (cached == null) complete.completeExceptionally(IllegalStateException(failure))
                else complete.complete(cached)
            }
        }
        tail.countDown()
        assertEquals("GET /voice/spoken/book/60 HTTP/1.1", server.get(5, TimeUnit.SECONDS))
        assertEquals(64044L, complete.get(10, TimeUnit.SECONDS).length())
        main { assertTrue(audio.cached(clip)) }
    } finally {
        tail.countDown()
        socket.close()
        main { audio.close() }
        if (prefs.getString(storageKey, null) == grant) prefs.edit().remove(storageKey).commit()
        NativeNarrationCache.clearBook(File(context.cacheDir, "native-narration/audio"), NativeNarrationCache.scope(id))
    }
}
