package com.fqapp.fqapp

import java.io.File

/** A bounded, registered decoder input. Its duration stays unknown until EOF. */
internal interface NativeNarrationGrowingStream : AutoCloseable {
    val file: File
    val hasAudio: Boolean
    val failed: Boolean
    val byteCount: Long
    val durationMs: Long
    val mimeType: String?
    fun offer(bytes: ByteArray)
    fun finish()
    fun fail(message: String)
    fun readAt(position: Long, buffer: ByteArray, offset: Int, length: Int,
        cancelled: () -> Boolean = { false }): Int
    fun wakeReaders()
}
