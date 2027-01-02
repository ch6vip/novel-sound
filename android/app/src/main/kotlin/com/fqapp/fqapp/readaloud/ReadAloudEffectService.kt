package com.fqapp.fqapp.readaloud

import android.app.Service
import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.display.DisplayManager
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.Process
import android.os.SharedMemory
import android.os.SystemClock
import android.view.SurfaceControlViewHost
import dalvik.system.InMemoryDexClassLoader
import io.legado.effect.api.EffectThemeCallbacks
import io.legado.effect.api.EffectThemePlugin
import io.legado.effect.api.EffectThemeSession
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** One view per isolated process, with no app permissions or data-directory access.
 * Only this service defines or initializes third-party classes. */
class ReadAloudEffectService : Service() {
    private val main = Handler(Looper.getMainLooper())
    private val messenger = Messenger(Handler(Looper.getMainLooper()) { message -> receive(message); true })
    private val watchdog = Executors.newSingleThreadScheduledExecutor()
    @Volatile private var lastMainPulse = SystemClock.elapsedRealtime()
    @Volatile private var releasingAt = 0L
    private var reply: Messenger? = null
    private var death: IBinder.DeathRecipient? = null
    private var host: SurfaceControlViewHost? = null
    private var session: EffectThemeSession? = null
    private var archive: ReadAloudEffectArchive? = null
    private var loader: ClassLoader? = null
    private var ready = false
    private var published = false
    private var terminal = false
    private val releaseCompleted = AtomicBoolean()

    override fun onCreate() {
        super.onCreate()
        check(Process.isIsolated()) { "Effect renderer must run as an isolated UID" }
        check(checkSelfPermission(Manifest.permission.INTERNET) != PackageManager.PERMISSION_GRANTED)
        watchdog.scheduleAtFixedRate({
            val now = SystemClock.elapsedRealtime()
            if (now - lastMainPulse > ReadAloudEffectProtocol.TIMEOUT_MS ||
                releasingAt != 0L && now - releasingAt > 2000L) {
                Process.killProcess(Process.myPid())
            }
        }, 1, 1, TimeUnit.SECONDS)
    }

    override fun onBind(intent: Intent?): IBinder = messenger.binder

    private fun receive(message: Message) {
        if (terminal) return
        try {
            when (message.what) {
                ReadAloudEffectProtocol.CREATE -> create(message)
                ReadAloudEffectProtocol.UPDATE -> {
                    val values = ReadAloudEffectProtocol.values(requireNotNull(message.data.getBundle("values")))
                    session?.update(requireNotNull(archive).parameters(values), true, null)
                }
                ReadAloudEffectProtocol.RESIZE -> host?.relayout(dimension(message.data, "width"), dimension(message.data, "height"))
                ReadAloudEffectProtocol.DESTROY -> destroy()
                else -> fail()
            }
        } catch (_: Throwable) {
            fail()
        }
    }

