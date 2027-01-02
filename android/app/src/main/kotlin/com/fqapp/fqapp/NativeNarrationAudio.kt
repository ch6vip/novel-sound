package com.fqapp.fqapp

import android.content.Context
import android.os.Handler
import com.fqapp.fqapp.readaloud.TtsLoudnessAnalyzer
import java.io.File
import java.net.InetAddress
import java.net.Proxy
import java.util.UUID
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import okhttp3.Call
import okhttp3.Dns
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener

/** Audio producers belong to the service, not to a Flutter plugin. */
internal class NativeNarrationAudio(context: Context, private val handler: Handler,
    private var cacheBytes: Long = NativeNarrationOptions.DEFAULT_CACHE_BYTES,
    bookId: String = "", concurrency: Int = 2, manifest: JSONObject? = null,
    manifestProvider: (() -> JSONObject)? = null) : NativeNarrationQueue.Audio {
    private val application = context.applicationContext
    private val root = File(context.cacheDir, "native-narration/audio").apply { mkdirs() }
    private val scope = NativeNarrationCache.scope(bookId)
    private val leaseOwner = UUID.randomUUID().toString()
    private val dartCache = File(context.cacheDir, "fq-http-tts-cache-v1")
    private val cache = File(root, scope).apply {
        mkdirs()
        require(canonicalFile.parentFile == root.canonicalFile)
        listFiles()?.filter { it.name.endsWith(".part") && !it.name.startsWith("stream-") }?.forEach { it.delete() }
        NativeNarrationCache.cleanupOrphanStreams(root)
    }
    private val synth = TtsFileSynthesizer.android(context, handler, "native-narration/staging")
    private val scripts = NativeNarrationScripts(context.applicationContext, handler, manifest, manifestProvider)
    private val streams = mutableMapOf<String, NativeNarrationAudioInput>()
    private val synthesisTasks = ArrayDeque<() -> Unit>()
    private var synthesizing = false
    private val workers = java.util.concurrent.ThreadPoolExecutor(
        concurrency.coerceIn(1, 16), concurrency.coerceIn(1, 16), 30, TimeUnit.SECONDS,
        java.util.concurrent.LinkedBlockingQueue<Runnable>())
    private val jobs = mutableSetOf<NativeNarrationQueue.Cancel>()
    private var pins = emptySet<String>()
    private val speechMarks = mutableMapOf<String, IntArray>()
    private val speechWindows = mutableMapOf<String, NativeNarrationSpeechWindow>()
    private val loudness = mutableMapOf<String, Double>()
    @Volatile private var closed = false

    init {
        // A persisted per-book plan can predate the user's global capacity.
        cacheBytes = NativeNarrationCacheTasks.configuredCapacity(application, cacheBytes)
        NativeNarrationCache.configureShared(root, dartCache, cacheBytes)
    }

    override fun obtain(clip: NativeNarrationQueue.Clip, done: (File?, String?) -> Unit): NativeNarrationQueue.Cancel {
        require(clip.key.matches(Regex("[a-f0-9]{64}")))
        val destination = File(cache, clip.key)
        val recipe: JSONObject
        val system: Boolean
        try {
            recipe = JSONObject(clip.recipe)
            system = recipe.getString("kind") == "system"
        } catch (_: org.json.JSONException) {
            done(null, "原生音源计划无效")
            return NativeNarrationQueue.Cancel {}
        }
        check(!closed)
        streams[clip.key]?.let { input ->
            val reusable = input.reusableFile()
            if (reusable != null) {
                done(reusable, null)
                // A retained source is not a new synthesis waiter.
                return NativeNarrationQueue.Cancel {}
            }
            if (!input.completed) {
                // A missing/failed spool can still produce its validated final
                // file. Preserve that producer instead of synthesizing twice.
                return input.awaitComplete(done)
            }
            streams.remove(clip.key)
            closeStream(input.pcm)
        }
        val cancelled = AtomicBoolean(false)
        val id = UUID.randomUUID().toString()
        val call = java.util.concurrent.atomic.AtomicReference<Call?>()
        val socketCancel = java.util.concurrent.atomic.AtomicReference<(() -> Unit)?>()
        var staged: File? = null
        var streaming: NativeNarrationAudioInput? = null
        val marksVersion = java.util.concurrent.atomic.AtomicLong()
        fun updateSpeechMarks(timing: IntArray?) {
            val version = marksVersion.incrementAndGet()
            handler.post {
                if (version == marksVersion.get() && !cancelled.get() && !closed) {
                    if (timing == null) speechMarks.remove(clip.key) else speechMarks[clip.key] = timing
                    streaming?.timingAvailable(timing != null)
                }
            }
        }
        var pendingSynthesis: (() -> Unit)? = null
        var measuredSpeech: NativeNarrationSpeechWindow? = null
        var measuredLufs: Double? = null
        fun measure(file: File) {
            val analysis = TtsLoudnessAnalyzer.analyze(file) { cancelled.get() || closed || Thread.currentThread().isInterrupted }
            measuredSpeech = analysis?.speech
            measuredLufs = analysis?.lufs
        }
        fun keepAnalysis() {
            if (measuredSpeech == null) speechWindows.remove(clip.key) else speechWindows[clip.key] = measuredSpeech!!
            if (measuredLufs == null) loudness.remove(clip.key) else loudness[clip.key] = measuredLufs!!
        }
        lateinit var cancel: NativeNarrationQueue.Cancel
        cancel = NativeNarrationQueue.Cancel {
            if (cancelled.compareAndSet(false, true)) {
                call.get()?.cancel()
                socketCancel.get()?.invoke()
                pendingSynthesis?.let { synthesisTasks.remove(it) }
                pendingSynthesis = null
                synth.cancel(id)
                staged?.delete()
                staged?.let { NativeNarrationSpeechMarks.sidecar(it).delete() }
                streaming?.let { stream ->
                    if (streams[clip.key] === stream) streams.remove(clip.key)
                    stream.pcm.fail("系统语音流已取消")
                    completeStreaming(stream, null, "系统语音合成已取消")
                    closeStream(stream.pcm)
                }
                jobs.remove(cancel)
            }
        }
        jobs.add(cancel)
        fun finish(file: File?, message: String?) {
            jobs.remove(cancel)
            if (cancelled.get() || closed) { file?.delete(); file?.let { NativeNarrationSpeechMarks.sidecar(it).delete() }; return }
            if (file == null) {
                streaming?.let { stream ->
                    stream.pcm.fail(message ?: "系统语音合成失败")
                    completeStreaming(stream, null, message)
                }
                if (streaming?.published != true) done(null, message)
                return
            }
            if (file.length() <= 0 || file.length() > LIMIT || !file.renameTo(destination)) {
                file.delete(); NativeNarrationSpeechMarks.sidecar(file).delete()
                streaming?.let { stream ->
                    stream.pcm.fail("无法保存朗读音频")
                    completeStreaming(stream, null, "无法保存朗读音频")
                }
                if (streaming?.published != true) done(null, "无法保存朗读音频")
                return
            }
            NativeNarrationSpeechMarks.sidecar(destination).delete()
            NativeNarrationSpeechMarks.sidecar(file).renameTo(NativeNarrationSpeechMarks.sidecar(destination))
            keepAnalysis()
            destination.setLastModified(System.currentTimeMillis())
            streaming?.let { stream -> completeStreaming(stream, destination, null) }
            if (streaming?.published != true) done(destination, null)
            prune()
        }
        fun newStream(encoded: Boolean = false): NativeNarrationGrowingStream? {
            // Full-source balancing measures the complete clip before gain is
            // chosen. That setting intentionally retains its ordinary file path.
            if (recipe.optBoolean("balance")) return null
            var spool: File? = null
            return try {
                lateinit var value: NativeNarrationGrowingStream
                // Registration protects this WAV before any cache maintenance
                // or platform-thread publication can observe it.
                val file = NativeNarrationCache.createStream(root, scope)
                spool = file
                val first: () -> Unit = {
                    handler.post {
                        val stream = streaming
                        if (!cancelled.get() && !closed && stream != null && !stream.published &&
                            !value.failed && value.file.isFile) {
                            stream.published = true
                            done(value.file, null)
                        }
                    }
                }
                value = if (encoded) NativeNarrationEncodedStream(file, LIMIT, first)
                    else NativeNarrationPcmStream(file, LIMIT, first)
                val source = NativeNarrationAudioInput(clip.key, value, cancel)
                streaming = source
                // HTTP producers create their spool on a worker. Only the
                // platform thread owns the registry and the queue callbacks.
                handler.post {
                    if (cancelled.get() || closed) closeStream(value)
                    else {
                        speechMarks.remove(clip.key)
                        speechWindows.remove(clip.key)
                        loudness.remove(clip.key)
                        streams[clip.key] = source
                    }
                }
                value
            } catch (_: Exception) {
                spool?.let { it.delete(); NativeNarrationCache.releaseStream(it) }
                null
            }
        }
        try {
            if (system) {
                val spec = TtsFileSynthesizer.Spec(id, recipe.getString("text"),
                    recipe.optionalString("engine"), recipe.optionalString("voice"),
                    recipe.getDouble("rate").toFloat(), recipe.getDouble("pitch").toFloat())
                val ranges = NativeNarrationSystemRanges(spec.text)
                fun synthesize() {
                    val task: () -> Unit = task@{
                        pendingSynthesis = null
                        if (cancelled.get() || closed) { synthesizing = false; drainSynthesis(); return@task }
                        val pcm = newStream() as? NativeNarrationPcmStream
                        updateSpeechMarks(null)
                        val callback = object : TtsFileSynthesizer.Audio {
                            override fun begin(sampleRate: Int, encoding: Int, channels: Int) {
                                ranges.begin(sampleRate)
                                pcm?.begin(sampleRate, encoding, channels)
                            }
                            override fun available(bytes: ByteArray) { pcm?.offer(bytes) }
                            override fun range(start: Int, end: Int, frame: Int) {
                                ranges.accept(start, end, frame)
                                updateSpeechMarks(ranges.complete())
                            }
                        }
                        synth.synthesize(spec, callback) { file, failure ->
                            synthesizing = false
                            handler.post { drainSynthesis() }
                            if (file == null || cancelled.get() || closed) {
                                finish(file, failure?.message)
                            } else {
                                staged = file
                                workers.execute {
                                    val valid = validNarrationWav(file)
                                    if (valid) {
                                        measure(file)
                                        val marks = if (ranges.hasCompleteRanges()) ranges.complete(
                                            NativeNarrationWavProbe.duration(file) { cancelled.get() || closed }, measuredSpeech) else null
                                        NativeNarrationSpeechMarks.publish(file, marks)
                                        updateSpeechMarks(marks)
                                    }
                                    handler.post {
                                        staged = null
                                        if (valid) { pcm?.finish(); finish(file, null) }
                                        else {
                                            file.delete()
                                            finish(null, "系统语音音频不完整或无声")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    pendingSynthesis = task
                    synthesisTasks.addLast(task)
                    drainSynthesis()
                }
                if (!destination.isFile) synthesize()
                else workers.execute {
                    val valid = validNarrationWav(destination)
                    val marks = if (valid) NativeNarrationSpeechMarks.read(destination) else null
                    if (valid) measure(destination)
                    handler.post {
                        if (!cancelled.get() && !closed) {
                            if (valid && destination.isFile) {
                                jobs.remove(cancel)
                                if (marks == null) speechMarks.remove(clip.key) else speechMarks[clip.key] = marks
                                keepAnalysis()
                                destination.setLastModified(System.currentTimeMillis())
                                done(destination, null)
                            } else {
                                // Replace atomically on success. A decoder may still hold this path.
                                synthesize()
                            }
                        }
                    }
                }
            } else {
                workers.execute {
                    var file: File? = null
                    try {
                        if (destination.isFile && destination.length() > 0) {
                            val marks = NativeNarrationSpeechMarks.read(destination)
                            measure(destination)
                            handler.post {
                                jobs.remove(cancel)
                                if (!cancelled.get() && !closed) {
                                    if (marks == null) speechMarks.remove(clip.key) else speechMarks[clip.key] = marks
                                    keepAnalysis()
                                    destination.setLastModified(System.currentTimeMillis())
                                    done(destination, null)
                                }
                            }
                            return@execute
                        }
                        val request = scripts.resolve(recipe) { cancelled.get() || closed }
                        val configuration = (request.optJSONObject("stream") ?: request.optJSONObject("websocket"))?.optJSONObject("pcm")
                        val rate = configuration?.let { it.optInt("sampleRate", it.optInt("sample_rate")) } ?: 0
                        val channels = configuration?.optInt("channels", 1) ?: 1
                        val bits = configuration?.let { it.optInt("bitsPerSample", it.optInt("bits_per_sample", 16)) } ?: 0
                        val pcm = if (rate in 8_000..192_000 && channels in 1..2 && bits == 16)
                            (newStream() as? NativeNarrationPcmStream)?.also { it.begin(rate, 2, channels) }
                            else if (configuration == null) newStream(encoded = true) else null
                        val marks = NativeNarrationSpeechMarks(recipe.optString("text"), ::updateSpeechMarks)
                        val bytes = NativeNarrationHttp.fetch(request, marks, onAudio = pcm?.let { value -> { bytes -> value.offer(bytes) } }, streamReady = { pcm?.hasAudio == true }, trackCancel = { action ->
                            socketCancel.set(action)
                            if (cancelled.get()) action()
                        }, beforeRequest = {
                            (pcm as? NativeNarrationEncodedStream)?.resetUnpublished()
                            NativeNarrationRequestBudget.shared.await(recipe.optString("budgetSource"),
                                recipe.optInt("budgetCount"), recipe.optInt("budgetMilliseconds")) { cancelled.get() || closed }
                        }) { next ->
                            call.set(next)
                            if (cancelled.get()) next.cancel()
                        }
                        if (!cancelled.get()) {
                            file = File.createTempFile("$id-", ".part", cache)
                            file!!.writeBytes(bytes)
                            NativeNarrationSpeechMarks.publish(file!!, marks.complete())
                            measure(file!!)
                        }
                        val ready = file
                        updateSpeechMarks(marks.complete())
                        handler.post {
                            if (ready != null && !cancelled.get() && !closed) pcm?.finish()
                            finish(ready, "朗读请求已取消")
                        }
                    } catch (failure: Exception) {
                        file?.delete()
                        file?.let { NativeNarrationSpeechMarks.sidecar(it).delete() }
                        // Never expose a request URL, headers, book text or script.
                        val message = when (failure) {
                            is java.util.concurrent.TimeoutException ->
                                if (failure.message == "朗读脚本引擎启动超时") "朗读脚本引擎启动超时" else "朗读脚本处理超时"
                            is java.util.concurrent.ExecutionException -> when ((failure.cause as? java.util.concurrent.TimeoutException)?.message) {
                                "朗读脚本解释器启动超时" -> "朗读脚本解释器启动超时"
                                "朗读脚本执行超时" -> "朗读脚本执行超时"
                                else -> "朗读脚本执行失败，请检查音源配置"
                            }
                            is IllegalArgumentException, is org.json.JSONException, is NoSuchElementException ->
                                "朗读规则、授权或返回格式无效，请重新检查音源"
                            else -> "在线朗读失败，请检查服务或网络"
                        }
                        handler.post { finish(null, message) }
                    }
                }
            }
        } catch (_: Exception) { finish(null, "原生音源计划无效") }
        return cancel
    }

    override fun cached(clip: NativeNarrationQueue.Clip): Boolean {
        if (!clip.key.matches(Regex("[a-f0-9]{64}"))) return false
        val file = File(cache, clip.key)
        if (!file.isFile || file.length() <= 0) return false
        val kind = try { JSONObject(clip.recipe).getString("kind") } catch (_: org.json.JSONException) { return false }
        return kind != "system" || validNarrationWav(file)
    }
    override fun timing(clip: NativeNarrationQueue.Clip, text: String, durationMs: Long): NativeNarrationSpeechTiming? =
        NativeNarrationSpeechTiming.create(text, speechMarks[clip.key], durationMs, speechWindows[clip.key])
    fun sourceLufs(clip: NativeNarrationQueue.Clip?) = clip?.let { loudness[it.key] }
    override fun invalidate(key: String) { if (key.matches(Regex("[a-f0-9]{64}"))) {
        streams.remove(key)?.let { it.cancel.cancel(); closeStream(it.pcm) }
        val file = File(cache, key); file.delete(); NativeNarrationSpeechMarks.sidecar(file).delete(); speechMarks.remove(key); speechWindows.remove(key); loudness.remove(key)
    } }
    override fun retain(keys: Set<String>) {
        pins = keys
        streams.keys.filter { it !in keys }.forEach { key ->
            streams.remove(key)?.let { it.cancel.cancel(); closeStream(it.pcm) }
        }
        NativeNarrationCache.retain(root, leaseOwner, scope, keys)
        speechMarks.keys.retainAll(keys); speechWindows.keys.retainAll(keys); loudness.keys.retainAll(keys); prune()
    }
    fun updateBudget(bytes: Long) {
        cacheBytes = NativeNarrationCacheTasks.configuredCapacity(application, bytes)
        NativeNarrationCache.configureShared(root, dartCache, cacheBytes)
        prune()
    }
    fun updateConcurrency(value: Int) {
        val limit = value.coerceIn(1, 16)
        if (limit > workers.maximumPoolSize) workers.maximumPoolSize = limit
        workers.corePoolSize = limit
        workers.maximumPoolSize = limit
    }
    private fun prune() {
        // NativeCache includes protected stream-*.part WAV files in its total.
        NativeNarrationCache.prune(root, cacheBytes, externalRoot = dartCache).forEach { entry ->
            if (entry.substringBeforeLast('/', "") != scope) return@forEach
            val key = entry.substringAfterLast('/')
            speechMarks.remove(key); speechWindows.remove(key); loudness.remove(key)
        }
    }
    override fun close() {
        if (closed) return
        closed = true
        jobs.toList().forEach { it.cancel() }
        streams.values.toList().forEach { it.cancel.cancel(); closeStream(it.pcm) }
        streams.clear()
        synthesisTasks.clear()
        synth.close()
        scripts.close()
        workers.shutdownNow()
        pins = emptySet()
        NativeNarrationCache.retain(root, leaseOwner, scope, emptySet())
        prune()
    }
    fun streaming(file: File): NativeNarrationGrowingStream? = streams.values.firstOrNull { it.pcm.file == file }?.pcm
    override fun awaitComplete(file: File, done: (File?, String?) -> Unit): NativeNarrationQueue.Cancel {
        if (streams.values.none { it.pcm.file == file }) {
            done(file, null)
            return NativeNarrationQueue.Cancel {}
        }
        return awaitStreamingFile(file, done)
    }
    override fun awaitPageTiming(file: File, done: (File?, String?) -> Unit): NativeNarrationQueue.Cancel {
        val stream = streams.values.firstOrNull { it.pcm.file == file }
        return stream?.awaitPageTiming(done) ?: awaitComplete(file, done)
    }
    /** Decoder failures can retry the complete validated file once it is ready. */
    fun awaitStreamingFile(file: File, result: (File?, String?) -> Unit): NativeNarrationQueue.Cancel {
        val stream = streams.values.firstOrNull { it.pcm.file == file }
        if (stream != null) return stream.awaitComplete(result)
        result(null, "系统语音流已释放")
        return NativeNarrationQueue.Cancel {}
    }
    private fun completeStreaming(stream: NativeNarrationAudioInput, file: File?, error: String?) {
        if (stream.completed) return
        if (!stream.published) {
            if (streams[stream.key] === stream) streams.remove(stream.key)
            closeStream(stream.pcm)
        }
        stream.complete(file, error)
    }
    private fun closeStream(pcm: NativeNarrationGrowingStream) {
        try { pcm.close() } finally { NativeNarrationCache.releaseStream(pcm.file) }
    }
    private fun drainSynthesis() {
        if (closed || synthesizing || synthesisTasks.isEmpty()) return
        synthesizing = true
        synthesisTasks.removeFirst().invoke()
    }
    companion object { const val LIMIT = 20L * 1024 * 1024 }
}

internal fun JSONObject.optionalString(key: String): String? = if (isNull(key)) null else getString(key)

/** Same-origin audio hops; the validated DNS list is the one OkHttp connects to. */
internal object NativeNarrationHttp {
    fun allowed(address: InetAddress, local: Boolean): Boolean {
        val bytes = address.address.map { it.toInt() and 255 }
        val metadataV6 = bytes == listOf(0xfd, 0, 0x0e, 0xc2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0x54)
        val reserved = bytes.size == 4 && (bytes[0] == 0 || bytes[0] >= 224 ||
            bytes[0] == 192 && bytes[1] == 0 && bytes[2] in setOf(0, 2) ||
            bytes[0] == 198 && (bytes[1] in 18..19 || bytes[1] == 51 && bytes[2] == 100) ||
            bytes[0] == 203 && bytes[1] == 0 && bytes[2] == 113)
        if (address.hostAddress == "169.254.169.254" || address.hostAddress == "100.100.100.200" ||
            metadataV6 || reserved || address.isAnyLocalAddress || address.isMulticastAddress) return false
        val private = address.isLoopbackAddress || address.isSiteLocalAddress || address.isLinkLocalAddress ||
            (bytes.size == 16 && bytes[0] and 0xfe == 0xfc) ||
            (bytes.size == 4 && bytes[0] == 100 && bytes[1] in 64..127)
        return local || !private
    }

    fun fetch(recipe: JSONObject, marks: NativeNarrationSpeechMarks? = null,
        onAudio: ((ByteArray) -> Unit)? = null, trackCancel: ((() -> Unit) -> Unit)? = null,
        streamReady: (() -> Boolean)? = null,
        beforeRequest: () -> Unit = {}, track: (Call) -> Unit): ByteArray {
        var delivered = false
        val publish = onAudio?.let { target -> { bytes: ByteArray ->
            if (bytes.isNotEmpty()) {
                target(bytes)
                delivered = delivered || (streamReady?.invoke() ?: true)
            }
        } }
        val rawUrl = recipe.getString("url")
        val websocket = rawUrl.startsWith("ws://", true) || rawUrl.startsWith("wss://", true)
        val origin = rawUrl.replaceFirst(Regex("^ws:", RegexOption.IGNORE_CASE), "http:")
            .replaceFirst(Regex("^wss:", RegexOption.IGNORE_CASE), "https:").toHttpUrl()
        require(origin.username.isEmpty() && origin.password.isEmpty() && origin.fragment == null)
        val allowLocal = recipe.optBoolean("allowLocalTarget")
        val timeout = recipe.optLong("timeoutMs", 30_000).coerceIn(1000, 90_000)
        val client = OkHttpClient.Builder().proxy(Proxy.NO_PROXY)
            .followRedirects(false).followSslRedirects(false).retryOnConnectionFailure(false)
            .callTimeout(timeout, TimeUnit.MILLISECONDS)
            .dns(object : Dns {
                override fun lookup(host: String): List<InetAddress> {
                require(host.trimEnd('.').lowercase() !in setOf("metadata", "metadata.google.internal", "metadata.google"))
                return Dns.SYSTEM.lookup(host).also { addresses ->
                    require(addresses.isNotEmpty() && addresses.all { allowed(it, allowLocal) })
                }
                }
            }).build()
        fun exchange(url: HttpUrl, initial: Boolean): Pair<ByteArray, String> {
            beforeRequest()
            require(url.scheme == origin.scheme && url.host == origin.host && url.port == origin.port &&
                url.username.isEmpty() && url.password.isEmpty() && url.fragment == null)
            val builder = Request.Builder().url(url)
            if (initial) {
                val headers = recipe.getJSONObject("headers")
                headers.keys().forEach { builder.header(it, headers.getString(it)) }
                val raw = recipe.optionalString("body")?.let { java.util.Base64.getDecoder().decode(it) }
                val method = recipe.getString("method")
                val body = if (raw != null || method !in setOf("GET", "HEAD"))
                    (raw ?: ByteArray(0)).toRequestBody(headers.optString("content-type").toMediaTypeOrNull()) else null
                builder.method(method, body)
            }
            val call = client.newCall(builder.build()); track(call)
            val received = try { call.execute() } catch (error: java.io.IOException) {
                if (call.isCanceled()) throw java.util.concurrent.CancellationException()
                throw error
            }
            received.use { response ->
                require(response.isSuccessful)
                val body = response.body ?: error("empty")
                val mediaType = response.header("Content-Type", "").orEmpty().substringBefore(';').trim().lowercase()
                if (initial && (mediaType == "text/event-stream" || recipe.optJSONObject("stream") != null)) {
                    val config = recipe.optJSONObject("stream") ?: JSONObject()
                    val type = if (config.optJSONObject("pcm") != null) "audio/wav"
                        else recipe.optString("audioContentType", "application/octet-stream")
                    validateType(recipe, type)
                    val data = NativeNarrationStreams.sse(body.byteStream(), config, marks, publish)
                    return data to type
                }
                require(body.contentLength() <= NativeNarrationAudio.LIMIT)
                val publishRaw = mediaType.isEmpty() || mediaType.startsWith("audio/") || mediaType == "application/octet-stream"
                if (publishRaw) validateType(recipe, mediaType)
                val data = java.io.ByteArrayOutputStream()
                body.byteStream().use { stream ->
                    val buffer = ByteArray(8192)
                    while (true) {
                        val count = stream.read(buffer); if (count < 0) break
                        require(data.size().toLong() + count <= NativeNarrationAudio.LIMIT)
                        data.write(buffer, 0, count)
                        if (publishRaw) publish?.invoke(buffer.copyOf(count))
                    }
                }
                return data.toByteArray() to response.header("Content-Type", "").orEmpty().substringBefore(';').trim()
            }
        }
        try {
            if (websocket) {
                val builder = Request.Builder().url(origin)
                val headers = recipe.getJSONObject("headers")
                headers.keys().forEach { name ->
                    require(name.lowercase() !in setOf("host", "connection", "upgrade", "content-length", "transfer-encoding") &&
                        !name.startsWith("sec-websocket-", true))
                    builder.header(name, headers.getString(name))
                }
                val config = recipe.optJSONObject("websocket") ?: JSONObject()
                validateType(recipe, if (config.optJSONObject("pcm") != null) "audio/wav"
                    else recipe.optString("audioContentType", "application/octet-stream"))
                val aborted = AtomicBoolean(false)
                var attempt = 0
                val retry = recipe.optInt("retry", 0).coerceIn(0, 5)
                var data: ByteArray
                while (true) {
                    if (aborted.get()) throw java.util.concurrent.CancellationException()
                    try {
                        beforeRequest()
                        marks?.reset()
                        data = NativeNarrationStreams.websocket(client, builder.build(), config, marks, timeout, publish) { action ->
                            trackCancel?.invoke { aborted.set(true); action() }
                        }
                        break
                    } catch (error: java.io.IOException) {
                        if (aborted.get()) throw java.util.concurrent.CancellationException()
                        if (delivered || error is javax.net.ssl.SSLException || attempt >= retry || Thread.currentThread().isInterrupted) throw error
                        Thread.sleep(250L * (++attempt))
                    }
                }
                require(looksLikeAudio(data) || config.optJSONObject("pcm") != null || recipe.optString("audioContentType").startsWith("audio/"))
                validateType(recipe, if (config.optJSONObject("pcm") != null) "audio/wav" else recipe.optString("audioContentType", "application/octet-stream"))
                return data
            }
            var attempt = 0
            val retry = recipe.optInt("retry", 0).coerceIn(0, 5)
            var response: Pair<ByteArray, String>
            while (true) {
                try { marks?.reset(); response = exchange(origin, true); break }
                catch (error: java.io.IOException) {
                    if (delivered || error is javax.net.ssl.SSLException || attempt >= retry || Thread.currentThread().isInterrupted) throw error
                    Thread.sleep(250L * (++attempt))
                }
            }
            if (!response.second.startsWith("audio/") && !looksLikeAudio(response.first)) {
                require(response.first.size <= 1024 * 1024)
                val json = JSONTokener(response.first.toString(Charsets.UTF_8)).nextValue()
                marks?.accept(json)
                val extract = recipe.optString("audioExtract").takeIf { it.isNotBlank() }
                val extracted = extract?.let { NativeNarrationStreamProtocol.primitive(NativeNarrationStreamProtocol.atPath(json, it)) }
                val encoding = recipe.optString("audioEncoding").lowercase()
                val inline = if (extracted == null) inlineAudio(json) else if (encoding == "url") null else {
                    val data = if (encoding in setOf("", "base64")) java.util.Base64.getDecoder().decode(extracted.replace(Regex("\\s"), ""))
                        else if (encoding in setOf("text", "utf8", "utf-8")) extracted.toByteArray(Charsets.UTF_8) else error("audio encoding")
                    data to recipe.optString("audioContentType", "application/octet-stream")
                }
                if (inline != null) response = inline
                else {
                    val link = if (encoding == "url" && extracted != null) extracted else findUrl(json) ?: error("no audio")
                    response = exchange(origin.resolve(link) ?: error("url"), false)
                }
            }
            require(response.first.isNotEmpty() && (response.second.startsWith("audio/") || looksLikeAudio(response.first)))
            validateType(recipe, response.second)
            return response.first
        } finally { client.connectionPool.evictAll(); client.dispatcher.executorService.shutdown() }
    }

    private fun validateType(recipe: JSONObject, type: String) {
            recipe.optionalString("responseContentType")?.takeIf { it.isNotEmpty() }?.let { expected ->
                require(type.isEmpty() || expected.equals(type, true) ||
                    Regex(expected, RegexOption.IGNORE_CASE).containsMatchIn(type))
            }
    }

    internal fun looksLikeAudio(data: ByteArray): Boolean {
        fun at(index: Int, value: String) = data.size >= index + value.length &&
            data.copyOfRange(index, index + value.length).toString(Charsets.US_ASCII) == value
        return at(0, "ID3") || at(0, "RIFF") && at(8, "WAVE") || at(0, "OggS") ||
            at(0, "fLaC") || at(4, "ftyp") ||
            data.size > 1 && data[0].toInt() and 255 == 255 && data[1].toInt() and 0xe0 == 0xe0
    }
    private fun inlineAudio(value: Any?, depth: Int = 0): Pair<ByteArray, String>? {
        if (depth > 6) return null
        if (value is String) {
            val type = if (value.startsWith("data:audio/") && value.contains(";base64,")) value.substring(5).substringBefore(';') else "application/octet-stream"
            val raw = if (type.startsWith("audio/")) value.substringAfter(";base64,") else value
            val bytes = try { java.util.Base64.getDecoder().decode(raw.replace(Regex("\\s"), "")) } catch (_: Exception) { return null }
            return if (looksLikeAudio(bytes)) bytes to type else null
        }
        if (value is JSONArray) {
            if (value.length() > 0 && (0 until value.length()).all { value.opt(it) is Int && value.getInt(it) in 0..255 }) {
                val bytes = ByteArray(value.length()) { value.getInt(it).toByte() }
                if (looksLikeAudio(bytes)) return bytes to "application/octet-stream"
            }
            for (i in 0 until value.length()) inlineAudio(value.opt(i), depth + 1)?.let { return it }
        }
        if (value is JSONObject) for (key in value.keys()) inlineAudio(value.opt(key), depth + 1)?.let { return it }
        return null
    }
    private fun findUrl(value: Any?, depth: Int = 0): String? {
        if (depth > 6 || value !is JSONObject) return null
        for (key in listOf("audioUrl", "audio_url", "audioURL", "url", "src"))
            (value.opt(key) as? String)?.takeIf { it.isNotBlank() }?.let { return it.trim() }
        for (key in listOf("data", "result", "payload")) findUrl(value.opt(key), depth + 1)?.let { return it }
        return null
    }
}
