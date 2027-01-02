package com.fqapp.fqapp

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.media.MediaCodecList
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Handler
import android.provider.DocumentsContract
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** SAF references retain read permission. This bridge never deletes a document. */
internal class ReadAloudMusicLibraryBridge(private val context: Context, private val main: Handler) :
    PluginRegistry.ActivityResultListener {
    private val resolver = context.contentResolver
    private val controls = Executors.newFixedThreadPool(2)
    private val enumerator = Executors.newSingleThreadExecutor()
    private val metadata = Executors.newFixedThreadPool(4)
    private val scans = ConcurrentHashMap<String, Scan>()
    private val cancelledBatches = ConcurrentHashMap.newKeySet<String>()
    private val referencesLock = Any()
    private var binding: ActivityPluginBinding? = null
    private var picker: MethodChannel.Result? = null
    private var pickingTree = false
    private var closed = false
    private val cache = object : LinkedHashMap<String, Map<String, Any?>>(64, .75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Map<String, Any?>>) = size > 512
    }

    private class Scan(val id: String, val root: Uri) {
        val stopped = AtomicBoolean(false)
        val batches = ArrayBlockingQueue<Map<String, Any?>>(4)
        @Volatile var finished = false
        @Volatile var scanned = 0
        @Volatile var checked = 0
        @Volatile var failures = 0
        @Volatile var error: String? = null
    }

    fun attach(next: ActivityPluginBinding) {
        detach(false)
        binding = next
        next.addActivityResultListener(this)
    }

    fun detach(cancelPicker: Boolean) {
        binding?.removeActivityResultListener(this)
        binding = null
        if (cancelPicker) {
            picker?.error("music_picker_cancelled", "文件选择已取消", null)
            picker = null
        }
    }

    fun close() {
        closed = true
        detach(true)
        scans.values.forEach { it.stopped.set(true) }
        controls.shutdownNow(); enumerator.shutdownNow(); metadata.shutdownNow()
    }

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (!call.method.startsWith("musicLibrary")) return false
        if (closed) { result.error("music_library_closed", "曲库已关闭", null); return true }
        try { when (call.method) {
            "musicLibraryPickDirectory", "musicLibraryPickFiles" -> pick(call.method.endsWith("Directory"), call.argument<Boolean>("multiple") == true, result)
            "musicLibraryScanStart" -> {
                scans.values.forEach { it.stopped.set(true) }
                scans.clear()
                val root = Uri.parse(call.argument<String>("rootUri").orEmpty())
                if (!hasGrant(root)) result.error("music_permission", "请重新选择并授权目录", null)
                else {
                    val scan = Scan(UUID.randomUUID().toString(), root)
                    scans[scan.id] = scan
                    enumerator.execute { scanDirectory(scan) }
                    result.success(scan.id)
                }
            }
            "musicLibraryScanStop" -> {
                scans[call.argument<String>("scanId")]?.stopped?.set(true)
                result.success(null)
            }
            "musicLibraryScanNext" -> io(result) {
                val id = call.argument<String>("scanId").orEmpty()
                val scan = scans[id] ?: error("扫描已结束")
                val batch = scan.batches.poll(300, TimeUnit.MILLISECONDS)
                val done = scan.finished && scan.batches.isEmpty()
                if (done) scans.remove(id)
                (batch ?: emptyMap()) + mapOf("done" to done, "stopped" to scan.stopped.get(),
                    "scanned" to scan.scanned, "checked" to scan.checked, "failures" to scan.failures, "error" to scan.error)
            }
            "musicLibraryInspect" -> io(result) {
                val source = call.argument<String>("source").orEmpty()
                val name = call.argument<String>("name").orEmpty()
                if (source.startsWith("content:")) inspectDocument(Uri.parse(source), call.argument<String>("rootUri").orEmpty())
                else {
                    val file = File(source).canonicalFile
                    require(file.parentFile == File(context.filesDir, "read-aloud-music").canonicalFile && file.isFile) { "音频副本不存在" }
                    inspect(source, name.ifBlank { file.name }, file.length(), file.lastModified(), "", "")
                }
            }
            // Bound hashing and metadata work together, leaving scan controls responsive.
            "musicLibraryRegisterReference" -> io(result, metadata) {
                val uri = Uri.parse(call.argument<String>("uri").orEmpty())
                val root = call.argument<String>("rootUri").orEmpty()
                val batch = call.argument<String>("batch").orEmpty()
                val row = inspectDocument(uri, root)
                require(row["supported"] == true) { row["reason"]?.toString() ?: "不支持此音频编码" }
                val before = properties(uri)
                val digest = MessageDigest.getInstance("SHA-256")
                var count = 0L
                resolver.openInputStream(uri)?.use { input ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        if (closed || batch in cancelledBatches || Thread.currentThread().isInterrupted) throw InterruptedException("已停止添加")
                        val n = input.read(buffer)
                        if (n < 0) break
                        if (n > 0) { digest.update(buffer, 0, n); count += n }
                    }
                } ?: error("无法读取音频，请重新授权")
                val after = properties(uri)
                if (closed || batch in cancelledBatches || Thread.currentThread().isInterrupted) throw InterruptedException("已停止添加")
                require(count > 0 && (before["size"] == null || before["size"] == count) &&
                    before["size"] == after["size"] && before["modifiedMs"] == after["modifiedMs"]) { "读取期间文件发生变化，请重试" }
                val hash = digest.digest().joinToString("") { "%02x".format(it.toInt() and 255) }
                val expected = call.argument<String>("expectedDigest")
                require(expected.isNullOrEmpty() || expected == hash) { "请选择原来的同一音频，文件内容不一致" }
                val replacement = call.argument<String>("replaceId")?.takeIf { it.isNotBlank() }
                val id = replacement ?: hash
                var reference: Map<String, Any?> = mapOf("uri" to uri.toString(), "rootUri" to root, "name" to row["name"],
                    "size" to count, "modifiedMs" to row["modifiedMs"], "digest" to hash)
                synchronized(referencesLock) {
                    val preferences = context.getSharedPreferences(PREFERENCES, 0)
                    val previous = preferences.getString("track:$id", null)
                    if (replacement == null && previous != null) {
                        val saved = JSONObject(previous)
                        reference = saved.keys().asSequence().associateWith { key -> saved.opt(key).takeUnless { it == JSONObject.NULL } }
                    } else {
                        require(preferences.edit().putString("track:$id", JSONObject(reference).toString()).commit()) { "无法保存音频引用" }
                    }
                }
                row + mapOf("id" to id, "bytes" to count, "path" to "", "reference" to reference)
            }
            "musicLibraryCancelBatch" -> {
                call.argument<String>("batch")?.let(cancelledBatches::add)
                result.success(null)
            }
            "musicLibraryFinishBatch" -> {
                call.argument<String>("batch")?.let(cancelledBatches::remove)
                result.success(null)
            }
            "musicLibraryRemoveReference" -> io(result) {
                require(context.getSharedPreferences(PREFERENCES, 0).edit().remove("track:${call.argument<String>("id")}").commit()) { "无法移除音频引用" }
                // A persisted tree can also be used by books and export. Keep
                // the app-wide grant, without touching the external document.
                null
            }
            "musicLibraryRestoreReference" -> io(result) {
                val id = call.argument<String>("id").orEmpty()
                val reference = call.argument<Map<String, Any?>>("reference")
                require(id.isNotBlank()) { "缺少曲目编号" }
                synchronized(referencesLock) {
                    val editor = context.getSharedPreferences(PREFERENCES, 0).edit()
                    if (reference == null) editor.remove("track:$id")
                    else {
                        require(reference["uri"].toString().startsWith("content:")) { "无效音频引用" }
                        editor.putString("track:$id", JSONObject(reference).toString())
                    }
                    require(editor.commit()) { "无法恢复原音频引用" }
                }
                null
            }
            else -> result.notImplemented()
        } } catch (error: Exception) { result.error("music_library_failed", error.message ?: "本地音乐处理失败", null) }
        return true
    }

    private fun io(
        result: MethodChannel.Result,
        executor: java.util.concurrent.Executor = controls,
        operation: () -> Any?,
    ) {
        executor.execute {
            try { val value = operation(); main.post { result.success(value) } }
            catch (error: Exception) { main.post { result.error(if (error is InterruptedException) "music_cancelled" else "music_library_failed",
                error.message ?: "本地音乐处理失败", null) } }
        }
    }

    private fun hasGrant(root: Uri): Boolean = root.scheme == "content" && runCatching {
        resolver.persistedUriPermissions.any { it.uri == root && it.isReadPermission }
    }.getOrDefault(false)

    private fun pick(tree: Boolean, multiple: Boolean, result: MethodChannel.Result) {
        if (picker != null) { result.error("music_picker_busy", "请完成当前文件选择", null); return }
        val activity = binding?.activity
        if (activity == null) { result.error("music_picker_unavailable", "请返回可见页面后重试", null); return }
        picker = result; pickingTree = tree
        val intent = Intent(if (tree) Intent.ACTION_OPEN_DOCUMENT_TREE else Intent.ACTION_OPEN_DOCUMENT)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        if (!tree) { intent.type = "audio/*"; intent.addCategory(Intent.CATEGORY_OPENABLE); intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, multiple) }
        try { activity.startActivityForResult(intent, REQUEST) }
        catch (_: Exception) { picker = null; result.error("music_picker_unavailable", "系统文件选择器不可用", null) }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val result = picker ?: return true
        picker = null
        if (resultCode != Activity.RESULT_OK || data == null) { result.success(null); return true }
        val tree = pickingTree
        val uris = linkedSetOf<Uri>()
        data.data?.let(uris::add)
        data.clipData?.let { clip -> for (i in 0 until clip.itemCount) uris += clip.getItemAt(i).uri }
        io(result) {
            val rows = uris.map { uri ->
                require(uri.scheme == "content") { "请选择系统文档中的音频或目录" }
                resolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                val document = if (tree) DocumentsContract.buildDocumentUriUsingTree(uri, DocumentsContract.getTreeDocumentId(uri)) else uri
                if (tree) properties(document) + mapOf("uri" to uri.toString(), "rootUri" to uri.toString())
                else inspectDocument(uri, uri.toString())
            }
            if (tree) rows.firstOrNull() else rows
        }
        return true
    }

    private fun properties(uri: Uri): Map<String, Any?> {
        val projection = arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME, DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED, DocumentsContract.Document.COLUMN_MIME_TYPE)
        return resolver.query(uri, projection, null, null, null)?.use { cursor ->
            require(cursor.moveToFirst()) { "音频已移动或权限失效，请重新定位" }
            fun text(column: String): String? = cursor.getColumnIndex(column).takeIf { it >= 0 }?.let { if (cursor.isNull(it)) null else cursor.getString(it) }
            fun number(column: String): Long? = cursor.getColumnIndex(column).takeIf { it >= 0 }?.let { if (cursor.isNull(it)) null else cursor.getLong(it) }
            mapOf("name" to text(projection[0]).orEmpty(), "size" to number(projection[1])?.takeIf { it >= 0 },
                "modifiedMs" to number(projection[2])?.takeIf { it > 0 }, "mime" to text(projection[3]).orEmpty())
        } ?: error("无法读取文件信息，请重新授权")
    }

    private fun inspectDocument(uri: Uri, root: String): Map<String, Any?> {
        require(canRead(context, root, uri.toString())) { "音频权限失效，请重新选择目录或文件" }
        val values = properties(uri)
        val key = "$uri|${values["name"]}|${values["size"]}|${values["modifiedMs"]}"
        if (values["size"] != null && values["modifiedMs"] != null) synchronized(cache) { cache[key]?.let { return it } }
        val row = inspect(uri.toString(), values["name"].toString(), values["size"] as Long?,
            values["modifiedMs"] as Long?, values["mime"].toString(), root)
        if (row["supported"] == true && values["size"] != null && values["modifiedMs"] != null) synchronized(cache) { cache[key] = row }
        return row
    }

    private fun inspect(source: String, name: String, size: Long?, modified: Long?, mime: String, root: String): Map<String, Any?> {
        val row = mutableMapOf<String, Any?>("uri" to source, "rootUri" to root, "name" to name,
            "title" to name.substringBeforeLast('.', name), "size" to size, "modifiedMs" to modified, "mime" to mime)
        val extractor = MediaExtractor()
        var duration: Long? = null
        try {
            if (source.startsWith("content:")) extractor.setDataSource(context, Uri.parse(source), null) else extractor.setDataSource(source)
            var audio = false
            for (i in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(i)
                val type = format.getString(MediaFormat.KEY_MIME).orEmpty()
                require(!type.startsWith("video/")) { "包含视频的文件不能加入本地音乐" }
                if (type.startsWith("audio/")) {
                    require(MediaCodecList(MediaCodecList.REGULAR_CODECS).findDecoderForFormat(format) != null) { "此设备不支持该音频编码" }
                    audio = true; row["mime"] = type
                    if (format.containsKey(MediaFormat.KEY_DURATION)) duration = (format.getLong(MediaFormat.KEY_DURATION) / 1000).takeIf { it > 0 }
                }
            }
            require(audio) { "文件中没有可播放的音轨" }
            row["supported"] = true
        } catch (error: Exception) {
            row["supported"] = false; row["reason"] = error.message ?: "无法检查音轨，请重新定位或导入副本"
            return row
        } finally { extractor.release() }
        val retriever = MediaMetadataRetriever()
        try {
            if (source.startsWith("content:")) retriever.setDataSource(context, Uri.parse(source)) else retriever.setDataSource(source)
            retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE)?.takeIf { it.isNotBlank() }?.let { row["title"] = it }
            row["artist"] = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ARTIST).orEmpty()
            row["album"] = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ALBUM).orEmpty()
            if (duration == null) duration = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()?.takeIf { it > 0 }
            retriever.embeddedPicture?.takeIf { it.size <= 512 * 1024 }?.let { bytes ->
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                if (bounds.outWidth in 1..4096 && bounds.outHeight in 1..4096) {
                    val directory = File(context.cacheDir, "read-aloud-music-art").apply { mkdirs() }
                    val key = MessageDigest.getInstance("SHA-256").digest("$source|$size|$modified".toByteArray())
                        .joinToString("") { "%02x".format(it.toInt() and 255) }
                    val file = File(directory, "$key.image")
                    if (!file.isFile) file.writeBytes(bytes)
                    directory.listFiles()?.takeIf { it.size > 512 }?.sortedBy { it.lastModified() }
                        ?.dropLast(512)?.forEach { it.delete() }
                    row["coverPath"] = file.path
                }
            }
        } catch (_: Exception) { /* Tags are optional after codec validation. */ }
        finally { retriever.release() }
        row["durationMs"] = duration
        return row
    }

    private fun scanDirectory(scan: Scan) {
        data class DirectoryNode(val id: String, val uri: String, val path: List<String>)
        val pending = ArrayDeque<Future<Map<String, Any?>>>()
        val batch = mutableListOf<Map<String, Any?>>()
        val folderBatch = mutableListOf<Map<String, Any?>>()
        fun flush() {
            if (batch.isEmpty() && folderBatch.isEmpty()) return
            val value = mapOf("items" to batch.toList(), "directories" to folderBatch.toList())
            batch.clear()
            folderBatch.clear()
            while (!scan.stopped.get() && !scan.batches.offer(value, 100, TimeUnit.MILLISECONDS)) { }
        }
        fun consume() {
            if (pending.isEmpty()) return
            val row = pending.removeFirst().get()
            scan.checked++
            if (row["supported"] != true) scan.failures++
            batch += row
            if (batch.size + folderBatch.size >= 20) flush()
        }
        try {
            val directories = ArrayDeque<DirectoryNode>()
            val seen = mutableSetOf<String>()
            val rootId = DocumentsContract.getTreeDocumentId(scan.root)
            seen += rootId
            directories += DirectoryNode(rootId, scan.root.toString(), emptyList())
            while (directories.isNotEmpty() && !scan.stopped.get()) {
                val directory = directories.removeFirst()
                val children = DocumentsContract.buildChildDocumentsUriUsingTree(scan.root, directory.id)
                val columns = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_MIME_TYPE)
                resolver.query(children, columns, null, null, null)?.use { cursor ->
                    while (!scan.stopped.get() && cursor.moveToNext()) {
                        val child = cursor.getString(0)
                        val name = cursor.getString(1).orEmpty()
                        val mime = cursor.getString(2).orEmpty()
                        if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                            if (seen.add(child)) {
                                val childUri = DocumentsContract.buildDocumentUriUsingTree(scan.root, child).toString()
                                val names = directory.path + name
                                directories += DirectoryNode(child, childUri, names)
                                folderBatch += mapOf("uri" to childUri, "parentUri" to directory.uri,
                                    "name" to name, "relativePath" to names)
                                if (batch.size + folderBatch.size >= 20) flush()
                            }
                        }
                        else if (mime.startsWith("audio/") || name.substringAfterLast('.', "").lowercase() in EXTENSIONS) {
                            scan.scanned++
                            val uri = DocumentsContract.buildDocumentUriUsingTree(scan.root, child)
                            pending += metadata.submit<Map<String, Any?>> {
                                val placement = mapOf("directoryUri" to directory.uri, "relativePath" to (directory.path + name))
                                try { inspectDocument(uri, scan.root.toString()) + placement }
                                catch (error: Exception) { mapOf("uri" to uri.toString(), "rootUri" to scan.root.toString(), "name" to name,
                                    "title" to name, "supported" to false, "reason" to (error.message ?: "无法读取音频")) + placement }
                            }
                            if (pending.size >= 8) consume()
                        }
                    }
                }
                flush()
            }
            while (pending.isNotEmpty() && !scan.stopped.get()) consume()
            flush()
        } catch (error: Exception) { if (!scan.stopped.get()) scan.error = error.message ?: "目录扫描失败" }
        finally {
            pending.forEach { it.cancel(true) }
            scan.finished = true
        }
    }

    companion object {
        private const val REQUEST = 57341
        private const val PREFERENCES = "read_aloud_music_references_v1"
        private val EXTENSIONS = setOf("mp3", "aac", "m4a", "flac", "wav", "ogg", "oga", "opus", "amr", "3gp")
        fun canRead(context: Context, root: String, source: String): Boolean = runCatching {
            val uri = Uri.parse(source)
            uri.scheme == "content" && (source == root || source.startsWith("$root/")) &&
                context.contentResolver.persistedUriPermissions.any { it.isReadPermission && it.uri.toString() == root }
        }.getOrDefault(false)
        fun isRegistered(context: Context, id: String, uri: String): Boolean = runCatching {
            val raw = context.getSharedPreferences(PREFERENCES, 0).getString("track:$id", null) ?: return false
            val reference = JSONObject(raw)
            if (reference.optString("uri") != uri) return false
            val root = reference.getString("rootUri")
            context.contentResolver.persistedUriPermissions.any { it.isReadPermission && it.uri.toString() == root }
        }.getOrDefault(false)

        fun retainsRoot(context: Context, root: String): Boolean =
            context.getSharedPreferences(PREFERENCES, 0).all.any { (key, value) ->
                key.startsWith("track:") && value is String && runCatching {
                    JSONObject(value).optString("rootUri") == root
                }.getOrDefault(false)
            }
    }
}
