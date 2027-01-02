package com.fqapp.fqapp

import android.content.ComponentCallbacks2
import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.view.MotionEvent
import android.view.ViewConfiguration
import android.widget.ImageView
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Canvas
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.CanvasDrawScope
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import dev.epubflux.engine.*
import dev.epubflux.layout.ReaderPage
import dev.epubflux.layout.ReaderPaintPalette
import dev.epubflux.layout.prepareReaderPagePaint
import dev.epubflux.ui.PageTarget
import dev.epubflux.ui.drawPaperPage
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import okio.Path.Companion.toPath
import java.io.File
import kotlin.math.abs

// prepareTarget protects a chapter from SDK eviction even after its pages
// arrive. Return that protection on every exit, including cancellation.
internal suspend inline fun withFluxPreview(
    reserve: Boolean, prepare: () -> Unit, release: () -> Unit, draw: () -> Unit,
) {
    try {
        if (reserve) prepare()
        draw()
    } finally {
        if (reserve) release()
    }
}

// Main dispatcher only. A hidden or detached view may never draw its final
// frame. Bound both normal playback and the wait for a queued turn.
internal class FluxTurnGate(private val scope: CoroutineScope, private val remove: () -> Unit) {
    private var pending: CompletableDeferred<Unit>? = null
    private var watchdog: Job? = null

    fun begin(durationMs: Long): () -> Unit {
        check(pending == null)
        val done = CompletableDeferred<Unit>()
        pending = done
        val complete = { if (pending === done) finish() }
        watchdog = scope.launch {
            delay(durationMs + 500)
            complete()
        }
        return complete
    }

    fun finish() {
        val done = pending ?: return
        pending = null
        watchdog?.cancel()
        watchdog = null
        remove()
        done.complete(Unit)
    }

    suspend fun awaitIdle() {
        pending?.await()
    }

    suspend fun advance(expedite: () -> Unit) {
        val done = pending ?: return
        expedite()
        withTimeoutOrNull(250L) { done.await() }
        if (pending === done) finish()
    }
}

/** One scoped book per platform view. Serialize SDK access on the UI dispatcher.
 * Only the rendered bitmap escapes the SDK's page lifetime. */
