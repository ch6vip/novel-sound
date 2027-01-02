package com.fqapp.fqapp.readaloud

import java.io.File
import java.io.InputStream
import java.security.MessageDigest

/** Data-only checks. This code never defines an archive class in the host. */
internal object ReadAloudEffectSecurity {
    const val MAX_ARCHIVE_BYTES = 64 * 1024 * 1024
    const val MAX_EXPANDED_BYTES = 128 * 1024 * 1024
    const val MAX_ENTRIES = 4096
    private val digestPattern = Regex("[0-9a-f]{64}")
    private val entryPattern = Regex("(?:[A-Za-z_$][A-Za-z0-9_$]*\\.)+[A-Za-z_$][A-Za-z0-9_$]*")
    private val keyPattern = Regex("[a-zA-Z][a-zA-Z0-9_.-]{0,63}")

    fun requireDigest(value: String) { require(digestPattern.matches(value)) }

    fun requireEntryClass(value: String) {
        require(value.length <= 512 && entryPattern.matches(value))
        require(!value.startsWith("io.legado.effect.api.") && !value.startsWith("com.fqapp."))
    }

    fun archive(filesDirectory: File, path: String, digest: String): File {
        requireDigest(digest)
        require(path.length <= 4096 && File(path).isAbsolute)
        val files = filesDirectory.canonicalFile
        val root = File(files, "read-aloud-effects").canonicalFile
        require(root.toPath().startsWith(files.toPath()))
        val file = File(path).canonicalFile
        require(file.name == "package.zip" && file.parentFile?.parentFile == root)
        require(file.parentFile!!.name.endsWith("-${digest.take(16)}"))
        require(file.toPath().startsWith(root.toPath()))
        return file
    }

    fun approvalKey(file: File, digest: String): String = sha256(
        (file.path + "\n" + digest).toByteArray(Charsets.UTF_8),
    )

    fun values(raw: Any?): Map<String, String> {
        require(raw is Map<*, *> && raw.size <= 32)
        return raw.entries.associate { (key, value) ->
            require(key is String && keyPattern.matches(key))
            require(value is String && value.length <= 256)
            key to value
        }
    }

    fun sha256(bytes: ByteArray): String = hex(MessageDigest.getInstance("SHA-256").digest(bytes))

    fun digest(stream: InputStream, onBytes: ((ByteArray, Int) -> Unit)? = null): Pair<String, Int> {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(8192)
        var total = 0
        while (true) {
            val read = stream.read(buffer)
            if (read < 0) break
            require(total <= MAX_ARCHIVE_BYTES - read)
            total += read
            digest.update(buffer, 0, read)
            onBytes?.invoke(buffer, read)
        }
        require(total > 0)
        return hex(digest.digest()) to total
    }

    private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }
}