    @Suppress("DEPRECATION")
    private fun create(message: Message) {
        require(reply == null && host == null && session == null)
        val caller = requireNotNull(message.replyTo)
        reply = caller
        val ownerDeath = IBinder.DeathRecipient { Process.killProcess(Process.myPid()) }
        death = ownerDeath
        caller.binder.linkToDeath(ownerDeath, 0)
        val data = message.data.apply { classLoader = SharedMemory::class.java.classLoader }
        val memory = requireNotNull(data.getParcelable<SharedMemory>("archive"))
        val bytes = try {
            require(memory.size in 1..ReadAloudEffectSecurity.MAX_ARCHIVE_BYTES)
            val mapping = memory.mapReadOnly()
            try {
                ByteArray(mapping.remaining()).also { mapping.get(it) }
            } finally {
                SharedMemory.unmap(mapping)
            }
        } finally {
            memory.close()
        }
        val expected = requireNotNull(data.getString("sha256"))
        ReadAloudEffectSecurity.requireDigest(expected)
        require(ReadAloudEffectSecurity.sha256(bytes) == expected)
        val entry = requireNotNull(data.getString("entryClass"))
        ReadAloudEffectSecurity.requireEntryClass(entry)
        val contents = ReadAloudEffectArchive(bytes, entry)
        contents.checkDevice(data.getInt("glesVersion"), data.getBoolean("lowRam", true))
        archive = contents
        val parent = EffectApiParent(EffectThemePlugin::class.java.classLoader!!)
        val code = InMemoryDexClassLoader(contents.dex.map { ByteBuffer.wrap(it).asReadOnlyBuffer() }.toTypedArray(), parent)
        loader = code
        val implementation = code.loadClass(entry).asSubclass(EffectThemePlugin::class.java)
        val plugin = implementation.getDeclaredConstructor().newInstance()
        val callbacks = object : EffectThemeCallbacks {
            override fun onReady() { main.post { if (!terminal) { ready = true; publishReady() } } }
            override fun onError(message: String) { main.post { fail() } }
        }
        val created = plugin.createSession(this, contents, callbacks)
        session = created
        val view = created.getView()
        require(view.parent == null)
        val display = (getSystemService(Context.DISPLAY_SERVICE) as DisplayManager).getDisplay(data.getInt("displayId"))
        require(display != null)
        val container = SurfaceControlViewHost(this, display, requireNotNull(data.getBinder("hostToken")))
        host = container
        container.setView(view, dimension(data, "width"), dimension(data, "height"))
        created.update(contents.parameters(ReadAloudEffectProtocol.values(requireNotNull(data.getBundle("values")))), true, null)
        pulse()
        publishReady()
    }

    private fun pulse() {
        if (terminal) return
        lastMainPulse = SystemClock.elapsedRealtime()
        send(ReadAloudEffectProtocol.ALIVE)
        main.postDelayed(::pulse, 2000L)
    }

    private fun publishReady() {
        if (!ready || published || terminal || host == null) return
        val surface = requireNotNull(host!!.surfacePackage)
        try {
            send(ReadAloudEffectProtocol.READY, Bundle().apply { putParcelable("surface", surface) })
            published = true
        } finally {
            surface.release()
        }
    }

    private fun dimension(data: Bundle, key: String): Int = data.getInt(key).also { require(it in 1..8192) }

    private fun send(what: Int, data: Bundle? = null) {
        try {
            reply?.send(Message.obtain(null, what).apply { if (data != null) this.data = data })
        } catch (_: Exception) {
            Process.killProcess(Process.myPid())
        }
    }

    private fun fail() {
        if (terminal) return
        send(ReadAloudEffectProtocol.ERROR)
        destroy()
    }

    private fun destroy() {
        if (terminal) return
        terminal = true
        releasingAt = SystemClock.elapsedRealtime()
        main.removeCallbacksAndMessages(null)
        val active = session
        session = null
        if (active == null) finishRelease() else {
            try {
                active.release(Runnable { if (releaseCompleted.compareAndSet(false, true)) main.post(::finishRelease) })
            } catch (_: Throwable) {
                finishRelease()
            }
        }
    }

    private fun finishRelease() {
        runCatching { host?.release() }
        host = null
        archive = null
        loader = null
        death?.let { callback -> runCatching { reply?.binder?.unlinkToDeath(callback, 0) } }
        reply = null
        stopSelf()
        Process.killProcess(Process.myPid())
    }

    override fun onDestroy() {
        watchdog.shutdownNow()
        runCatching { host?.release() }
        super.onDestroy()
        Process.killProcess(Process.myPid())
    }
}

/** The OS process is the security boundary. This parent additionally avoids
 * accidental links to the host's internal classes, matching the upstream ABI. */
private class EffectApiParent(private val api: ClassLoader) : ClassLoader(Context::class.java.classLoader) {
    override fun loadClass(name: String, resolve: Boolean): Class<*> =
        if (name.startsWith("io.legado.effect.api.")) api.loadClass(name) else super.loadClass(name, resolve)
}
