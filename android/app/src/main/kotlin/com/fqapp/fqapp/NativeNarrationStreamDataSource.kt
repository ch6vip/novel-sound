package com.fqapp.fqapp

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DataSource
import androidx.media3.common.MediaItem
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.extractor.Extractor
import androidx.media3.extractor.ExtractorsFactory
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean

/** Uses the same Media3 renderer/effects/audio-focus policy as cached audio. */
@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
internal class NativeNarrationStreamDataSource(private val stream: NativeNarrationGrowingStream) : BaseDataSource(false) {
    private val closed = AtomicBoolean(true)
    private var position = 0L
    private var remaining = C.LENGTH_UNSET.toLong()
    private var uri: Uri? = null

    override fun open(dataSpec: DataSpec): Long {
        transferInitializing(dataSpec)
        position = dataSpec.position
        remaining = dataSpec.length
        uri = dataSpec.uri
        closed.set(false)
        transferStarted(dataSpec)
        return remaining
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0
        if (remaining == 0L) return C.RESULT_END_OF_INPUT
        val requested = if (remaining < 0) length else minOf(length.toLong(), remaining).toInt()
        val count = stream.readAt(position, buffer, offset, requested) { closed.get() }
        if (count > 0) {
            position += count
            if (remaining >= 0) remaining -= count
            bytesTransferred(count)
        }
        return count
    }

    override fun getUri(): Uri? = uri
    override fun close() {
        if (!closed.getAndSet(true)) {
            stream.wakeReaders()
            uri = null
            transferEnded()
        }
    }
}

@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
internal fun nativeNarrationStreamingSource(file: File, stream: NativeNarrationGrowingStream): ProgressiveMediaSource {
    val dataSource = DataSource.Factory { NativeNarrationStreamDataSource(stream) }
    val factory = if (stream.mimeType == "audio/flac") {
        ProgressiveMediaSource.Factory(dataSource, ExtractorsFactory {
            arrayOf<Extractor>(NativeNarrationFlacExtractor(stream))
        })
    } else ProgressiveMediaSource.Factory(dataSource)
    return factory.createMediaSource(MediaItem.Builder().setUri(Uri.fromFile(file)).setMimeType(stream.mimeType).build())
}
