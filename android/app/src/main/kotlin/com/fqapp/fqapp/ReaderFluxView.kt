package com.fqapp.fqapp

import android.content.Context
import android.graphics.Bitmap
import android.view.MotionEvent
import android.view.ViewConfiguration
import android.widget.ImageView
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Canvas
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.CanvasDrawScope
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import dev.epubflux.engine.*
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import okio.Path.Companion.toPath
import java.io.File
import kotlin.math.abs

/** One scoped book per platform view. Serialize SDK access on the UI dispatcher.
 * Only the rendered bitmap escapes the SDK's page lifetime. */
internal class ReaderFluxView(
    context: Context, messenger: BinaryMessenger, id: Int, args: Map<*, *>,
) : PlatformView {
    private val view = ImageView(context)
    private val channel = MethodChannel(messenger, "fqapp/reader_epub/$id")
    private val scope = MainScope()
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
    private var startX = 0f
    private var startY = 0f

    init {
        view.scaleType = ImageView.ScaleType.FIT_XY
        val slop = ViewConfiguration.get(context).scaledTouchSlop
        view.setOnTouchListener { _, e ->
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> { startX = e.x; startY = e.y }
                MotionEvent.ACTION_UP -> if (prepared && !failed) {
                    val dx = e.x - startX
                    val dy = e.y - startY
                    if (abs(dx) <= slop && abs(dy) <= slop) {
                        event("tap", "x" to e.x / density, "y" to e.y / density, "sourceOffset" to offset)
                    } else if (abs(dx) > abs(dy) && abs(dx) > slop) {
                        queue.trySend(Request(doc + mapOf<Any?, Any?>("name" to if (dx < 0) "next" else "previous"), null))
                    }
                }
            }
            true
        }
        channel.setMethodCallHandler { call, result ->
            val data = call.arguments as? Map<*, *>
            when {
                failed -> result.error("CLOSED", "EpubFlux 已关闭", null)
                data == null -> result.notImplemented()
                call.method == "apply" -> {
                    options = data
                    result.success(null)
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
                val images = EpubImageOptions(sources = EpubImageSources(remote = EpubRemoteMode.Disabled))
                androidEpubFlux(context).withImages(images).withBook(path) { session ->
                    for (request in queue) {
                        try {
                            withTimeout(15000) { session.execute(request.data) }
                            request.result?.success(null)
                        } catch (error: Throwable) {
                            request.result?.error("CLOSED", "EpubFlux 排版已终止", null)
                            throw error
                        }
                    }
                }
            } catch (error: Throwable) {
                if (error is VirtualMachineError) throw error
                if (scope.isActive) {
                    failed = true
                    event("error", "message" to "EpubFlux 无法显示此章节")
                }
            } finally {
                closeQueue()
            }
        }
    }

    private fun event(type: String, vararg values: Pair<String, Any?>) {
        channel.invokeMethod("event", mapOf("type" to type, "docKey" to doc["docKey"],
            "contentRevision" to doc["contentRevision"], "section" to doc["section"], *values))
    }

    private fun Map<*, *>.number(key: String) = (get(key) as? Number)?.toInt() ?: 0

    private suspend fun EpubSession.execute(data: Map<*, *>) {
        val name = data["name"]
        if (name == "prepare") {
            doc = data
            prepared = false
            source = FluxSource(data["fluxText"] as String)
            val path = paths[data.number("section")]
            val chapter = metadata.chapters.indexOfFirst { it.path == path }
            require(chapter >= 0)
            reading.layout(options.number("width"), options.number("height"),
                (options["fontSize"] as Number).toFloat(), density)
            reading.goToChapter(chapter)
            seek(data.number("offset"))
        } else {
            if (!prepared || data["docKey"] != doc["docKey"] ||
                data["contentRevision"] != doc["contentRevision"]) return
            when (name) {
                "next", "previous" -> {
                    val forward = name == "next"
                    if (!step(forward)) {
                        event("boundary", "direction" to if (forward) 1 else -1)
                        return
                    }
                }
                "goTo" -> {
                    require(data["section"] == doc["section"] && data["fragment"] == null)
                    seek(data.number("offset"))
                }
                "page", "fraction" -> {
                    val target = if (name == "page") data.number("index") else
                        ((data["fraction"] as Number).toDouble() * ((currentChapterPageCount ?: 1) - 1)).toInt()
                    while (target != currentPageIndex && step(target > currentPageIndex!!)) yield()
                }
                "refresh" -> Unit
                else -> return
            }
        }
        paint()
    }

    private suspend fun EpubSession.step(forward: Boolean) =
        reading.turnPageWithPreview(forward) { it.chapterIndex == currentChapterIndex }

    private fun EpubSession.range(): IntRange {
        val page = checkNotNull(reading.currentPage).data
        require(page.sourceText.isNotBlank() || page.images.isNotEmpty() || page.backgrounds.isNotEmpty())
        return source.locate(page.sourceText, page.firstOffset)
    }

    private suspend fun EpubSession.seek(target: Int) {
        if (target < 0) {
            while (step(true)) yield()
            return
        }
        while (target < range().first && step(false)) yield()
        while (target > range().last && step(true)) yield()
    }

    private fun EpubSession.paint() {
        val page = checkNotNull(reading.currentPage).data
        val bounds = range()
        val index = checkNotNull(currentPageIndex)
        offset = if (index == 0) 0 else bounds.first
        val width = (page.width * density).toInt()
        val height = (page.height * density).toInt()
        require(width.toLong() * height in 1..16000000L)
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val canvas = android.graphics.Canvas(bitmap)
        canvas.scale(density, density)
        val palette = EpubPalette(Color(options.number("backgroundArgb")), Color(options.number("textArgb")))
        val frame = page.preparePaint(palette)
        CanvasDrawScope().draw(Density(1f), LayoutDirection.Ltr, Canvas(canvas),
            Size(page.width.toFloat(), page.height.toFloat())) { frame.draw(this) }
        view.setImageBitmap(bitmap)
        prepared = true
        event("position", "offset" to offset, "endOffset" to bounds.last + 1,
            "pageIndex" to index, "pageCount" to (currentChapterPageCount ?: (index + 2)),
            "textLength" to source.text.length)
    }

    private fun closeQueue() {
        queue.close()
        while (true) {
            val request = queue.tryReceive().getOrNull() ?: break
            request.result?.error("CLOSED", null, null)
        }
    }

    override fun getView() = view
    override fun dispose() {
        channel.setMethodCallHandler(null)
        scope.cancel()
        closeQueue()
        view.setImageDrawable(null)
        view.setOnTouchListener(null)
    }
}
