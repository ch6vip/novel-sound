package com.fqapp.fqapp

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.support.v4.media.MediaMetadataCompat
import android.support.v4.media.session.MediaSessionCompat
import android.support.v4.media.session.PlaybackStateCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.media.app.NotificationCompat.MediaStyle
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.PlaybackParameters
import androidx.media3.exoplayer.ExoPlayer
import com.fqapp.fqapp.readaloud.ReadAloudPhoneState
import java.io.File
import org.json.JSONObject

/** The only owners here are Android service, queue and files. No FlutterEngine lease. */
@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
class NativeNarrationService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private var plan: NativeNarrationPlan? = null
    private var queue: NativeNarrationQueue? = null
    private var player: ExoPlayer? = null
    private var owner = ""
    private val interruptions = NativeNarrationInterruptions()
    private var options = NativeNarrationOptions()
    private var audio: NativeNarrationAudio? = null
    private var thought: ThoughtAudioProcessor? = null
    private var mix: NativeNarrationMix? = null
    private lateinit var phone: ReadAloudPhoneState
    private var persistenceEpoch = 0L
    private var startRequest = 0L
    private var startEpoch = 0
    private val storage = java.util.concurrent.Executors.newSingleThreadExecutor()
    private val sleep = NativeNarrationSleep(SystemClock::elapsedRealtime)
    private lateinit var session: MediaSessionCompat
    private lateinit var focus: AndroidNarrationFocus
    private lateinit var lock: PowerManager.WakeLock
    private lateinit var wake: ListenWakeLease
    private var wifiLock: android.net.wifi.WifiManager.WifiLock? = null
    private var receiverRegistered = false
    private val noisy = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) command("pause")
        }
    }
    private val tick = object : Runnable {
        override fun run() {
            if (sleep.consumeIfDue()) command("pause")
            queue?.state()?.let { publish(it) }
            handler.postDelayed(this, 1000)
        }
    }
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onCreate() {
        super.onCreate()
        instance = this
        val notifications = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) notifications.createNotificationChannel(
            NotificationChannel(CHANNEL, "后台朗读", NotificationManager.IMPORTANCE_LOW))
        lock = (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "$packageName:native-narration").apply { setReferenceCounted(false) }
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? android.net.wifi.WifiManager
        @Suppress("DEPRECATION")
        wifiLock = wifi?.createWifiLock(android.net.wifi.WifiManager.WIFI_MODE_FULL_HIGH_PERF, "$packageName:native-narration")
            ?.apply { setReferenceCounted(false) }
        wake = ListenWakeLease({
            lock.acquire(it)
            try { wifiLock?.let { if (!it.isHeld) it.acquire() } } catch (_: RuntimeException) { /* CPU protection remains active. */ }
        }, {
            if (lock.isHeld) lock.release()
            wifiLock?.let { if (it.isHeld) it.release() }
        },
            { task, delay -> handler.postDelayed(task, delay) }, { handler.removeCallbacks(it) })
        focus = AndroidNarrationFocus(this, handler, { options.ignoreAudioFocus }) { _, action ->
            when (action) {
                "interruptionPause" -> pauseFor("focus")
                "interruptionResume" -> resumeAfter("focus")
                "interruptionStop" -> command("pause")
            }
        }
        phone = ReadAloudPhoneState(this) { action ->
            when (action) {
                "read_aloud_phone_pause" -> pauseFor("phone")
                "read_aloud_phone_resume" -> resumeAfter("phone")
            }
        }
        session = MediaSessionCompat(this, "native-narration").apply {
            setCallback(object : MediaSessionCompat.Callback() {
                override fun onPlay() { command("play") }
                override fun onPause() { command("pause") }
                override fun onStop() { command("stop") }
                override fun onSkipToNext() { command("mediaNext") }
                override fun onSkipToPrevious() { command("mediaPrev") }
                override fun onSeekTo(pos: Long) { queue?.seek(pos) }
            })
            isActive = true
        }
        registerReceiver(noisy, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        receiverRegistered = true
        handler.post(tick)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val path = intent?.getStringExtra("plan")
        if (path == null) {
            if (intent?.getStringExtra("owner") == owner) command(intent.action.orEmpty())
            if (queue == null) stopSelf(startId)
            return START_NOT_STICKY
        }
        val request = intent.getLongExtra("request", -1)
        if (request != pendingRequest || startCallback == null) {
            if (queue == null) stopSelf(startId)
            return START_NOT_STICKY
        }
        startRequest = request
        val epoch = ++startEpoch
        try {
            foreground("正在接管朗读", false)
            wake.update(true)
            storage.execute {
                try {
                    val next = NativeNarrationPlan(root(this), path)
                    for (i in 0 until next.count) next.chapter(i)
                    val savedOptions = File(next.directory, "playback-options.json")
                    val values = intent.getStringExtra("options")?.let(::JSONObject)
                        ?: if (savedOptions.isFile && savedOptions.length() in 1..(2L * 1024 * 1024)) JSONObject(savedOptions.readText())
                        else null
                    val nextOptions = next.playbackOptions(values)
                    handler.post { if (epoch == startEpoch) install(next, intent, startId, nextOptions) }
                } catch (_: Exception) {
                    handler.post { if (epoch == startEpoch) {
                        completeStart(startRequest, "原生朗读计划不完整，请重新准备")
                        stopSelf(startId)
                    } }
                }
            }
        } catch (_: Exception) {
            completeStart(startRequest, "系统拒绝启动原生朗读服务")
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    private fun install(next: NativeNarrationPlan, intent: Intent, startId: Int, nextOptions: NativeNarrationOptions) {
        try {
            mix?.close(); mix = null
            queue?.close(); focus.session.clear()
            PlaybackRuntimeHost.release(this)
            plan = next; owner = next.manifest.getString("owner")
            options = nextOptions
            persistenceEpoch = persistenceGeneration.incrementAndGet()
            getSharedPreferences("native-narration", MODE_PRIVATE).edit().putString("plan", next.directory.path).apply()
            sleep.restore(intent.getLongExtra("sleepDeadlineMs", -1).takeIf { it >= 0 },
                intent.getIntExtra("sleepChapter", -1))
            interruptions.clear()
            val effect = ThoughtAudioProcessor(1f, false, loudnessProtection = true)
            thought = effect
            val decoder = buildPlayer(this, PlayerBuildOptions.forNarrationService(owner, effect))
            player = decoder
            decoder.addListener(object : Player.Listener {
                override fun onIsPlayingChanged(isPlaying: Boolean) {
                    if (player === decoder) syncMix()
                }
            })
            mix = NativeNarrationMix(this) {
                val active = mix
                if (active != null) {
                    options = options.copy(mix = active.settings)
                    persistOptions(options) {}
                }
            }.also { it.configure(options.mix) }
            val adapter = object : NativeNarrationQueue.Player {
                private var listener: Player.Listener? = null
                private var activeStream: NativeNarrationGrowingStream? = null
                private var recovery: NativeNarrationQueue.Cancel? = null
                override val positionMs get() = decoder.currentPosition
                override val durationMs get() = activeStream?.durationMs ?: decoder.duration.coerceAtLeast(0)
                override fun play(file: File, positionMs: Long, ready: () -> Unit, ended: () -> Unit, failed: (String) -> Unit) {
                    stop()
                    val streaming = audio?.streaming(file)
                    activeStream = streaming
                    var notified = false
                    var recovering = false
                    listener = object : Player.Listener {
                        override fun onPlaybackStateChanged(state: Int) {
                            if (state == Player.STATE_READY && !notified) { notified = true; ready() }
                            if (state == Player.STATE_ENDED) ended()
                        }
                        override fun onPlayerError(error: PlaybackException) {
                            if (streaming == null || recovering) { failed("原生音频播放失败"); return }
                            recovering = true
                            val captured = this
                            val resumeAt = maxOf(positionMs, decoder.currentPosition.coerceAtLeast(0))
                            decoder.stop()
                            val source = audio ?: run { failed("原生朗读已停止"); return }
                            val pending = source.awaitStreamingFile(file) { complete, message ->
                                if (listener === captured) {
                                    if (complete != null) play(complete, resumeAt, ready, ended, failed)
                                    else failed(message ?: "原生音频播放失败")
                                }
                            }
                            if (listener === captured) recovery = pending else pending.cancel()
                        }
                    }.also { decoder.addListener(it) }
                    val recipe = queue?.currentClip()?.recipe?.let(::JSONObject)
                    val captured = listener
                    val rate = recipe?.optDouble("playbackRate", 1.0)?.toFloat()
                        ?.takeIf { it.isFinite() }?.coerceIn(0.1f, 5f) ?: 1f
                    val pitch = finiteReadAloudParameter(recipe?.optDouble("playbackPitch", 1.0))
                    val volume = recipe?.optDouble("volume", 1.0)?.toFloat()?.coerceIn(0f, 1f) ?: 1f
                    fun begin(gain: Float) {
                        if (listener !== captured) return
                        effect.speed = recipe?.optDouble("thoughtRate", rate.toDouble())?.toFloat()
                            ?.takeIf { it.isFinite() }?.coerceIn(0.1f, 5f) ?: rate
                        effect.enabled = options.thoughtEnabled && recipe?.optBoolean("thought") == true
                        effect.volumeGain = recipe?.optDouble("voiceGain", 1.0)?.toFloat() ?: 1f
                        effect.sourceLufs = audio?.sourceLufs(queue?.currentClip())
                        decoder.playbackParameters = PlaybackParameters(rate, pitch)
                        decoder.volume = volume * gain
                        if (streaming == null) decoder.setMediaItem(MediaItem.fromUri(Uri.fromFile(file)), positionMs)
                        else decoder.setMediaSource(nativeNarrationStreamingSource(file, streaming), positionMs)
                        decoder.prepare(); decoder.playWhenReady = true
                    }
                    if (streaming == null && recipe?.optBoolean("balance") == true) {
                        storage.execute {
                            val gain = try { nativeNarrationGain(file) } catch (_: Exception) { 1f }
                            handler.post { begin(gain) }
                        }
                    } else begin(1f)
                }
                override fun stop() {
                    mix?.hold()
                    listener?.let { decoder.removeListener(it) }; listener = null
                    recovery?.cancel(); recovery = null
                    activeStream = null
                    decoder.stop()
                }
                override fun close() { stop(); decoder.release() }
            }
            val sources = NativeNarrationAudio(this, handler, options.cacheBytes,
                next.manifest.optString("bookId"), options.concurrency, manifestProvider = { next.manifest }).also { audio = it }
            queue = NativeNarrationQueue(next.count, next::chapter, sources, adapter,
                { delay, task ->
                    val runnable = Runnable(task); handler.postDelayed(runnable, delay)
                    NativeNarrationQueue.Cancel { handler.removeCallbacks(runnable) }
                }, ::publish)
            // Session-only consent comes from the start call, never from a
            // manifest or a persisted options file. Retain the existing budget
            // and credential owner only while this optional job is enabled.
            if (intent.getStringExtra("options")?.let(::JSONObject)?.optString("boardSession") == owner &&
                (0 until next.count).any(next::needsBoard)) {
                PlaybackRuntimeHost.retainForService(this)
                queue!!.boards = NativeNarrationBoards(next.count, next::needsBoard, next::commitBoard) { delay, task ->
                    val runnable = Runnable(task)
                    handler.postDelayed(runnable, delay)
                    NativeNarrationQueue.Cancel { handler.removeCallbacks(runnable) }
                }
            }
            queue!!.configurePreparation(options.concurrency)
            val expired = sleep.consumeIfDue(intent.getIntExtra("chapter", 0))
            queue!!.updateReadingOptions(options.readByPage, options.skipChapterTitle,
                options.pageChapterId, options.pageRanges)
            val autoplay = intent.getBooleanExtra("autoplay", true) && !expired
            phone.configure(owner, options.ignoreAudioFocus && options.pauseOnCall)
            if (autoplay && interruptions.blocked) interruptions.pause("phone", true)
            val granted = !autoplay || interruptions.blocked || focus.session.acquire(owner)
            queue!!.open(intent.getIntExtra("chapter", 0), intent.getIntExtra("clip", 0),
                intent.getLongExtra("positionMs", 0), autoplay && granted && !interruptions.blocked)
            if (!granted) throw IllegalStateException("无法获取音频焦点")
            completeStart(startRequest, null)
        } catch (_: Exception) {
            completeStart(startRequest, "原生朗读接管失败，请重新准备章节")
            stopSelf(startId)
        }
    }

    private fun pauseFor(reason: String) {
        mix?.hold()
        interruptions.pause(reason, queue?.state()?.wantPlay == true)
        queue?.pause()
    }

    private fun resumeAfter(reason: String) {
        if (interruptions.resume(reason) && focus.session.acquire(owner)) queue?.resume()
    }

    internal fun prepareCacheClear(bookId: String) {
        if (plan?.manifest?.optString("bookId") == bookId) queue?.cancelPrefetch()
    }

    internal fun configure(value: JSONObject, done: (String?) -> Unit) {
        val next = NativeNarrationOptions.fromJson(value)
        val current = queue ?: run { done("原生朗读已停止"); return }
        val focusChanged = options.ignoreAudioFocus != next.ignoreAudioFocus
        val playing = current.state().wantPlay
        var resumeFocus = false
        if (focusChanged) { current.pause(); focus.session.release(owner); resumeFocus = interruptions.resume("focus") }
        val phoneDisabled = options.ignoreAudioFocus && options.pauseOnCall && !(next.ignoreAudioFocus && next.pauseOnCall)
        options = next.copy(mix = mix?.configure(next.mix) ?: next.mix)
        current.updateReadingOptions(next.readByPage, next.skipChapterTitle,
            next.pageChapterId, next.pageRanges)
        audio?.updateBudget(next.cacheBytes)
        audio?.updateConcurrency(next.concurrency)
        current.configurePreparation(next.concurrency)
        thought?.enabled = next.thoughtEnabled && current.currentClip()?.recipe?.let(::JSONObject)?.optBoolean("thought") == true
        phone.configure(owner, next.ignoreAudioFocus && next.pauseOnCall)
        if (phoneDisabled) resumeAfter("phone")
        if (focusChanged && (playing || resumeFocus) && !interruptions.blocked && focus.session.acquire(owner)) current.resume()
        publish(current.state())
        persistOptions(options, done)
    }

    private fun persistOptions(next: NativeNarrationOptions, done: (String?) -> Unit) {
        val directory = plan?.directory ?: run { done("原生朗读计划不可用"); return }
        val epoch = persistenceEpoch
        storage.execute {
            val temporary = File(directory, "playback-options-$epoch.tmp")
            val error = try {
                if (persistenceGeneration.get() != epoch) throw IllegalStateException("朗读计划已更换")
                temporary.outputStream().use { out -> out.write(next.toJson().toString().toByteArray(Charsets.UTF_8)); out.fd.sync() }
                if (persistenceGeneration.get() != epoch || !temporary.renameTo(File(directory, "playback-options.json"))) {
                    throw java.io.IOException("设置写入失败")
                }
                null
            } catch (_: Exception) { temporary.delete(); "原生朗读设置未保存，请重试" }
            startHandler.post { try { done(error) } catch (_: RuntimeException) { /* UI messenger may have detached. */ } }
        }
    }

    internal fun command(action: String, chapter: Int? = null, clip: Int = 0, positionMs: Long = 0) {
        val active = queue ?: return
        when (action) {
            "boardStop" -> {
                active.boards?.revoke()
                PlaybackRuntimeHost.release(this)
            }
            "boardProgress" -> active.boards?.renew(chapter ?: return, clip)
            "boardReady", "boardWindows", "boardLimit", "boardFallback" -> {
                active.boards?.finish(chapter ?: return, clip, when (action) {
                    "boardReady" -> "ready"
                    "boardWindows" -> "windows"
                    "boardLimit" -> "limit"
                    else -> "fallback"
                })
            }
            "play" -> {
                if (interruptions.blocked) return
                if (focus.session.acquire(owner)) {
                    if (active.state().ended) active.open(active.state().chapter) else active.resume()
                }
            }
            "pause" -> { mix?.hold(); interruptions.manualPause(); active.pause(); focus.session.release(owner) }
            "stop" -> { command("pause"); mix?.close(); mix = null; stopSelf() }
            "next", "prev", "chapter" -> {
                interruptions.manualPause()
                val index = chapter ?: (active.state().chapter + if (action == "next") 1 else -1)
                if (index in 0 until (plan?.count ?: 0)) {
                    val play = active.state().wantPlay
                    active.open(index, clip, positionMs, play)
                }
            }
            "mediaNext", "mediaPrev" -> {
                if (options.mediaButtonParagraph) {
                    interruptions.manualPause()
                    active.skipParagraph(action == "mediaNext")
                } else command(if (action == "mediaNext") "next" else "prev")
            }
            "seek" -> active.seek(positionMs)
            "textSeek" -> {
                val index = chapter ?: active.state().chapter
                if (index in 0 until (plan?.count ?: 0) &&
                    !(index == active.state().chapter && clip == active.state().clip && active.seekText(positionMs.toInt()))) {
                    active.open(index, clip, 0, active.state().wantPlay)
                }
            }
            "sleep" -> {
                sleep.set(positionMs, chapter ?: -1)
                if (sleep.consumeIfDue(active.state().chapter)) command("pause")
                else syncMix()
            }
        }
    }

    private fun foreground(subtitle: String, playing: Boolean) {
        fun action(label: String, command: String, icon: Int): NotificationCompat.Action {
            val intent = Intent(this, NativeNarrationService::class.java).setAction(command)
                .setData(Uri.fromParts("native-narration", "$owner:$command", null)).putExtra("owner", owner)
            return NotificationCompat.Action(icon, label, PendingIntent.getService(this, 0, intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        }
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        val notification = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(plan?.manifest?.optString("title") ?: "后台朗读")
            .setContentText(subtitle).setOnlyAlertOnce(true).setOngoing(playing)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setStyle(MediaStyle().setMediaSession(session.sessionToken).setShowActionsInCompactView(0, 1, 2))
            .addAction(action(if (options.mediaButtonParagraph) "上一段" else "上一章", "mediaPrev", android.R.drawable.ic_media_previous))
            .addAction(action(if (playing) "暂停" else "继续", if (playing) "pause" else "play",
                if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play))
            .addAction(action(if (options.mediaButtonParagraph) "下一段" else "下一章", "mediaNext", android.R.drawable.ic_media_next))
            .addAction(action("停止", "stop", android.R.drawable.ic_menu_close_clear_cancel))
        if (launch != null) notification.setContentIntent(PendingIntent.getActivity(this, 0, launch,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        ServiceCompat.startForeground(this, NOTIFICATION, notification.build(),
            if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK else 0)
    }

    private fun publish(state: NativeNarrationQueue.State) {
        if (state.ended) queue?.boards?.close()
        if (queue?.boards?.complete == true || state.ended) PlaybackRuntimeHost.release(this)
        if (state.wantPlay && sleep.consumeIfDue(state.chapter)) {
            command("pause"); return
        }
        if (state.ended) sleep.completed()
        syncMix()
        try {
            wake.update(state.wantPlay && options.wakeLock)
            foreground(state.error ?: queue?.currentChapter()?.title ?: "正在准备", state.wantPlay)
            session.setMetadata(MediaMetadataCompat.Builder()
                .putString(MediaMetadataCompat.METADATA_KEY_TITLE, plan?.manifest?.optString("title"))
                .putString(MediaMetadataCompat.METADATA_KEY_DISPLAY_SUBTITLE, queue?.currentChapter()?.title)
                .putLong(MediaMetadataCompat.METADATA_KEY_DURATION, state.durationMs).build())
            session.setPlaybackState(PlaybackStateCompat.Builder()
                .setActions(PlaybackStateCompat.ACTION_PLAY or PlaybackStateCompat.ACTION_PAUSE or
                    PlaybackStateCompat.ACTION_STOP or PlaybackStateCompat.ACTION_SKIP_TO_NEXT or
                    PlaybackStateCompat.ACTION_SKIP_TO_PREVIOUS or PlaybackStateCompat.ACTION_SEEK_TO)
                .setState(if (state.loading) PlaybackStateCompat.STATE_BUFFERING else if (state.playing)
                    PlaybackStateCompat.STATE_PLAYING else PlaybackStateCompat.STATE_PAUSED,
                    state.positionMs, if (state.playing) player?.playbackParameters?.speed ?: 1f else 0f,
                    SystemClock.elapsedRealtime()).build())
            if (!state.wantPlay && !interruptions.blocked) focus.session.release(owner)
            val directory = plan?.directory ?: return
            val saved = JSONObject(mapOf("chapter" to state.chapter, "clip" to state.clip,
                "positionMs" to state.positionMs, "offset" to queue?.currentTextOffset())).toString()
            val epoch = persistenceEpoch
            storage.execute {
                try {
                    if (persistenceGeneration.get() != epoch) return@execute
                    val temporary = File(directory, "position-$epoch.tmp")
                    temporary.writeText(saved)
                    if (persistenceGeneration.get() == epoch) temporary.renameTo(File(directory, "position.json"))
                    else temporary.delete()
                } catch (_: Exception) { /* A disk error must not strand a decoder or wake lease. */ }
            }
        } catch (_: Exception) {
            // Fail closed if foreground publication/wake ownership fails.
            wake.clear()
            if (state.wantPlay) queue?.pause()
        }
    }

    private fun syncMix() {
        val state = queue?.state()
        mix?.updatePlayback(
            state?.wantPlay == true && player?.isPlaying == true &&
                !interruptions.blocked && focus.session.canPlay(owner),
            sleep.remainingMs.takeIf { it > 0 },
        )
    }

    // Read on the platform thread. Never forward snapshot() to diagnostics:
    // its chapter text, plan path and owner belong only to the playback UI.
    internal fun playbackStatus(): Map<String, Boolean>? {
        val state = queue?.state() ?: return null
        return mapOf(
            "nativeNarrationActive" to true,
            "nativeNarrationLoading" to state.loading,
            "nativeNarrationFailed" to (state.error != null),
            "listenServiceRunning" to true,
            "listenPlayWhenReady" to state.wantPlay,
            "listenPlaying" to state.playing,
            "listenCpuLockHeld" to lock.isHeld,
            "listenWifiLockHeld" to (runCatching { wifiLock?.isHeld }.getOrNull() == true),
            "narrationSessionFocusHeld" to focus.session.canPlay(owner)
        )
    }

    internal fun snapshot(): Map<String, Any?>? {
        val state = queue?.state() ?: return null
        val chapter = queue?.currentChapter()
        val clip = queue?.currentClip()
        return mapOf("owner" to owner, "plan" to plan?.directory?.path, "bookId" to plan?.manifest?.getString("bookId"),
            "chapter" to state.chapter, "chapterId" to chapter?.id, "title" to chapter?.title,
            "text" to chapter?.text, "titleEnd" to chapter?.titleEnd,
            "pageRanges" to queue?.currentPageRanges()?.map { mapOf("start" to it.first, "end" to it.last + 1) },
            "clip" to state.clip, "start" to (clip?.start ?: chapter?.text?.length ?: 0), "end" to (clip?.end ?: chapter?.text?.length ?: 0),
            "offset" to queue?.currentTextOffset(),
            "positionMs" to state.positionMs, "durationMs" to state.durationMs, "wantPlay" to state.wantPlay,
            "playing" to state.playing, "loading" to state.loading, "ended" to state.ended, "error" to state.error,
            "sleepRemainingMs" to sleep.remainingMs, "sleepChapter" to sleep.chapter) +
            queue?.boards?.snapshot().orEmpty() +
            (mix?.snapshot() ?: mapOf("mixIndex" to null, "mixTrackId" to null, "mixError" to false,
                "mixMusicPlaying" to false, "mixEffectPlaying" to false))
    }

    override fun onTaskRemoved(rootIntent: Intent?) { command("stop"); super.onTaskRemoved(rootIntent) }
    override fun onTimeout(startId: Int, fgsType: Int) {
        // Android 15 can time out foreground ownership while the plan is still
        // loading. Do not depend on command("stop"), which needs an installed
        // queue, or on a startId that a later command may already supersede.
        ++startEpoch
        try {
            mix?.close(); mix = null
            interruptions.manualPause()
            queue?.pause()
        } finally {
            try { wake.clear() } finally {
                completeStart(startRequest, "系统已结束后台朗读，请重新开始")
                stopSelf()
            }
        }
    }
    override fun onDestroy() {
        ++startEpoch
        PlaybackRuntimeHost.release(this)
        mix?.close(); mix = null
        try { queue?.close() } finally {
            queue = null; player = null; audio = null; thought = null
            phone.close(); interruptions.clear()
            try { focus.session.clear() } finally { wake.clear() }
            handler.removeCallbacksAndMessages(null)
            if (receiverRegistered) unregisterReceiver(noisy)
            session.isActive = false; session.release()
            @Suppress("DEPRECATION")
            stopForeground(true)
            if (instance === this) instance = null
            completeStart(startRequest, "原生朗读服务已停止")
            storage.shutdown()
            super.onDestroy()
        }
    }
    companion object {
        private const val CHANNEL = "listen_playback"
        private const val NOTIFICATION = 4268
        internal var instance: NativeNarrationService? = null
            private set
        private val persistenceGeneration = java.util.concurrent.atomic.AtomicLong()
        private val startHandler by lazy { Handler(Looper.getMainLooper()) }
        private var startTimeout: Runnable? = null
        private var pendingRequest = 0L
        private var pendingOwner = ""
        private var startCallback: ((String?) -> Unit)? = null
        internal fun saved(context: Context): String? = try {
            val path = context.getSharedPreferences("native-narration", MODE_PRIVATE).getString("plan", null)
            if (path == null) null else {
                val plan = NativeNarrationPlan(root(context), path)
                val positionFile = File(plan.directory, "position.json")
                val live = instance?.takeIf { it.owner == plan.manifest.getString("owner") }?.queue?.state()
                val position = if (live != null) JSONObject(mapOf("chapter" to live.chapter, "clip" to live.clip,
                    "positionMs" to live.positionMs, "offset" to instance?.queue?.currentTextOffset())) else JSONObject(positionFile.readText())
                val chapterIndex = position.getInt("chapter")
                val chapter = plan.chapter(chapterIndex)
                val clipIndex = position.getInt("clip")
                val offset = position.optInt("offset", chapter.clips.getOrNull(clipIndex)?.start ?: chapter.text.length)
                    .coerceIn(0, chapter.text.length)
                val content = JSONObject(File(plan.directory, "$chapterIndex.json").readText()).optString("sourceContent", chapter.text)
                JSONObject().put("version", 1).put("bookId", plan.manifest.getString("bookId"))
                    .put("title", plan.manifest.getString("title")).put("cover", plan.manifest.optString("cover"))
                    .put("chapterId", chapter.id).put("chapters", plan.manifest.getJSONArray("chapters"))
                    .put("content", content).put("offset", offset).put("time", positionFile.lastModified())
                    .put("preferences", plan.manifest.optJSONObject("preferences"))
                    .put("httpRuleId", plan.manifest.opt("httpRuleId"))
                    .put("nativePlan", path).put("nativeOwner", plan.manifest.getString("owner"))
                    .put("nativeChapter", chapterIndex).put("nativeClip", clipIndex)
                    .put("nativeText", chapter.text).put("nativePositionMs", position.getLong("positionMs"))
                    .put("nativeActive", instance?.owner == plan.manifest.getString("owner"))
                    .put("localOnly", true).toString()
            }
        } catch (_: Exception) { null }
        internal fun root(context: Context) = File(context.filesDir, "native-narration/plans").apply { mkdirs() }
        internal fun start(context: Context, path: String, chapter: Int, clip: Int, positionMs: Long, autoplay: Boolean,
            sleepRemainingMs: Long = -1, sleepChapter: Int = -1,
            options: String? = null,
            done: (String?) -> Unit) {
            if (startCallback != null) { done("原生朗读正在接管"); return }
            startCallback = done
            pendingOwner = File(path).name
            val request = ++pendingRequest
            val timeout = Runnable { if (startCallback === done) {
                completeStart(request, "原生朗读服务启动超时")
                context.stopService(Intent(context, NativeNarrationService::class.java))
            } }
            startTimeout = timeout
            startHandler.postDelayed(timeout, 30_000)
            try {
                val intent = Intent(context, NativeNarrationService::class.java).putExtra("plan", path).putExtra("request", request)
                    .putExtra("chapter", chapter).putExtra("clip", clip).putExtra("positionMs", positionMs)
                    .putExtra("autoplay", autoplay)
                    .putExtra("options", options)
                    .putExtra("sleepDeadlineMs", if (sleepRemainingMs < 0) -1 else SystemClock.elapsedRealtime() + sleepRemainingMs)
                    .putExtra("sleepChapter", sleepChapter)
                if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent) else context.startService(intent)
            } catch (_: Exception) { completeStart(request, "系统拒绝启动原生朗读服务") }
        }
        internal fun cancelStart(context: Context, owner: String) {
            if (startCallback == null || pendingOwner != owner) return
            completeStart(pendingRequest, "原生朗读接管已取消")
            ++pendingRequest
            instance?.let { it.startEpoch++ }
            if (instance?.queue == null || instance?.owner == owner) {
                context.stopService(Intent(context, NativeNarrationService::class.java))
            }
        }
        private fun completeStart(request: Long, error: String?) {
            if (request != pendingRequest) return
            startTimeout?.let { startHandler.removeCallbacks(it) }; startTimeout = null
            val callback = startCallback; startCallback = null
            // A detached UI messenger is not the playback owner.
            try { callback?.invoke(error) } catch (_: RuntimeException) {}
        }
    }
}
