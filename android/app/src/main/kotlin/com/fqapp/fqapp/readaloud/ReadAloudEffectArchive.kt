package com.fqapp.fqapp.readaloud

import io.legado.effect.api.EffectThemeAssets
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.FilterInputStream
import java.io.InputStream
import java.util.Collections
import java.util.zip.ZipInputStream

/** This ZIP/DEX inspection is used exclusively inside the isolated service. */
internal class ReadAloudEffectArchive(private val archive: ByteArray, entryClass: String) : EffectThemeAssets {
    val dex: List<ByteArray>
    private val descriptor: JSONObject

    init {
        require(archive.size in 1..ReadAloudEffectSecurity.MAX_ARCHIVE_BYTES)
        val names = mutableSetOf<String>()
        val code = linkedMapOf<String, ByteArray>()
        var manifest: ByteArray? = null
        var total = 0
        ZipInputStream(ByteArrayInputStream(archive)).use { zip ->
            while (true) {
                val entry = zip.nextEntry ?: break
                require(names.size < ReadAloudEffectSecurity.MAX_ENTRIES && names.add(entry.name))
                require(safePath(entry.name.removeSuffix("/")))
                if (entry.isDirectory) continue
                val isDex = Regex("classes(?:[0-9]+)?\\.dex").matches(entry.name)
                val retained = isDex || entry.name == "manifest.json"
                val limit = if (entry.name == "manifest.json") 256 * 1024 else ReadAloudEffectSecurity.MAX_ARCHIVE_BYTES
                val output = if (retained) ByteArrayOutputStream() else null
                val buffer = ByteArray(8192)
                var size = 0
                while (true) {
                    val count = zip.read(buffer)
                    if (count < 0) break
                    require(size <= limit - count && total <= ReadAloudEffectSecurity.MAX_EXPANDED_BYTES - count)
                    size += count
                    total += count
                    output?.write(buffer, 0, count)
                }
                if (isDex) code[entry.name] = output!!.toByteArray()
                if (entry.name == "manifest.json") manifest = output!!.toByteArray()
            }
        }
        val root = JSONObject(requireNotNull(manifest).toString(Charsets.UTF_8))
        require(root.getString("format") == "reading-ng-listening-effect" && root.getInt("version") == 2)
        descriptor = root.getJSONObject("theme").getJSONObject("effect")
        require(descriptor.getInt("apiVersion") == 1 && descriptor.getString("entryClass") == entryClass)
        val targets = descriptor.getJSONArray("targets")
        require(targets.length() == 1 && targets.getString(0) == "player")
        ReadAloudEffectDexInspector.validate(code, entryClass, "Lio/legado/effect/api/EffectThemePlugin;", "Lio/legado/effect/api/")
        dex = (1..code.size).map { index -> code.getValue(if (index == 1) "classes.dex" else "classes$index.dex") }
    }

    fun checkDevice(glesVersion: Int, lowRam: Boolean) {
        val required = descriptor.optInt("minGlesVersion", 0x30000)
        require(required == 0 || required in 0x20000..0x30002)
        require(glesVersion >= required)
        require(descriptor.optBoolean("lowRamAllowed", true) || !lowRam)
    }

    fun parameters(values: Map<String, String>): Map<String, String> {
        val schema = descriptor.optJSONArray("parameterSchema")
        val result = linkedMapOf<String, String>()
        require((schema?.length() ?: 0) <= 32)
        for (index in 0 until (schema?.length() ?: 0)) {
            val parameter = schema!!.getJSONObject(index)
            val key = parameter.getString("key")
            require(!result.containsKey(key))
            val value = values[key] ?: parameter.getString("defaultValue")
            require(value.length <= 256)
            when (parameter.getString("type")) {
                "range" -> {
                    val numeric = value.toDouble()
                    val minimum = parameter.getDouble("min")
                    val maximum = parameter.getDouble("max")
                    require(numeric.isFinite() && minimum.isFinite() && maximum.isFinite() && numeric >= minimum && numeric <= maximum)
                }
                "choice" -> {
                    val options = parameter.getJSONArray("options")
                    require(options.length() <= 32 && (0 until options.length()).any { options.getJSONObject(it).getString("value") == value })
                }
                "color" -> require(Regex("#(?:[0-9a-fA-F]{6}|[0-9a-fA-F]{8})").matches(value))
                "boolean" -> require(value == "true" || value == "false")
                else -> error("Unsupported parameter")
            }
            result[key] = value
        }
        require(values.keys.all { result.containsKey(it) })
        return Collections.unmodifiableMap(ReadAloudEffectSecurity.values(result))
    }

    override fun open(path: String): InputStream {
        require(safePath(path))
        val requested = "assets/$path"
        val zip = ZipInputStream(ByteArrayInputStream(archive))
        try {
            while (true) {
                val entry = zip.nextEntry ?: error("Asset unavailable")
                if (!entry.isDirectory && entry.name == requested) {
                    return object : FilterInputStream(zip) {
                        private var consumed = 0
                        private fun count(read: Int): Int {
                            if (read > 0) {
                                require(consumed <= ReadAloudEffectSecurity.MAX_ARCHIVE_BYTES - read)
                                consumed += read
                            }
                            return read
                        }
                        override fun read(): Int = super.read().also { if (it >= 0) count(1) }
                        override fun read(bytes: ByteArray, offset: Int, length: Int): Int = count(zip.read(bytes, offset, length))
                    }
                }
            }
        } catch (error: Throwable) {
            zip.close()
            throw error
        }
    }

    private fun safePath(path: String): Boolean = path.length in 1..4096 &&
        !path.startsWith('/') && !path.contains('\\') && !path.contains(':') && !path.contains('\u0000') &&
        path.split('/').all { it.isNotEmpty() && it != "." && it != ".." }
}
