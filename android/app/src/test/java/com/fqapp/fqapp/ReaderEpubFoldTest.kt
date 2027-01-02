package com.fqapp.fqapp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ReaderEpubFoldTest {
    @Test fun onlyWarmAnExistingNeighbourAndPreferReadingDirection() {
        assertEquals(null, readerEpubNeighbour(0, 1, 1))
        assertEquals(null, readerEpubNeighbour(3, 3, 1))
        assertEquals(1, readerEpubNeighbour(0, 3, -1))
        assertEquals(-1, readerEpubNeighbour(2, 3, 1))
        assertEquals(-1, readerEpubNeighbour(1, 3, -1))
        assertEquals(1, readerEpubNeighbour(1, 3, 1))
    }

    @Test fun publishFinalPositionOnceAfterPresentationAndDropSupersededPages() {
        val positions = ReaderEpubPresentation<Int>()
        assertTrue(!positions.hold(0, false))
        assertEquals(null, positions.finish())
        assertTrue(positions.hold(1, true))
        assertTrue(positions.hold(2, true))
        assertEquals(2, positions.finish())
        assertEquals(null, positions.finish())
        assertTrue(positions.hold(3, true))
        positions.clear()
        assertEquals(null, positions.finish())
    }

    private fun fold(y: Float, forward: Boolean = true, p: Float = .5f) =
        ReaderEpubFold(800f, 1280f, p, forward, y, 2f)

    @Test fun missingDestinationLimitsFoldUntilPreviewArrives() {
        assertEquals(.03f, readerEpubDragProgress(.03f, false), .001f)
        assertEquals(.08f, readerEpubDragProgress(.95f, false), .001f)
        assertEquals(.95f, readerEpubDragProgress(.95f, true), .001f)
        assertEquals(.98f, readerEpubDragProgress(1f, true), .001f)
        assertEquals(0f, readerEpubDragProgress(0f, false), .001f)
    }

    @Test fun reverseAndCentreHaveStraightFolds() {
        for (y in listOf(0f, .5f, 1f)) {
            val reverse = fold(y, false, .25f)
            assertEquals(200f, reverse.top, .01f)
            assertEquals(reverse.top, reverse.bottom, .01f)
        }
        val centre = fold(.5f)
        assertEquals(400f, centre.top, .01f)
        assertEquals(centre.top, centre.bottom, .01f)
    }

    @Test fun cornerFollowsFingerAndPaperBendsAtMidTurn() {
        val top = fold(0f)
        val bottom = fold(1f)
        assertEquals(400f, top.top, .01f)
        assertEquals(604.8f, top.bottom, .01f)
        assertEquals(bottom.top, top.bottom, .01f)
        assertEquals(bottom.bottom, top.top, .01f)
        assertEquals(40f, top.bend, .01f)
        assertEquals(64f, top.shadowWidth, .01f)
        assertEquals(1f, top.strength, .01f)
    }

    @Test fun neitherCornerReversesAndShadowsFadeAtBothEnds() {
        for (y in listOf(0f, .22f, .5f, .83f, 1f)) {
            var previous = fold(y, p = 0f)
            assertEquals(0f, previous.strength, .001f)
            for (i in 1..100) {
                val next = fold(y, p = i / 100f)
                assertTrue(next.top <= previous.top && next.bottom <= previous.bottom)
                previous = next
            }
            assertEquals(0f, previous.strength, .001f)
            assertEquals(0f, previous.bend, .001f)
        }
    }
}
