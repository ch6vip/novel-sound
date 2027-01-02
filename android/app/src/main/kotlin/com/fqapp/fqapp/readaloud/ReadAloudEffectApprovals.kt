package com.fqapp.fqapp.readaloud

import android.content.Context
import android.os.ParcelFileDescriptor
import android.os.SharedMemory
import android.system.Os
import android.system.OsConstants
import java.io.File

internal class ReadAloudEffectApprovals(context: Context) {
    private val files = context.filesDir
    private val preferences = context.getSharedPreferences("read_aloud_effect_approvals", Context.MODE_PRIVATE)

    fun setApproved(path: String, digest: String, approved: Boolean): Boolean {
        val file = ReadAloudEffectSecurity.archive(files, path, digest)
        val key = ReadAloudEffectSecurity.approvalKey(file, digest)
        if (!approved) return preferences.edit().remove(key).commit()
        open(file).use { descriptor ->
            ParcelFileDescriptor.AutoCloseInputStream(descriptor).use { stream ->
                require(ReadAloudEffectSecurity.digest(stream).first == digest)
            }
        }
        require(file.setReadOnly())
        return preferences.edit().putBoolean(key, true).commit()
    }

    /** The host copies bytes directly into shared memory, with an 8 KiB buffer.
     * There is no untrusted ZIP or DEX parser on the host's rendering path. */
    fun snapshot(path: String, digest: String): SharedMemory {
        val file = ReadAloudEffectSecurity.archive(files, path, digest)
        require(preferences.getBoolean(ReadAloudEffectSecurity.approvalKey(file, digest), false))
        open(file).use { descriptor ->
            val length = descriptor.statSize
            require(length in 1..ReadAloudEffectSecurity.MAX_ARCHIVE_BYTES.toLong())
            val memory = SharedMemory.create("read-aloud-effect", length.toInt())
            try {
                val writable = memory.mapReadWrite()
                try {
                    ParcelFileDescriptor.AutoCloseInputStream(descriptor).use { stream ->
                        val (actual, bytes) = ReadAloudEffectSecurity.digest(stream) { buffer, count ->
                            require(writable.remaining() >= count)
                            writable.put(buffer, 0, count)
                        }
                        require(actual == digest && bytes.toLong() == length)
                    }
                } finally {
                    SharedMemory.unmap(writable)
                }
                require(memory.setProtect(OsConstants.PROT_READ))
                require(preferences.getBoolean(ReadAloudEffectSecurity.approvalKey(file, digest), false))
                return memory
            } catch (error: Throwable) {
                memory.close()
                throw error
            }
        }
    }

    private fun open(file: File): ParcelFileDescriptor {
        val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        try {
            require(OsConstants.S_ISREG(Os.fstat(descriptor.fileDescriptor).st_mode))
            // Check the opened object as well as the requested canonical path.
            require(File("/proc/self/fd/${descriptor.fd}").canonicalFile == file)
            require(descriptor.statSize in 1..ReadAloudEffectSecurity.MAX_ARCHIVE_BYTES.toLong())
            return descriptor
        } catch (error: Throwable) {
            descriptor.close()
            throw error
        }
    }
}
