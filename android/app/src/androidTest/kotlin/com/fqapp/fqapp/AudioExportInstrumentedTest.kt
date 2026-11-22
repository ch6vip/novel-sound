package com.fqapp.fqapp

import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.ParcelFileDescriptor
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.example.shortplay.CryptoNative
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * 设备端验证：真实 CENC 文件通过 JNI 交给 sp_export_to_fd，导出的文件必须
 * 保持原长度，并且能被系统 MediaExtractor 识别出音轨。
 */
@RunWith(AndroidJUnit4::class)
class AudioExportInstrumentedTest {
    private val key = byteArrayOf(
        0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77,
        0x88.toByte(), 0x99.toByte(), 0xaa.toByte(), 0xbb.toByte(),
        0xcc.toByte(), 0xdd.toByte(), 0xee.toByte(), 0xff.toByte(),
    )

    @Test
    fun nativeExportProducesPlayablePlainAudio() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val input = File(instrumentation.targetContext.cacheDir, "cenc-fixture.mp4")
        instrumentation.context.assets.open("test-cenc.mp4").use { source ->
            input.outputStream().use { sink -> source.copyTo(sink) }
        }

        val output = File(instrumentation.targetContext.cacheDir, "plain-fixture.m4a")
        if (output.exists()) output.delete()
        val descriptor = ParcelFileDescriptor.open(
            output,
            ParcelFileDescriptor.MODE_CREATE or
                ParcelFileDescriptor.MODE_WRITE_ONLY or
                ParcelFileDescriptor.MODE_TRUNCATE,
        )
        // native 层接管并关闭 fd，detach 后 Kotlin 侧不再 close。
        val fd = descriptor.detachFd()
        val written = CryptoNative.exportAudio(input.absolutePath, fd, key)

        assertTrue("export must write bytes", written > 0)
        assertEquals(input.length(), output.length())

        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(output.absolutePath)
            assertTrue("exported file must contain a track", extractor.trackCount > 0)
            val hasAudio = (0 until extractor.trackCount).any { index ->
                extractor.getTrackFormat(index)
                    .getString(MediaFormat.KEY_MIME)
                    ?.startsWith("audio/") == true
            }
            assertTrue("exported file must expose an audio track", hasAudio)
        } finally {
            extractor.release()
            input.delete()
            output.delete()
        }
    }
}
