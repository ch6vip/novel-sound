package com.fqapp.fqapp

import android.content.ContentResolver
import android.content.Context
import android.content.SharedPreferences
import android.content.UriPermission
import android.net.Uri
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.mockito.ArgumentMatchers.anyString
import org.mockito.Mockito.*
import org.mockito.Mockito.`when` as whenever

class ReadAloudMusicReferenceTest {
    private class Fixture {
        val context = mock(Context::class.java)
        val preferences = mock(SharedPreferences::class.java)
        val resolver = mock(ContentResolver::class.java)
        val grant = mock(UriPermission::class.java)
        val rootUri = mock(Uri::class.java)
        val root = "content://music/tree/library"
        val source = "$root/document/library%2Fsong.mp3"
        val saved = mutableMapOf<String, String>()
        init {
            whenever(context.getSharedPreferences(anyString(), anyInt())).thenReturn(preferences)
            whenever(context.contentResolver).thenReturn(resolver)
            whenever(resolver.persistedUriPermissions).thenReturn(listOf(grant))
            whenever(grant.isReadPermission).thenReturn(true)
            whenever(grant.uri).thenReturn(rootUri)
            whenever(rootUri.toString()).thenReturn(root)
            whenever(preferences.getString(anyString(), isNull())).thenAnswer { saved[it.getArgument(0)] }
            whenever(preferences.all).thenAnswer { saved }
            saved["track:song"] = JSONObject(mapOf("uri" to source, "rootUri" to root, "digest" to "digest")).toString()
        }
    }

    @Test fun playbackRequiresMatchingTrackSourceAndPersistedReadGrant() {
        val f = Fixture()
        assertTrue(ReadAloudMusicLibraryBridge.isRegistered(f.context, "song", f.source))
        assertFalse(ReadAloudMusicLibraryBridge.isRegistered(f.context, "other", f.source))
        assertFalse(ReadAloudMusicLibraryBridge.isRegistered(f.context, "song", "${f.source}-changed"))
        whenever(f.grant.isReadPermission).thenReturn(false)
        assertFalse(ReadAloudMusicLibraryBridge.isRegistered(f.context, "song", f.source))
        verify(f.preferences, never()).edit()
    }

    @Test fun sharedBookGrantRemainsRetainedWhileAnyMusicReferenceUsesIt() {
        val f = Fixture()
        assertTrue(ReadAloudMusicLibraryBridge.retainsRoot(f.context, f.root))
        assertFalse(ReadAloudMusicLibraryBridge.retainsRoot(f.context, "${f.root}-other"))
        f.saved["unrelated"] = f.saved.getValue("track:song")
        f.saved.remove("track:song")
        assertFalse(ReadAloudMusicLibraryBridge.retainsRoot(f.context, f.root))
        verify(f.resolver, never()).releasePersistableUriPermission(any(), anyInt())
    }

    @Test fun candidatePreviewRequiresExactGrantedRootAndCannotUseAnAdjacentPrefix() {
        val f = Fixture()
        val source = mock(Uri::class.java)
        whenever(source.scheme).thenReturn("content")
        mockStatic(Uri::class.java).use { uri ->
            uri.`when`<Uri> { Uri.parse(anyString()) }.thenReturn(source)
            assertTrue(ReadAloudMusicLibraryBridge.canRead(f.context, f.root, f.source))
            assertTrue(ReadAloudMusicLibraryBridge.canRead(f.context, f.root, f.root))
            assertFalse(ReadAloudMusicLibraryBridge.canRead(f.context, f.root, "${f.root}-other/document/song"))
            assertFalse(ReadAloudMusicLibraryBridge.canRead(f.context, "content://other/tree/root", f.source))
            whenever(source.scheme).thenReturn("https")
            assertFalse(ReadAloudMusicLibraryBridge.canRead(f.context, f.root, f.source))
        }
        verify(f.preferences, never()).edit()
    }
}
