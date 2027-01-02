package com.fqapp.fqapp

import android.graphics.drawable.BitmapDrawable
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
                <manifest><item id="one" href="one.xhtml" media-type="application/xhtml+xml"/></manifest>
                <spine><itemref idref="one"/></spine></package>""")
            entry("one.xhtml", """<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Book</title></head>
                <body>${lines.joinToString("") { "<p>$it</p>" }}</body></html>""")
        }
        val events = LinkedBlockingQueue<Map<*, *>>()
        val codec = StandardMethodCodec.INSTANCE
        var handler: BinaryMessenger.BinaryMessageHandler? = null
        val messenger = object : BinaryMessenger {
            override fun setMessageHandler(name: String, value: BinaryMessenger.BinaryMessageHandler?) {
                handler = value
            }
            override fun send(name: String, message: ByteBuffer?) = send(name, message, null)
            override fun send(name: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
                val buffer = checkNotNull(message)
                buffer.flip()
                events.add(codec.decodeMethodCall(buffer).arguments as Map<*, *>)
            }
        }
        val doc = mapOf("docKey" to "test", "contentRevision" to 1, "section" to 0)
        val reader = main {
            ReaderFluxView(context, messenger, 42, doc + mapOf(
                "sections" to listOf(mapOf("path" to "one.xhtml")),
                "fluxPath" to file.path,
                "options" to mapOf("fontSize" to 18, "width" to 320, "height" to 480,
                    "backgroundArgb" to -1, "textArgb" to -16777216),
            ))
        }
        fun command(name: String, offset: Int = 0): Map<*, *> {
            main {
                val args = doc + mapOf("name" to name, "offset" to offset, "fluxText" to lines.joinToString("\n"))
                val buffer = codec.encodeMethodCall(MethodCall("command", args))
                buffer.flip()
                checkNotNull(handler).onMessage(buffer) {}
            }
            val result = checkNotNull(events.poll(25, TimeUnit.SECONDS)) { "Timeout on $name" }
            check(result["type"] == "position") { result }
            return result
        }
        try {
            val first = command("prepare")
            check(first["pageIndex"] == 0 && (first["pageCount"] as Int) > 1)
            main {
                val bitmap = (reader.getView().drawable as BitmapDrawable).bitmap
                check((0 until bitmap.height step 3).any { y ->
                    (0 until bitmap.width step 3).any { x -> bitmap.getPixel(x, y) != -1 }
                })
            }
            val next = command("next")
            check(next["pageIndex"] == 1 && next["offset"] == first["endOffset"])
            check(command("previous")["offset"] == 0)
            val target = ((next["offset"] as Int) + (next["endOffset"] as Int)) / 2
            val restored = command("prepare", target)
            check(restored["pageIndex"] == 1)
            check(target in (restored["offset"] as Int) until (restored["endOffset"] as Int))
        } finally {
            main { reader.dispose() }
            folder.deleteRecursively()
        }
    }
}
