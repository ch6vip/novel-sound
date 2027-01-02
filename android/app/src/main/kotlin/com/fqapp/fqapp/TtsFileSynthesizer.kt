package com.fqapp.fqapp

import android.content.Context
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import java.io.File
import java.util.Locale

/**
 * Silent synthesis owns a separate TTS instance. It never requests audio focus
 * and cannot stop Media3 or the direct-speech/preview engine.
 * All transitions run on the platform thread; callbacks are identity checked.
 */
internal class TtsFileSynthesizer(
    private val directory: File,
    private val factory: (String?, (Boolean) -> Unit) -> Engine,
    private val dispatch: (() -> Unit) -> Unit,
    private val deadline: (() -> Unit) -> (() -> Unit),
    private val maxInputLength: Int = 4000,
) {
    // Keep vendor error numbers but never forward input text or exception messages.
    data class Failure(val kind: String, val message: String, val nativeCode: Int? = null)
    interface Engine {
        fun synthesize(spec: Spec, file: File, complete: (Failure?) -> Unit): Failure?
        fun synthesizeStreaming(spec: Spec, file: File, audio: Audio?, complete: (Failure?) -> Unit): Failure? =
            synthesize(spec, file, complete)
        fun close(failedFile: File? = null)
    }
    /** These callbacks run on vendor threads. Implementations must be thread-safe
     * and must not retain the vendor's reusable byte array. File output remains
     * authoritative when an engine omits audio callbacks. */
    interface Audio {
        fun begin(sampleRate: Int, encoding: Int, channels: Int)
        fun available(bytes: ByteArray)
        fun range(start: Int, end: Int, frame: Int) {}
    }
    data class Spec(
        val id: String, val text: String, val engine: String?,
        val voice: String?, val rate: Float, val pitch: Float,
    )
    private class Job(val spec: Spec, val file: File, val audio: Audio?, val result: (File?, Failure?) -> Unit) {
        var failed = false
        val acceptingAudio = java.util.concurrent.atomic.AtomicBoolean(true)
        var cancelDeadline: (() -> Unit)? = null
    }
    private var active: Job? = null
    private var engine: Engine? = null
    private var engineName: String? = null
    private var ready = false

    fun synthesize(spec: Spec, result: (File?, Failure?) -> Unit) = synthesize(spec, null, result)

    fun synthesize(spec: Spec, audio: Audio?, result: (File?, Failure?) -> Unit) {
        if (active != null) {
            result(null, Failure("busy", "系统语音合成忙碌")); return
        }
        if (spec.id.isBlank() || spec.text.isBlank() || spec.text.length > maxInputLength ||
            !spec.rate.isFinite() || !spec.pitch.isFinite() ||
            spec.rate !in 0.5f..5f || spec.pitch !in 0.5f..2f) {
            result(null, Failure("invalid", "无效的系统语音参数")); return
        }
        val file = try {
            directory.mkdirs()
            File.createTempFile("speech-", ".wav", directory)
        } catch (_: Exception) {
            result(null, Failure("storage", "系统语音临时文件创建失败"))
            return
        }
        val job = Job(spec, file, audio, result)
        active = job
        job.cancelDeadline = deadline {
            if (active === job) finish(job, Failure("timeout", "系统语音合成超时"))
        }
        try {
            if (ready && engineName == spec.engine) {
                start(job)
            } else {
                engine?.close()
                engine = null
                ready = false
                engineName = spec.engine
                engine = factory(spec.engine) { ok ->
                    dispatch {
                        if (active === job) {
                            if (ok) { ready = true; start(job) }
                            else finish(job, Failure("initialization", "系统语音引擎初始化失败"))
                        }
                    }
                }
            }
        } catch (_: Exception) {
            finish(job, Failure("initialization", "系统语音引擎不可用"))
        }
    }

    private fun start(job: Job) {
        if (active !== job) return
        try {
            val current = engine ?: return finish(job, Failure("initialization", "系统语音引擎未就绪"))
            val audio = job.audio?.let { target -> object : Audio {
                override fun begin(sampleRate: Int, encoding: Int, channels: Int) {
                    if (job.acceptingAudio.get()) target.begin(sampleRate, encoding, channels)
                }
                override fun available(bytes: ByteArray) {
                    if (job.acceptingAudio.get()) target.available(bytes)
                }
                override fun range(start: Int, end: Int, frame: Int) {
                    if (job.acceptingAudio.get()) target.range(start, end, frame)
                }
            } }
            val rejection = current.synthesizeStreaming(job.spec, job.file, audio) { failure ->
                dispatch {
                    if (active !== job) {
                        // A cancelled engine may complete after shutdown.
                        if (job.failed) job.file.delete()
                    } else if (failure != null) {
                        finish(job, failure)
                    } else if (job.file.length() <= 44) {
                        finish(job, Failure("empty", "系统语音没有输出音频"))
                    } else {
                        finish(job, null)
                    }
                }
            }
            if (rejection != null) finish(job, rejection)
        } catch (_: Exception) {
            finish(job, Failure("synthesis", "系统语音合成失败"))
        }
    }

    private fun finish(job: Job, error: Failure?) {
        if (active !== job) return
        active = null
        job.acceptingAudio.set(false)
        job.cancelDeadline?.invoke()
        if (error != null) {
            job.failed = true
            ready = false
            try { engine?.close(job.file) } catch (_: Exception) {}
            engine = null
            job.file.delete()
        }
        job.result(if (error == null) job.file else null, error)
    }

    fun cancel(id: String) {
        active?.takeIf { it.spec.id == id }?.let { finish(it, Failure("cancelled", "系统语音合成已取消")) }
    }

    fun close() {
        active?.let { finish(it, Failure("cancelled", "系统语音合成已关闭")) }
        try { engine?.close() } catch (_: Exception) {}
        engine = null
        ready = false
    }

    // Keep vendor Binder calls off the platform thread. The platform thread
    // owns Job transitions and the deadline, even if stop/shutdown hangs.
    // A single worker orders shutdown before the next bind. Cancelling removes
    // queued calls so a wedged vendor cannot retain a backlog of book text.
    internal class AsyncEngine(
        private val post: (() -> Unit) -> Unit,
        private val clear: () -> Unit,
        initialized: (Boolean) -> Unit,
        create: ((Boolean) -> Unit) -> Engine,
    ) : Engine {
        @Volatile private var closed = false
        private var delegate: Engine? = null // only touched on the worker

        init {
            post {
                if (!closed) {
                    try {
                        delegate = create(initialized)
                    } catch (_: Exception) {
                        initialized(false)
                    }
                }
            }
        }

        override fun synthesize(spec: Spec, file: File, complete: (Failure?) -> Unit): Failure? {
            return synthesizeStreaming(spec, file, null, complete)
        }

        override fun synthesizeStreaming(spec: Spec, file: File, audio: Audio?, complete: (Failure?) -> Unit): Failure? {
            post {
                if (!closed) {
                    val failure = try {
                        checkNotNull(delegate).synthesizeStreaming(spec, file, audio, complete)
                    } catch (_: Exception) {
                        Failure("synthesis", "系统语音合成失败")
                    }
                    if (failure != null) complete(failure)
                }
            }
            return null
        }

        override fun close(failedFile: File?) {
            if (closed) return
            closed = true
            clear()
            post {
                // A Binder call in flight during cancellation can recreate
                // the failed file after the platform thread unlinks it.
                failedFile?.delete()
                val old = delegate
                delegate = null
                runCatching { old?.close() }
            }
        }
    }

    companion object {
        private val binder by lazy {
            Handler(HandlerThread("system-tts-file").apply { start() }.looper)
        }

        fun android(context: Context, handler: Handler, staging: String = "system-tts-staging"): TtsFileSynthesizer =
            TtsFileSynthesizer(
                File(context.cacheDir, staging).apply {
                    // Only on worker creation: discard files orphaned by process death.
                    mkdirs()
                    listFiles()?.forEach { it.delete() }
                },
                { name, initialized ->
                    val owner = Any()
                    AsyncEngine(
                        { call -> binder.postAtTime({ call() }, owner, SystemClock.uptimeMillis()) },
                        { binder.removeCallbacksAndMessages(owner) },
                        initialized,
                    ) { ready -> AndroidEngine(context.applicationContext, name, ready) }
                },
                { task -> handler.post { task() }; Unit },
                { task ->
                    val runnable = Runnable { task() }
                    handler.postDelayed(runnable, 30_000)
                    val cancel: () -> Unit = { handler.removeCallbacks(runnable) }
                    cancel
                },
                maxInputLength = TextToSpeech.getMaxSpeechInputLength(),
            )
    }

    private class AndroidEngine(
        context: Context, name: String?, initialized: (Boolean) -> Unit,
    ) : Engine {
        private val tts = TextToSpeech(context, { initialized(it == TextToSpeech.SUCCESS) }, name)
        override fun synthesize(spec: Spec, file: File, complete: (Failure?) -> Unit): Failure? {
            return synthesizeStreaming(spec, file, null, complete)
        }
        override fun synthesizeStreaming(spec: Spec, file: File, audio: Audio?, complete: (Failure?) -> Unit): Failure? {
            // Explicit engines must not silently fall back to a different one.
            if (spec.engine != null && tts.engines.none { it.name == spec.engine }) {
                return Failure("engine", "指定的语音引擎不可用")
            }
            if (!selectSystemTtsVoice(
                spec.voice,
                chinese = { tts.setLanguage(Locale.SIMPLIFIED_CHINESE) >= TextToSpeech.LANG_AVAILABLE },
                named = { name ->
                    val voice = tts.voices?.firstOrNull { it.name == name }
                    voice != null && tts.setVoice(voice) == TextToSpeech.SUCCESS
                },
            )) return Failure("voice", "指定的音色或中文语音包不可用")
            if (tts.setSpeechRate(spec.rate) != TextToSpeech.SUCCESS ||
                tts.setPitch(spec.pitch) != TextToSpeech.SUCCESS) {
                return Failure("invalid", "系统引擎不支持当前语速或音调")
            }
            tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(id: String?) {}
                override fun onBeginSynthesis(id: String?, sampleRateInHz: Int, audioFormat: Int, channelCount: Int) {
                    if (id == spec.id) audio?.begin(sampleRateInHz, audioFormat, channelCount)
                }
                override fun onAudioAvailable(id: String?, bytes: ByteArray?) {
                    if (id == spec.id && bytes != null) audio?.available(bytes)
                }
                override fun onRangeStart(id: String?, start: Int, end: Int, frame: Int) {
                    if (id == spec.id) audio?.range(start, end, frame)
                }
                override fun onDone(id: String?) { if (id == spec.id) complete(null) }
                @Deprecated("Legacy Android callback")
                override fun onError(id: String?) {
                    if (id == spec.id) complete(Failure("synthesis", "系统语音合成失败"))
                }
                override fun onError(id: String?, errorCode: Int) {
                    if (id == spec.id) complete(Failure("synthesis", "系统语音合成失败", errorCode))
                }
                override fun onStop(id: String?, interrupted: Boolean) {
                    if (id == spec.id) complete(Failure("stopped", "系统语音合成被中断"))
                }
            })
            val status = tts.synthesizeToFile(spec.text, null, file, spec.id)
            return if (status == TextToSpeech.SUCCESS) null
            else Failure("rejected", "系统引擎拒绝文件合成", status)
        }
        override fun close(failedFile: File?) { try { tts.stop() } finally { tts.shutdown() } }
    }
}
