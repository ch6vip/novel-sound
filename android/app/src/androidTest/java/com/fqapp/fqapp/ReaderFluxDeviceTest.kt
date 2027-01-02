package com.fqapp.fqapp

import android.content.Intent
import android.graphics.drawable.BitmapDrawable
import android.os.SystemClock
import android.util.Log
import android.widget.ImageView
import androidx.test.platform.app.InstrumentationRegistry
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import org.junit.Test
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.FutureTask
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/** Real Android fonts, SDK pagination, Canvas, and platform-channel codec. */
class ReaderFluxDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private fun <T> main(block: () -> T): T {
        val task = FutureTask { block() }
        instrumentation.runOnMainSync(task)
        return task.get()
    }

    @Test fun opensAndTurnsWithoutWebView() {
        val context = instrumentation.targetContext
        val folder = File(context.cacheDir, "flux-test").apply { mkdirs() }
        val file = File(folder, "source.epub")
        val lines = List(50) { "Paragraph $it contains text for the native reader." }
        ZipOutputStream(file.outputStream()).use { zip ->
            fun entry(name: String, text: String) {
                zip.putNextEntry(ZipEntry(name))
                zip.write(text.toByteArray())
                zip.closeEntry()
            }
            entry("mimetype", "application/epub+zip")
            entry("META-INF/container.xml", """<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
                <rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>""")
            entry("book.opf", """<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
                <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Book</dc:title>
                <dc:language>en</dc:language><dc:identifier id="id">test</dc:identifier></metadata>
                <manifest><item id="one" href="one.xhtml" media-type="application/xhtml+xml"/>
                <item id="two" href="two.xhtml" media-type="application/xhtml+xml"/></manifest>
                <spine><itemref idref="one"/><itemref idref="two"/></spine></package>""")
            entry("two.xhtml", """<html xmlns="http://www.w3.org/1999/xhtml"><head><title>End</title></head>
                <body><p>Last chapter.</p></body></html>""")
            entry("one.xhtml", """<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Book</title></head>
                <body>${lines.joinToString("") { "<p>$it</p>" }}</body></html>""")
        }
        val events = LinkedBlockingQueue<Map<*, *>>()
        val codec = StandardMethodCodec.INSTANCE
        var handler: BinaryMessenger.BinaryMessageHandler? = null
        var observeFrame: () -> Boolean = { false }
        val messenger = object : BinaryMessenger {
            override fun setMessageHandler(name: String, value: BinaryMessenger.BinaryMessageHandler?) {
                handler = value
            }
            override fun send(name: String, message: ByteBuffer?) = send(name, message, null)
            override fun send(name: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
                val buffer = checkNotNull(message)
                buffer.flip()
                val data = codec.decodeMethodCall(buffer).arguments as Map<*, *>
                events.add(data + ("animating" to observeFrame()))
            }
        }
        val doc = mapOf("docKey" to "test:one", "nextDocKey" to "test:two", "contentRevision" to 1, "section" to 0)
        val second = mapOf("docKey" to "test:two", "previousDocKey" to "test:one",
            "contentRevision" to 2, "section" to 1)
        val reader = main {
            ReaderFluxView(context, messenger, 42, doc + mapOf(
                "bookId" to "test",
                "sections" to listOf(mapOf("path" to "one.xhtml", "chapterId" to "one"),
                    mapOf("path" to "two.xhtml", "chapterId" to "two")),
                "fluxPath" to file.path,
                "options" to mapOf("fontSize" to 18, "width" to 320, "height" to 480,
                    "animation" to "slide", "animationDurationMs" to 300,
                    "backgroundArgb" to -1, "textArgb" to -16777216),
            ))
        }
        fun command(name: String, offset: Int = 0, end: Boolean = false,
                    expected: String = "position", invalid: Boolean = false): Map<*, *> {
            val started = SystemClock.elapsedRealtime()
            main {
                val text = if (invalid) "mismatch" else if (end) "Last chapter." else lines.joinToString("\n")
                val args = (if (end) second else doc) +
                    mapOf("name" to name, "offset" to offset, "fluxText" to text)
                val buffer = codec.encodeMethodCall(MethodCall("command", args))
                buffer.flip()
                checkNotNull(handler).onMessage(buffer) {}
            }
            val result = checkNotNull(events.poll(25, TimeUnit.SECONDS)) { "Timeout on $name" }
            check(result["type"] == expected) { result }
            Log.i("FluxPerf", "$name end=$end elapsedMs=${SystemClock.elapsedRealtime() - started} " +
                main { "pages=${reader.cachedPages} bytes=${reader.cachedBytes} hits=${reader.cacheHits}" })
            return result
        }
        val host = instrumentation.startActivitySync(
            Intent(context, FluxTestActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        )
        try {
            main {
                host.setContentView(reader.getView())
                observeFrame = { reader.getView().turn != null }
            }
            instrumentation.waitForIdleSync()
            check(main { reader.getView().isAttachedToWindow })
            val first = command("prepare")
            check(first["pageIndex"] == 0 && (first["pageCount"] as Int) > 1)
            main {
                val image = reader.getView().getChildAt(0) as ImageView
                val bitmap = (image.drawable as BitmapDrawable).bitmap
                check((0 until bitmap.height step 3).any { y ->
                    (0 until bitmap.width step 3).any { x -> bitmap.getPixel(x, y) != -1 }
                })
            }
            val deadline = SystemClock.elapsedRealtime() + 5000
            while (main { reader.cachedPages < 2 } && SystemClock.elapsedRealtime() < deadline) {
                SystemClock.sleep(32)
            }
            check(events.isEmpty())
            val next = command("next")
            check(next["animating"] == true)
            check(main { reader.cacheHits } == 1)
            check(next["pageIndex"] == 1 && next["offset"] == first["endOffset"])
            val reverse = command("previous")
            check(reverse["offset"] == 0 && reverse["animating"] == true)
            val target = ((next["offset"] as Int) + (next["endOffset"] as Int)) / 2
            val restored = command("prepare", target)
            check(restored["pageIndex"] == 1)
            check(target in (restored["offset"] as Int) until (restored["endOffset"] as Int))
            val last = command("prepare", -1)
            val warmDeadline = SystemClock.elapsedRealtime() + 5000
            while (main { reader.warmingPages } && SystemClock.elapsedRealtime() < warmDeadline) {
                SystemClock.sleep(32)
            }
            val hits = main { reader.cacheHits }
            check(events.isEmpty())
            check(command("next", expected = "boundary")["direction"] == 1)
            check(main { reader.cachedBytes > 0 })
            val crossed = command("prepare", end = true)
            check(crossed["docKey"] == "test:two" && crossed["animating"] == true)
            check(main { reader.cacheHits } == hits + 1)
            check(command("previous", end = true, expected = "boundary")["direction"] == -1)
            check(command("prepare", -1)["offset"] == last["offset"])
            check(main { reader.cacheHits } == hits + 2)
            command("prepare", expected = "error", invalid = true)
            check(main { reader.cachedBytes } == 0L)
        } finally {
            main {
                reader.dispose()
                host.finish()
                check(reader.cachedPages == 0 && reader.getView().turn == null)
            }
            folder.deleteRecursively()
        }
    }
}
