package com.fqapp.fqapp

import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.text.TextRunShaper
import android.os.Build
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer

// 小爱同学贡献的系统主题字体方案。直接读取系统排版器选中的字形字体，
// 不在通道上传递文件路径或文件描述符。
class SystemThemeFontPlugin : FlutterPlugin {
    private lateinit var channel: MethodChannel
    private var source: ByteBuffer? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val messenger = binding.binaryMessenger
        channel = MethodChannel(
            messenger, "fqapp/system_font", StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        )
        channel.setMethodCallHandler { call, result ->
            // The default background task queue is serial. Only one bounded
            // chunk crosses StandardMethodCodec at a time.
            when (call.method) {
                "open" -> {
                    source = runCatching { loadSystemFont() }.getOrNull()
                    result.success(source?.remaining())
                }
                "next" -> result.success(source?.let(::nextFontChunk))
                "close" -> {
                    source = null
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        source = null
    }

    private fun loadSystemFont(): ByteBuffer? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        val text = "系统主题字体"
        val paint = Paint().apply { typeface = Typeface.DEFAULT }
        val glyphs = TextRunShaper.shapeTextRun(
            text, 0, text.length, 0, text.length, 0f, 0f, false, paint,
        )
        if (glyphs.glyphCount() == 0) return null
        val font = glyphs.getFont(0)
        return openThemeFont(font.buffer, font.ttcIndex)
    }
}

// Flutter FontLoader cannot select a non-default face in a collection.
// Cap the allocation before copying from the native mapping into the channel.
internal const val MAX_THEME_FONT_BYTES = 24 * 1024 * 1024

internal const val THEME_FONT_CHUNK_BYTES = 256 * 1024

internal fun openThemeFont(buffer: ByteBuffer, index: Int): ByteBuffer? {
    if (index != 0 || buffer.capacity() !in 12..MAX_THEME_FONT_BYTES) return null
    return buffer.asReadOnlyBuffer().apply { clear() }
}

internal fun nextFontChunk(source: ByteBuffer): ByteArray? {
    if (!source.hasRemaining()) return null
    return ByteArray(minOf(source.remaining(), THEME_FONT_CHUNK_BYTES)).also { source.get(it) }
}
