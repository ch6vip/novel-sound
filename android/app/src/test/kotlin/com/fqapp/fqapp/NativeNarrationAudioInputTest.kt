package com.fqapp.fqapp

import java.io.File
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationAudioInputTest {
    private class Fixture(root: File) {
        val spool = File(root, "stream.part")
        val stream = NativeNarrationPcmStream(spool)
        var cancellations = 0
        val input = NativeNarrationAudioInput("clip", stream, NativeNarrationQueue.Cancel { cancellations++ })
        val completedFile = File(root, "complete.wav").apply { writeBytes(ByteArray(64)) }
        init { stream.begin(8000, 2, 1); stream.offer(ByteArray(160)) }
    }

    private fun withInput(action: (Fixture) -> Unit) {
        val root = Files.createTempDirectory("native-audio-input-").toFile()
        val fixture = Fixture(root)
        try { action(fixture) } finally { fixture.stream.close(); root.deleteRecursively() }
    }

    @Test fun completedFileTakesPriorityOverTheRetainedSpool() = withInput { f ->
        f.input.published = true
        assertEquals(f.spool, f.input.reusableFile())
        f.input.complete(f.completedFile, null)
        assertTrue(f.spool.isFile)
        assertEquals(f.completedFile, f.input.reusableFile())
        f.stream.fail("retired spool")
        assertEquals(f.completedFile, f.input.reusableFile())
    }

    @Test fun failedGrowingInputWaitsForItsOriginalFinalFile() = withInput { f ->
        f.input.published = true
        f.stream.fail("decoder input failed")
        assertNull(f.input.reusableFile())
        val recovered = mutableListOf<File?>()
        f.input.awaitComplete { file, error -> assertNull(error); recovered.add(file) }
        assertTrue(recovered.isEmpty())
        f.input.complete(f.completedFile, null)
        assertEquals(listOf(f.completedFile), recovered)
        assertEquals(0, f.cancellations)
        assertEquals(f.completedFile, f.input.reusableFile())
    }

    @Test fun missingSpoolStillAllowsFinalFileRecovery() = withInput { f ->
        f.input.published = true
        f.stream.close()
        assertFalse(f.spool.exists())
        assertNull(f.input.reusableFile())
        var recovered: File? = null
        f.input.awaitComplete { file, _ -> recovered = file }
        f.input.complete(f.completedFile, null)
        assertEquals(f.completedFile, recovered)
    }

    @Test fun pageTimingCanArriveBeforeEofWithoutReleasingFinalRecovery() = withInput { f ->
        f.input.published = true
        val pages = mutableListOf<File?>()
        val completed = mutableListOf<File?>()
        f.input.awaitPageTiming { file, error -> assertNull(error); pages.add(file) }
        f.input.awaitComplete { file, error -> assertNull(error); completed.add(file) }
        assertTrue(pages.isEmpty())
        f.input.timingAvailable(true)
        assertEquals(listOf(f.spool), pages)
        assertTrue(completed.isEmpty())
        assertFalse(f.input.completed)
        f.input.complete(f.completedFile, null)
        assertEquals(listOf(f.spool), pages)
        assertEquals(listOf(f.completedFile), completed)
    }

    @Test fun earlyMarksWaitUntilTheSpoolIsPublished() = withInput { f ->
        val pages = mutableListOf<File?>()
        f.input.awaitPageTiming { file, _ -> pages.add(file) }
        f.input.timingAvailable(true)
        assertTrue(pages.isEmpty())
        f.input.published = true
        assertEquals(listOf(f.spool), pages)
    }

    @Test fun failedSpoolNeverReleasesPageWaitersWithMarksAlone() = withInput { f ->
        f.input.published = true
        f.stream.fail("invalid input")
        val pages = mutableListOf<File?>()
        f.input.awaitPageTiming { file, error -> assertNull(error); pages.add(file) }
        f.input.timingAvailable(true)
        assertTrue(pages.isEmpty())
        f.input.complete(f.completedFile, null)
        assertEquals(listOf(f.completedFile), pages)
    }

    @Test fun retiringMarksPreventsAPreviousResponseFromReleasingNewWaiters() = withInput { f ->
        f.input.published = true
        f.input.timingAvailable(true)
        f.input.timingAvailable(false)
        val pages = mutableListOf<File?>()
        f.input.awaitPageTiming { file, _ -> pages.add(file) }
        assertTrue(pages.isEmpty())
        f.input.timingAvailable(true)
        assertEquals(listOf(f.spool), pages)
    }

    @Test fun cancellingPageAndFinalWaitersDoesNotCancelTheirSharedProducer() = withInput { f ->
        f.input.published = true
        var callbacks = 0
        val pages = f.input.awaitPageTiming { _, _ -> callbacks++ }
        val completed = f.input.awaitComplete { _, _ -> callbacks++ }
        pages.cancel(); completed.cancel()
        f.input.timingAvailable(true)
        f.input.complete(f.completedFile, null)
        assertEquals(0, callbacks)
        assertEquals(0, f.cancellations)
    }

    @Test fun completionFailureDrainsBothWaiterTypesExactlyOnce() = withInput { f ->
        f.input.published = true
        val errors = mutableListOf<String?>()
        f.input.awaitPageTiming { file, error -> assertNull(file); errors.add(error) }
        f.input.awaitComplete { file, error -> assertNull(file); errors.add(error) }
        f.input.complete(null, "producer cancelled")
        f.input.timingAvailable(true)
        f.input.complete(f.completedFile, null)
        assertEquals(listOf("producer cancelled", "producer cancelled"), errors)
        assertNull(f.input.reusableFile())
    }
}
