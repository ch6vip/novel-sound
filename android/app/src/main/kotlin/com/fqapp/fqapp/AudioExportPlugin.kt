package com.fqapp.fqapp

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import androidx.annotation.Keep
import com.example.shortplay.CryptoNative
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/**
 * 听书明文导出通道（`fqapp/audio_export`）。
 *
 * 保存位置使用 SAF 目录树，不申请 MANAGE_EXTERNAL_STORAGE。只允许本机存储
 * Provider（内部存储/SD 卡），避免用户误选 Google Drive 等云盘，导致明文音频
 * 被同步上传。下载仍然先落应用私有的加密终稿，再由这里把 CENC 解密视图
 * 顺序写到目标 `.part`，成功后 rename 成 `.m4a`。导出路径为
 * `书名-音色/章节号 章节名.m4a`，文件夹名按 SAF 的字节上限裁剪。
 */
@Keep
class AudioExportPlugin : FlutterPlugin, ActivityAware,
    MethodChannel.MethodCallHandler, PluginRegistry.ActivityResultListener {
    private lateinit var appContext: Context
    private lateinit var channel: MethodChannel
    private var activityBinding: ActivityPluginBinding? = null
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private val nextRequest = AtomicInteger(43100)

    private data class Pending(val result: MethodChannel.Result, val requestCode: Int)

    @Volatile private var pending: Pending? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "fqapp/audio_export")
        channel.setMethodCallHandler(this)
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addActivityResultListener(this)
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivityForConfigChanges() {
        activityBinding?.removeActivityResultListener(this)
        activityBinding = null
    }

    override fun onDetachedFromActivity() {
        pending?.result?.error("EXPORT_CANCELLED", "目录选择已取消", null)
        pending = null
        onDetachedFromActivityForConfigChanges()
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        io.shutdownNow()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickDirectory" -> pickDirectory(result)
            "exportAudio" -> exportAudio(call, result)
            "deleteExport" -> deleteExport(call, result)
            "statExport" -> statExport(call, result)
            else -> result.notImplemented()
        }
    }

    private fun pickDirectory(result: MethodChannel.Result) {
        if (pending != null) {
            result.error("EXPORT_BUSY", "正在选择目录", null)
            return
        }
        val activity = activityBinding?.activity
        if (activity == null) {
            result.error("EXPORT_NO_ACTIVITY", "应用窗口不可用", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
            )
        }
        val request = Pending(result, nextRequest.getAndUpdate { if (it >= 43900) 43100 else it + 1 })
        pending = request
        try {
            activity.startActivityForResult(intent, request.requestCode)
        } catch (_: Exception) {
            pending = null
            result.error("EXPORT_PICKER_UNAVAILABLE", "无法打开系统目录选择器", null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        val request = pending ?: return false
        if (requestCode != request.requestCode) return false
        pending = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            request.result.success(null)
            return true
        }
        try {
            requireLocalTree(uri)
            val flags = data.flags and
                (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            appContext.contentResolver.takePersistableUriPermission(uri, flags)
            request.result.success(
                mapOf("uri" to uri.toString(), "label" to treeLabel(uri)),
            )
        } catch (error: Exception) {
            request.result.error("EXPORT_DIRECTORY", error.message ?: "保存目录不可用", null)
        }
        return true
    }

    private fun exportAudio(call: MethodCall, result: MethodChannel.Result) {
        val inputPath = call.argument<String>("inputPath").orEmpty()
        val tree = call.argument<String>("treeUri").orEmpty()
        val bookTitle = call.argument<String>("bookTitle").orEmpty()
        val toneName = call.argument<String>("toneName").orEmpty()
        val chapterTitle = call.argument<String>("chapterTitle").orEmpty()
        val chapterIndex = call.argument<Int>("chapterIndex") ?: 0
        val keyHex = call.argument<String>("keyHex").orEmpty()
        if (inputPath.isEmpty() || tree.isEmpty() || chapterIndex <= 0) {
            result.error("EXPORT_ARGUMENT", "导出参数不完整", null)
            return
        }
        io.execute {
            var answer: Map<String, Any?>? = null
            var failure: Exception? = null
            try {
                answer = export(
                    inputPath = inputPath,
                    treeUri = Uri.parse(tree),
                    bookTitle = bookTitle,
                    toneName = toneName,
                    chapterIndex = chapterIndex,
                    chapterTitle = chapterTitle,
                    keyHex = keyHex,
                )
            } catch (error: Exception) {
                failure = error
            }
            val completed = answer
            val error = failure
            main.post {
                if (error != null) {
                    result.error("EXPORT_FAILED", error.message ?: "导出明文音频失败", null)
                } else {
                    result.success(completed)
                }
            }
        }
    }

    private fun export(
        inputPath: String,
        treeUri: Uri,
        bookTitle: String,
        toneName: String,
        chapterIndex: Int,
        chapterTitle: String,
        keyHex: String,
    ): Map<String, Any?> {
        requireLocalTree(treeUri)
        val input = File(inputPath)
        if (!input.isFile || input.length() <= 0) throw IOException("加密音频临时文件不存在")
        val resolver = appContext.contentResolver
        val root = DocumentsContract.buildDocumentUriUsingTree(
            treeUri,
            DocumentsContract.getTreeDocumentId(treeUri),
        )
        val bookFolder = sanitize(bookTitle, "未命名书籍", MAX_FOLDER_PART_BYTES)
        val toneFolder = sanitize(toneName, "默认音色", MAX_FOLDER_PART_BYTES)
        val seriesFolder = sanitize(
            "$bookFolder-$toneFolder",
            "未命名书籍-默认音色",
            MAX_FOLDER_BYTES,
        )
        val seriesDir = ensureDirectory(root, treeUri, seriesFolder)
        val base = sanitize(
            "${chapterIndex.toString().padStart(3, '0')} $chapterTitle",
            "第${chapterIndex}章",
            MAX_FILE_BASE_BYTES,
        )
        val finalName = uniqueName(seriesDir, treeUri, "$base.m4a")
        val partName = "$finalName.part"
        findChild(seriesDir, treeUri, partName)?.let {
            DocumentsContract.deleteDocument(resolver, it)
        }
        val partUri = DocumentsContract.createDocument(resolver, seriesDir, "audio/mp4", partName)
            ?: throw IOException("无法在保存目录创建音频文件")
        var completed = false
        try {
            val bytes = if (keyHex.isBlank()) {
                copyPlain(input, partUri)
            } else {
                decryptExport(input, partUri, hexToBytes(keyHex))
            }
            val finalUri = DocumentsContract.renameDocument(resolver, partUri, finalName)
                ?: throw IOException("无法完成音频文件命名")
            completed = true
            scanIfLocal(finalUri)
            return mapOf(
                "uri" to finalUri.toString(),
                "label" to "$seriesFolder/$finalName",
                "bytes" to bytes,
            )
        } finally {
            if (!completed) {
                runCatching { DocumentsContract.deleteDocument(resolver, partUri) }
            }
        }
    }

    private fun copyPlain(input: File, target: Uri): Long {
        val output = appContext.contentResolver.openOutputStream(target, "w")
            ?: throw IOException("无法打开导出目标")
        output.use { stream ->
            FileInputStream(input).use { source ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val count = source.read(buffer)
                    if (count < 0) break
                    stream.write(buffer, 0, count)
                }
                stream.flush()
            }
        }
        return input.length()
    }

    private fun decryptExport(input: File, target: Uri, key: ByteArray): Long {
        val descriptor = appContext.contentResolver.openFileDescriptor(target, "w")
            ?: throw IOException("无法打开导出目标")
        val fd = try {
            descriptor.detachFd()
        } catch (error: Exception) {
            descriptor.close()
            throw error
        }
        // detachFd 之后 native 层拥有并关闭 fd，不能再由 Kotlin 侧 close。
        return CryptoNative.exportAudio(input.absolutePath, fd, key)
    }

    private fun deleteExport(call: MethodCall, result: MethodChannel.Result) {
        val uri = call.argument<String>("uri").orEmpty()
        if (uri.isEmpty()) {
            result.error("EXPORT_ARGUMENT", "缺少文件地址", null)
            return
        }
        io.execute {
            val deleted = runCatching {
                DocumentsContract.deleteDocument(appContext.contentResolver, Uri.parse(uri))
            }.getOrDefault(false)
            main.post { result.success(deleted) }
        }
    }

    private fun statExport(call: MethodCall, result: MethodChannel.Result) {
        val uri = call.argument<String>("uri").orEmpty()
        if (uri.isEmpty()) {
            result.error("EXPORT_ARGUMENT", "缺少文件地址", null)
            return
        }
        io.execute {
            val answer = runCatching {
                appContext.contentResolver.query(
                    Uri.parse(uri),
                    arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                        DocumentsContract.Document.COLUMN_SIZE),
                    null,
                    null,
                    null,
                )?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        mapOf("exists" to true, "bytes" to cursor.getLong(1))
                    } else {
                        mapOf("exists" to false, "bytes" to 0L)
                    }
                } ?: mapOf("exists" to false, "bytes" to 0L)
            }.getOrElse { mapOf("exists" to false, "bytes" to 0L) }
            main.post { result.success(answer) }
        }
    }

    private fun requireLocalTree(uri: Uri) {
        if (uri.scheme != "content" || !DocumentsContract.isTreeUri(uri)) {
            throw IOException("请选择本机存储目录")
        }
        if (uri.authority != "com.android.externalstorage.documents") {
            throw IOException("不能选择云盘或同步目录，请选择内部存储或 SD 卡")
        }
    }

    private fun treeLabel(uri: Uri): String {
        val id = DocumentsContract.getTreeDocumentId(uri)
        val split = id.indexOf(':')
        if (split < 0) return id
        val volume = id.substring(0, split)
        val relative = id.substring(split + 1)
        val name = if (volume == "primary") "内部存储" else "SD 卡"
        return if (relative.isEmpty()) name else "$name/$relative"
    }

    private fun ensureDirectory(parent: Uri, tree: Uri, name: String): Uri {
        findChild(parent, tree, name, directory = true)?.let { return it }
        return DocumentsContract.createDocument(
            appContext.contentResolver,
            parent,
            DocumentsContract.Document.MIME_TYPE_DIR,
            name,
        ) ?: throw IOException("无法创建目录 $name")
    }

    private fun uniqueName(parent: Uri, tree: Uri, wanted: String): String {
        if (findChild(parent, tree, wanted) == null) return wanted
        val dot = wanted.lastIndexOf('.')
        val stem = if (dot > 0) wanted.substring(0, dot) else wanted
        val extension = if (dot > 0) wanted.substring(dot) else ""
        for (index in 2..999) {
            val candidate = "$stem ($index)$extension"
            if (findChild(parent, tree, candidate) == null) return candidate
        }
        throw IOException("同名音频文件过多")
    }

    private fun findChild(parent: Uri, tree: Uri, name: String, directory: Boolean = false): Uri? {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(
            tree,
            DocumentsContract.getDocumentId(parent),
        )
        appContext.contentResolver.query(
            children,
            arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
            ),
            null,
            null,
            null,
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                if (cursor.getString(1) != name) continue
                if (directory && cursor.getString(2) != DocumentsContract.Document.MIME_TYPE_DIR) continue
                return DocumentsContract.buildDocumentUriUsingTree(tree, cursor.getString(0))
            }
        }
        return null
    }

    private fun scanIfLocal(uri: Uri) {
        val path = localPath(uri) ?: return
        runCatching {
            MediaScannerConnection.scanFile(appContext, arrayOf(path), arrayOf("audio/mp4"), null)
        }
    }

    private fun localPath(uri: Uri): String? {
        val id = DocumentsContract.getDocumentId(uri)
        val split = id.indexOf(':')
        if (split <= 0) return null
        val volume = id.substring(0, split)
        val relative = id.substring(split + 1)
        val base = when {
            volume == "primary" -> "/storage/emulated/0"
            volume.matches(Regex("[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}")) -> "/storage/$volume"
            else -> return null
        }
        return "$base/$relative"
    }

    private fun sanitize(
        raw: String,
        fallback: String,
        maxBytes: Int = MAX_FILE_BASE_BYTES,
    ): String {
        var name = raw.replace(Regex("[<>:\"/\\\\|?*\\x00-\\x1f]"), "_")
            .trim()
            .trim('.')
            .trim()
        if (name.isEmpty()) name = fallback
        if (RESERVED.contains(name.uppercase())) name = "_$name"
        // SAF 的 display name 有 255 字节限制；中文按 UTF-8 是 3 字节/字，
        // 不能只按字符数截。保留完整码点，避免切出半个 emoji/代理对。
        name = truncateUtf8(name, maxBytes).trim().trim('.')
        return name.ifEmpty { fallback }
    }

    private fun truncateUtf8(value: String, maxBytes: Int): String {
        if (value.toByteArray(Charsets.UTF_8).size <= maxBytes) return value
        var used = 0
        var index = 0
        val out = StringBuilder()
        while (index < value.length) {
            val codePoint = value.codePointAt(index)
            val chars = Character.charCount(codePoint)
            val piece = value.substring(index, index + chars)
            val bytes = piece.toByteArray(Charsets.UTF_8).size
            if (used + bytes > maxBytes) break
            out.append(piece)
            used += bytes
            index += chars
        }
        return out.toString()
    }

    private fun hexToBytes(hex: String): ByteArray {
        val clean = hex.trim()
        require(clean.length == 32) { "音频密钥格式不正确" }
        return ByteArray(16) { index ->
            clean.substring(index * 2, index * 2 + 2).toInt(16).toByte()
        }
    }

    companion object {
        private const val MAX_FOLDER_BYTES = 200
        private const val MAX_FOLDER_PART_BYTES = 200
        private const val MAX_FILE_BASE_BYTES = 220

        private val RESERVED = setOf(
            "CON", "PRN", "AUX", "NUL",
            "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
            "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
        )
    }
}