internal class ReaderFluxView(
    context: Context, messenger: BinaryMessenger, id: Int, args: Map<*, *>,
) : PlatformView {
    private val image = ImageView(context)
    private val frame = ReaderEpubFrame(context).apply { addView(image) }
    private val app = context.applicationContext
    private val frames = FluxFrames<ReaderPage, Bitmap>(FluxFrames.budget(Runtime.getRuntime().maxMemory()))
    private var warming: Job? = null
    private var direction = 1
    private val sections = (args["sections"] as List<*>).associate {
        val item = it as Map<*, *>
        "${args["bookId"]}:${item["chapterId"]}" to item["path"]
    }
    @Suppress("DEPRECATION")
    private val pressure = object : ComponentCallbacks2 {
        override fun onConfigurationChanged(newConfig: Configuration) {}
        override fun onLowMemory() = trim()
        override fun onTrimMemory(level: Int) {
            if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) {
                trim(level != ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN)
            }
        }
    }

    private fun trim(lowMemory: Boolean = true) {
        warming?.cancel()
        turns.finish()
        frames.trim(lowMemory)
    }

    private val channel = MethodChannel(messenger, "fqapp/reader_epub/$id")
    private val scope = MainScope()
    private val turns = FluxTurnGate(scope) { frame.turn = null }
    private val density = context.resources.displayMetrics.density
    private val paths = (args["sections"] as List<*>).map { (it as Map<*, *>)["path"] }
    private val queue = Channel<Request>(16)
    private data class Request(val data: Map<*, *>, val result: MethodChannel.Result?)
    private var options = args["options"] as Map<*, *>
    private var doc = args
    private var prepared = false
    private var failed = false
    private var offset = 0
    private lateinit var source: FluxSource
    private var longPress = false
    private var gestureDoc: Map<*, *>? = null
    private var startX = 0f
    private var startY = 0f

    init {
        app.registerComponentCallbacks(pressure)
        image.scaleType = ImageView.ScaleType.FIT_XY
        val slop = ViewConfiguration.get(context).scaledTouchSlop
        image.setOnLongClickListener {
            longPress = true
            if (gestureDoc === doc && prepared && !failed) event("requireWeb")
            true
        }
        image.setOnTouchListener { _, e ->
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    gestureDoc = if (prepared) doc else null
                    longPress = false
                    startX = e.x
                    startY = e.y
                }
                MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_CANCEL -> {
                    image.cancelLongPress()
                    gestureDoc = null
                }
                MotionEvent.ACTION_MOVE -> if (abs(e.x - startX) > slop || abs(e.y - startY) > slop) {
                    image.cancelLongPress()
                }
                MotionEvent.ACTION_UP -> if (gestureDoc === doc && prepared && !failed && !longPress) {
                    val dx = e.x - startX
                    val dy = e.y - startY
                    if (abs(dx) <= slop && abs(dy) <= slop) {
                        event("tap", "x" to e.x / density, "y" to e.y / density, "sourceOffset" to offset)
                    } else if (abs(dx) > abs(dy) && abs(dx) > slop) {
                        queue.trySend(Request(mapOf(
                            "docKey" to doc["docKey"], "contentRevision" to doc["contentRevision"],
                            "name" to if (dx < 0) "next" else "previous",
                        ), null))
                    }
                }
            }
            false
        }
        channel.setMethodCallHandler { call, result ->
            val data = call.arguments as? Map<*, *>
            when {
                failed -> result.error("CLOSED", "EpubFlux 已关闭", null)
                data == null -> result.notImplemented()
                call.method == "apply" -> {
                    if (queue.trySend(Request(mapOf("name" to "apply", "options" to data), result)).isFailure) {
                        result.error("SUPERSEDED", null, null)
                    }
                }
                call.method != "command" -> result.notImplemented()
                data["name"] == "decorations" || data["name"] == "clearSelection" -> result.success(null)
                queue.trySend(Request(data, result)).isFailure -> result.error("SUPERSEDED", null, null)
            }
        }
        scope.launch {
            try {
                val path = withContext(Dispatchers.IO) {
                    val file = File(args["fluxPath"] as String).canonicalFile
                    require(file.name == "source.epub" && file.isFile &&
                        file.path.startsWith(File(context.applicationInfo.dataDir).canonicalPath + File.separator))
                    file.path.toPath()
                }
                val images = EpubImageOptions(
                    sources = EpubImageSources(remote = EpubRemoteMode.Disabled),
                    limits = EpubImageLimits(
                        maxEncodedImageBytes = frames.budget,
                        maxEstimatedPixelBytes = frames.budget,
                    ),
                )
                androidEpubFlux(context).withImages(images).withBook(path) { session ->
                    for (request in queue) {
                        try {
                            // Finish releasing any SDK chapter reservation before
                            // changing the cursor or acquiring another reservation.
                            warming?.cancelAndJoin()
                            warming = null
                            val sessionScope = this
                            withTimeout(15000) { session.execute(request.data, sessionScope) }
                            request.result?.success(null)
                        } catch (error: Throwable) {
                            request.result?.error("CLOSED", "EpubFlux 排版已终止", null)
                            throw error
                        }
                    }
                }
            } catch (error: Throwable) {
                if (error is VirtualMachineError && error !is OutOfMemoryError) throw error
                trim()
                frames.clear()
                image.setImageDrawable(null)
                if (scope.isActive) {
                    failed = true
                    event("error", "message" to "EpubFlux 无法显示此章节")
                }
            } finally {
                warming?.cancel()
                closeQueue()
            }
        }
    }

    private fun event(type: String, vararg values: Pair<String, Any?>) {
        channel.invokeMethod("event", mapOf("type" to type, "docKey" to doc["docKey"],
            "contentRevision" to doc["contentRevision"], "section" to doc["section"], *values))
    }

    private fun Map<*, *>.number(key: String) = (get(key) as? Number)?.toInt() ?: 0

    private suspend fun EpubSession.execute(data: Map<*, *>, sessionScope: CoroutineScope) {
        val name = data["name"]
        var turn = 0
        if (name == "apply") {
            val next = data["options"] as Map<*, *>
            if (next != options) {
                turns.finish()
                frames.invalidate()
                prepared = false
                options = next
            }
            return
        }
        if (name == "prepare") {
            if (prepared) turn = when (data["docKey"]) {
                doc["previousDocKey"] -> -1
                doc["nextDocKey"] -> 1
                else -> 0
            }
            gestureDoc = null
            doc = data - "fluxText"
            prepared = false
            val path = paths[data.number("section")]
            val chapter = metadata.chapters.indexOfFirst { it.path == path }
            require(chapter >= 0)
            reading.layout(options.number("width"), options.number("height"),
                (options["fontSize"] as Number).toFloat(), density)
            // Only Flutter can authorize a chapter transition. Reuse a
            // ready SDK neighbor, but verify its entire source before display.
            val edge = PageTarget(chapter, if (data.number("offset") < 0) null else 0)
            if (turn != 0 && pageAt(edge) != null) commit(edge)
            if (turn == 0 || currentChapterIndex != chapter || currentPage == null) {
                reading.goToChapter(chapter)
            }
            check(currentChapterIndex == chapter)
            // An early SDK page is only a prefix. Never report a guessed page
            // count or commit a location until the chapter index is complete.
            while (currentChapterPending) delay(32)
            val count = checkNotNull(currentChapterPageCount)
            val pages = List(count) { i ->
                if (i % 64 == 63) yield()
                val page = checkNotNull(pageAt(PageTarget(chapter, i)))
                require(page.sourceText.isNotBlank() || page.images.isNotEmpty())
                page.sourceText
            }
            source = withContext(Dispatchers.Default) { FluxSource(data["fluxText"] as String, pages) }
            showPage(source.page(data.number("offset")))
        } else {
            if (!prepared || data["docKey"] != doc["docKey"] ||
                data["contentRevision"] != doc["contentRevision"]) return
            when (name) {
                "next", "previous" -> {
                    turns.advance { frame.turn?.expedite() }
                    val forward = name == "next"
                    val target = checkNotNull(currentPageIndex) + if (forward) 1 else -1
                    if (target !in 0 until source.count) {
                        val step = if (forward) 1 else -1
                        // Flutter may reject a boundary or choose a different
                        // engine. Never pin a chapter while awaiting its decision.
                        event("boundary", "direction" to step)
                        return
                    }
                    turn = if (forward) 1 else -1
                    showPage(target)
                }
                "goTo" -> {
                    require(data["section"] == doc["section"] && data["fragment"] == null)
                    showPage(source.page(data.number("offset")))
                }
                "page", "fraction" -> {
                    val target = if (name == "page") data.number("index") else
                        ((data["fraction"] as Number).toDouble() * (source.count - 1)).toInt()
                    showPage(target.coerceIn(0, source.count - 1))
                }
                "refresh" -> Unit
                else -> return
            }
        }
        paint(turn)
        if (!frames.constrained) warmNeighbors(sessionScope)
    }

    private fun EpubSession.showPage(index: Int) {
        if (currentPageIndex != index) commit(PageTarget(currentChapterIndex, index))
        check(currentPageIndex == index)
    }

    private fun EpubSession.neighbor(step: Int): PageTarget? {
        val index = checkNotNull(currentPageIndex) + step
        if (index in 0 until source.count) return PageTarget(currentChapterIndex, index)
        val path = sections[doc[if (step > 0) "nextDocKey" else "previousDocKey"]] ?: return null
        val chapter = metadata.chapters.indexOfFirst { it.path == path }
        if (chapter < 0 || abs(chapter - currentChapterIndex) != 1) return null
        return PageTarget(chapter, if (step > 0) 0 else null)
    }

    private fun rasterSize(page: ReaderPage) = frames.rasterSize(
        (page.viewportWidth * density).toInt(), (page.viewportHeight * density).toInt(),
    )

    private fun raster(page: ReaderPage, size: FluxFrames.RasterSize): Bitmap {
        val bitmap = Bitmap.createBitmap(size.width, size.height, Bitmap.Config.ARGB_8888)
        val canvas = android.graphics.Canvas(bitmap)
        canvas.scale(size.width.toFloat() / page.viewportWidth, size.height.toFloat() / page.viewportHeight)
        val palette = ReaderPaintPalette(Color(options.number("backgroundArgb")), Color(options.number("textArgb")))
        val paint = prepareReaderPagePaint(page, palette)
        CanvasDrawScope().draw(Density(1f), LayoutDirection.Ltr, Canvas(canvas),
            Size(page.viewportWidth.toFloat(), page.viewportHeight.toFloat())) {
            drawPaperPage(page, 0f, Offset.Zero, paint)
        }
        return bitmap
    }

    private fun EpubSession.paint(turn: Int) {
        val page = checkNotNull(currentPage)
        val index = checkNotNull(currentPageIndex)
        turns.finish()
        val before = frames.visible
        val size = rasterSize(page)
        val bitmap = frames.display(page, size.bytes) { raster(page, size) }
        image.setImageBitmap(bitmap)
        val style = options["animation"] as? String ?: "none"
        val duration = options.number("animationDurationMs").toLong().coerceIn(0, 2000)
        if (turn != 0) direction = turn
        if (turn != 0 && !frames.constrained && before != null && before !== bitmap &&
            style != "none" && duration > 0 && frame.isAttachedToWindow) {
            val overlay = ReaderEpubTurnView(image.context, before, turn, style, options.number("backgroundArgb"))
            frame.turn = overlay
            overlay.showTarget(bitmap, duration, turns.begin(duration))
        }
        offset = source.start(index)
        prepared = true
        event("position", "offset" to offset, "endOffset" to source.end(index),
            "pageIndex" to index, "pageCount" to source.count,
            "textLength" to source.length)
    }

    // Keep SDK reads and Compose paint on the session dispatcher. Yield
    // between rasters and never compete with an active turn animation.
    private fun EpubSession.warmNeighbors(sessionScope: CoroutineScope) {
        warming = sessionScope.launch {
            try {
                delay(32)
                turns.awaitIdle()
                val targets = listOfNotNull(neighbor(direction), neighbor(-direction))
                // With room for one neighbor, prefer the direction of travel.
                val slots = (frames.budget / rasterSize(checkNotNull(currentPage)).bytes - 1).coerceIn(0L, 2L).toInt()
                frames.retain(targets.take(slots).mapNotNull { pageAt(it) })
                for (target in targets.take(slots)) {
                    val origin = PageTarget(currentChapterIndex, checkNotNull(currentPageIndex))
                    val reserve = target.chapterIndex != origin.chapterIndex && pageAt(target) == null
                    withFluxPreview(
                        reserve = reserve,
                        prepare = { prepareTarget(target) },
                        release = {
                            if (this@warmNeighbors.isActive && currentChapterIndex == origin.chapterIndex &&
                                currentPageIndex == origin.pageIndex) prepareTarget(origin)
                        },
                    ) {
                        var retries = 0
                        while (pageAt(target) == null && !failed(target) && retries++ < 12) delay(48)
                        pageAt(target)?.let { page ->
                            val size = rasterSize(page)
                            frames.warm(page, size.bytes) { raster(page, size) }
                        }
                    }
                    delay(32)
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: OutOfMemoryError) {
                trim()
            } catch (_: Exception) {
                // A speculative miss must not displace the current page.
                frames.retain(emptyList())
            }
        }
    }

    private fun closeQueue() {
        queue.close()
        while (true) {
            val request = queue.tryReceive().getOrNull() ?: break
            request.result?.error("CLOSED", null, null)
        }
    }

    override fun getView(): ReaderEpubFrame = frame
    internal val cachedPages get() = frames.size
    internal val cacheHits get() = frames.hits
    internal val cachedBytes get() = frames.bytes
    internal val warmingPages get() = warming?.isActive == true
    override fun dispose() {
        channel.setMethodCallHandler(null)
        app.unregisterComponentCallbacks(pressure)
        scope.cancel()
        turns.finish()
        frames.clear()
        closeQueue()
        image.setImageDrawable(null)
        image.setOnTouchListener(null)
        image.setOnLongClickListener(null)
    }
}
