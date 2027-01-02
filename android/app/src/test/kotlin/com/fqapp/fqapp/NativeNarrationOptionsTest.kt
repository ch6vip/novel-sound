package com.fqapp.fqapp

import org.json.JSONObject
import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationOptionsTest {
    @Test fun legacyPlansHaveSafeDefaultsAndFiveGiBCache() {
        val defaults = NativeNarrationOptions.fromJson(null)
        assertEquals(5L * 1024 * 1024 * 1024, defaults.cacheBytes)
        assertFalse(defaults.ignoreAudioFocus)
        assertFalse(defaults.pauseOnCall)
        assertFalse(defaults.wakeLock)
        assertFalse(defaults.mediaButtonParagraph)
        assertTrue(defaults.thoughtEnabled)
        assertEquals(NativeNarrationMixSettings(), defaults.mix)
    }

    @Test fun snapshotRoundTripPreservesEveryIndependentOption() {
        val value = NativeNarrationOptions(7L * 1024 * 1024 * 1024,
            ignoreAudioFocus = true, pauseOnCall = true, wakeLock = true,
            mediaButtonParagraph = true, thoughtEnabled = false)
        assertEquals(value, NativeNarrationOptions.fromJson(JSONObject(value.toJson().toString())))
        assertEquals(1024L * 1024 * 1024,
            NativeNarrationOptions.fromJson(JSONObject().put("cacheBytes", -1)).cacheBytes)
    }

    @Test fun phoneAndFocusMustBothClearBeforeAutomaticResume() {
        val state = NativeNarrationInterruptions()
        state.pause("focus", true)
        state.pause("phone", false)
        assertFalse(state.resume("focus"))
        assertTrue(state.blocked)
        assertTrue(state.resume("phone"))
        assertFalse(state.resume("phone"))
        assertFalse(state.blocked)
    }

    @Test fun manualPauseDuringACallCannotBeUndoneByCallIdle() {
        val state = NativeNarrationInterruptions()
        state.pause("phone", true)
        state.manualPause()
        assertTrue(state.blocked)
        assertFalse(state.resume("phone"))
        state.pause("phone", false)
        assertFalse(state.resume("phone"))
    }

    @Test fun auxiliaryMixRoundTripPreservesLocalOrderAndEverySetting() {
        val mix = NativeNarrationMixSettings(
            score = "dawn", effect = "rain", musicVolume = .31f, effectVolume = .12f,
            musicMode = "shuffle", localEnabled = true, localIndex = 2,
            localQueue = listOf(
                NativeNarrationMixTrack("/data/user/0/com.fqapp.fqapp/files/read-aloud-music/one.m4a", "one"),
                NativeNarrationMixTrack(),
                NativeNarrationMixTrack("content://documents/tree/music/document/track%3Aone", "reference-one"),
            ),
        )
        val options = NativeNarrationOptions(readByPage = true, mix = mix)
        val serialized = JSONObject(options.toJson().toString())
        assertEquals(options, NativeNarrationOptions.fromJson(serialized))
        val queue = serialized.getJSONObject("mix").getJSONArray("localQueue")
        assertEquals(3, queue.length())
        assertEquals(0, queue.getJSONObject(1).length())
        assertEquals(setOf("path", "id"), queue.getJSONObject(2).keys().asSequence().toSet())
    }

    @Test fun malformedMixDoesNotDiscardSpeechSettingsOrThrow() {
        for (raw in listOf(JSONObject.NULL, "invalid", 3, true, JSONArray())) {
            val options = NativeNarrationOptions.fromJson(JSONObject()
                .put("mix", raw).put("readByPage", true).put("thoughtEnabled", false))
            assertEquals(NativeNarrationMixSettings(), options.mix)
            assertTrue(options.readByPage)
            assertFalse(options.thoughtEnabled)
        }
    }

    @Test fun unsupportedMixValuesUseDefaultsAndFiniteGainLimits() {
        val raw = JSONObject().put("score", "url:https://example.org/music")
            .put("effect", JSONObject()).put("musicMode", "unknown")
            .put("musicVolume", -4).put("effectVolume", 10).put("localEnabled", "true")
        val mix = NativeNarrationMixSettings.fromJson(raw)
        assertEquals("off", mix.score)
        assertEquals("off", mix.effect)
        assertEquals("list", mix.musicMode)
        assertEquals(0f, mix.musicVolume, 0f)
        assertEquals(.6f, mix.effectVolume, 0f)
        assertFalse(mix.localEnabled)
        val invalid = NativeNarrationMixSettings.fromJson(JSONObject()
            .put("musicVolume", "NaN").put("effectVolume", JSONArray()))
        assertEquals(.22f, invalid.musicVolume, 0f)
        assertEquals(.16f, invalid.effectVolume, 0f)
        val direct = NativeNarrationMixSettings(score = "unknown", effect = "unknown", musicMode = "unknown",
            musicVolume = Float.NaN, effectVolume = Float.POSITIVE_INFINITY)
        assertEquals(NativeNarrationMixSettings(), NativeNarrationMixSettings.fromJson(direct.toJson()))
    }

    @Test fun invalidIndexesNeverSelectAnotherAvailableTrack() {
        val queue = JSONArray().put(JSONObject().put("path", "/private/one.m4a").put("id", "one"))
        for (index in listOf(-2, 1.5, "0", JSONObject.NULL, Long.MAX_VALUE)) {
            val mix = NativeNarrationMixSettings.fromJson(JSONObject()
                .put("localIndex", index).put("localEnabled", true).put("localQueue", queue))
            assertEquals(-1, mix.localIndex)
            assertTrue(mix.localEnabled)
            assertNull(mix.localQueue.getOrNull(mix.localIndex))
        }
        val outOfRange = NativeNarrationMixSettings.fromJson(JSONObject()
            .put("localIndex", 8).put("localEnabled", true).put("localQueue", queue))
        assertEquals(8, outOfRange.localIndex)
        assertNull(outOfRange.localQueue.getOrNull(outOfRange.localIndex))
    }

    @Test fun networkCredentialsAndUnknownTrackFieldsBecomeEmptyPlaceholders() {
        val queue = JSONArray()
        val invalidPaths = listOf(
            "https://example.org/music.mp3?token=private", "HTTP://user:password@example.org/a",
            "ftp://example.org/music.mp3", "file:///private/music.m4a", "//example.org/music",
            "relative/music.m4a", "content://documents/track?token=private", "content://documents/track#private",
            "content://user:password@documents/track", "content:///track", "content://documents",
            "/private/invalid\u0000.m4a",
        )
        invalidPaths.forEach { queue.put(JSONObject().put("path", it).put("id", "rejected")) }
        queue.put(JSONObject().put("path", "/private/one.m4a").put("id", "one")
            .put("headers", JSONObject().put("Authorization", "Bearer private")))
        queue.put(JSONObject().put("path", "/private/one.m4a").put("id", "one").put("url", "https://example.org"))
        queue.put(JSONObject().put("path", "/private/one.m4a").put("id", "https://example.org/?token=private"))
        queue.put(JSONObject().put("path", 42).put("id", "wrong-type"))
        queue.put(JSONObject().put("path", "/private/one.m4a").put("id", JSONObject()))
        queue.put(JSONObject().put("path", "/private/final.m4a").put("id", "final"))
        val mix = NativeNarrationMixSettings.fromJson(JSONObject().put("localQueue", queue)
            .put("localIndex", 4).put("localEnabled", true).put("effect", "rain")
            .put("headers", JSONObject().put("Authorization", "Bearer private")))
        assertEquals(queue.length(), mix.localQueue.size)
        assertTrue(mix.localQueue.dropLast(1).all { it == NativeNarrationMixTrack() })
        assertEquals("final", mix.localQueue.last().id)
        assertEquals(4, mix.localIndex)
        assertTrue(mix.localEnabled)
        assertEquals("rain", mix.effect)
        val encoded = mix.toJson().toString()
        for (secret in listOf("https:", "HTTP:", "Authorization", "headers", "token=", "password")) {
            assertFalse(encoded.contains(secret))
        }
    }

    @Test fun queueParsingKeepsMalformedItemPositions() {
        val raw = JSONObject().put("localEnabled", true).put("localIndex", 2).put("localQueue", JSONArray()
            .put(JSONObject.NULL).put("not an object").put(JSONObject())
            .put(JSONObject().put("path", "content://documents/track%3Aone").put("id", "reference")))
        val mix = NativeNarrationMixSettings.fromJson(raw)
        assertEquals(4, mix.localQueue.size)
        assertEquals(2, mix.localIndex)
        assertEquals(NativeNarrationMixTrack(), mix.localQueue[2])
        assertEquals("reference", mix.localQueue[3].id)
        assertEquals(mix, NativeNarrationMixSettings.fromJson(JSONObject(mix.toJson().toString())))
    }

    @Test fun excessiveQueueLengthIsBoundedWithoutClampingItsSelectedIndex() {
        val queue = JSONArray()
        repeat(NativeNarrationMixSettings.MAX_TRACKS + 2) { index ->
            queue.put(JSONObject().put("path", "/private/$index.m4a").put("id", "$index"))
        }
        val mix = NativeNarrationMixSettings.fromJson(JSONObject()
            .put("localQueue", queue).put("localIndex", NativeNarrationMixSettings.MAX_TRACKS + 1)
            .put("localEnabled", true).put("effect", "rain"))
        assertEquals(NativeNarrationMixSettings.MAX_TRACKS, mix.localQueue.size)
        assertEquals(NativeNarrationMixSettings.MAX_TRACKS + 1, mix.localIndex)
        assertTrue(mix.localEnabled)
        assertNull(mix.localQueue.getOrNull(mix.localIndex))
        assertEquals("rain", mix.effect)
    }

    @Test fun queueByteBudgetIncludesUnicodeAndJsonEncodingAndRetainsEmptySlots() {
        val queue = JSONArray()
        repeat(100) { index ->
            queue.put(JSONObject().put("path", "/private/" + "中文".repeat(1900) + "/$index.m4a")
                .put("id", "$index"))
        }
        val mix = NativeNarrationMixSettings.fromJson(JSONObject().put("localQueue", queue).put("localIndex", 99))
        assertEquals(100, mix.localQueue.size)
        assertEquals(99, mix.localIndex)
        assertTrue(mix.localQueue.first().path.isNotEmpty())
        assertEquals(NativeNarrationMixTrack(), mix.localQueue.last())
        val encoded = mix.toJson().getJSONArray("localQueue").toString()
        assertTrue(encoded.toByteArray(Charsets.UTF_8).size <= NativeNarrationMixSettings.MAX_QUEUE_BYTES)
        assertEquals(mix, NativeNarrationMixSettings.fromJson(mix.toJson()))
    }

    @Test fun directConstructionCannotSerializeOversizedOrUnsafeTracks() {
        val mix = NativeNarrationMixSettings(localEnabled = true, localIndex = -200, localQueue = listOf(
            NativeNarrationMixTrack("/private/" + "x".repeat(8192), "oversized-path"),
            NativeNarrationMixTrack("/private/a.m4a", "x".repeat(513)),
            NativeNarrationMixTrack("https://example.org/private", "network"),
            NativeNarrationMixTrack("/private/final.m4a", "final"),
        ))
        val serialized = mix.toJson()
        assertEquals(-1, serialized.getInt("localIndex"))
        val restored = NativeNarrationMixSettings.fromJson(serialized)
        assertEquals(4, restored.localQueue.size)
        assertTrue(restored.localQueue.take(3).all { it == NativeNarrationMixTrack() })
        assertEquals("final", restored.localQueue.last().id)
    }
}
