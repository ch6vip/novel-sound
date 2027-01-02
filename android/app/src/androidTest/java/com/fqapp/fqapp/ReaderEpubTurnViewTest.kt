package com.fqapp.fqapp

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.view.MotionEvent
import android.view.View
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Test
import java.util.concurrent.FutureTask

/** Requires Android's real ViewGroup dispatch and Canvas clipping. */
class ReaderEpubTurnViewTest {
    private fun onMain(test: (Context) -> Unit) {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val task = FutureTask { test(instrumentation.targetContext) }
        instrumentation.runOnMainSync(task)
        task.get()
    }

    private fun page(color: Int) =
        Bitmap.createBitmap(200, 200, Bitmap.Config.ARGB_8888).apply { eraseColor(color) }

    private fun layout(frame: ReaderEpubFrame) {
        val size = View.MeasureSpec.makeMeasureSpec(200, View.MeasureSpec.EXACTLY)
        frame.measure(size, size)
        frame.layout(0, 0, 200, 200)
    }

    @Test fun newGestureReachesContentBeforeAndDuringAnimation() = onMain { context ->
        for (started in listOf(false, true)) {
            val frame = ReaderEpubFrame(context)
            val received = mutableListOf<Int>()
            frame.addView(View(context).apply {
                setOnTouchListener { _, event -> received.add(event.actionMasked); true }
            })
            val turn = ReaderEpubTurnView(context, page(Color.WHITE), 1, "slide", Color.WHITE)
            frame.turn = turn
            layout(frame)
            var completions = 0
            if (started) turn.showTarget(page(Color.BLACK), 300) {
                completions++
                frame.turn = null
            }
            val actions = listOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_MOVE, MotionEvent.ACTION_UP)
            for (action in actions) {
                val event = MotionEvent.obtain(0, 1, action, 80f, 100f, 0)
                try { frame.dispatchTouchEvent(event) } finally { event.recycle() }
            }
            check(received == actions)
            check(completions == 0 && frame.turn === turn)
            val image = page(Color.RED)
            frame.draw(Canvas(image))
            check(image.getPixel(100, 100) == Color.WHITE)
            turn.expedite()
            check(frame.turn === turn && completions == 0)
            frame.turn = null
        }
    }

    @Test fun switchingDocumentsWhileTheLastFrameIsPendingDetachesTheOldSnapshots() = onMain { context ->
        val frame = ReaderEpubFrame(context)
        frame.addView(View(context).apply { setBackgroundColor(Color.BLUE) })
        val old = ReaderEpubTurnView(context, page(Color.RED), 1, "slide", Color.TRANSPARENT)
        frame.turn = old
        layout(frame)
        var completions = 0
        old.showTarget(page(Color.GREEN), 0) {
            completions++
            frame.turn = null
        }
        val image = page(Color.BLACK)
        frame.draw(Canvas(image))
        check(image.getPixel(100, 100) == Color.GREEN)
        check(completions == 0 && frame.turn === old)

        // Supersede the completed draw before the posted removal runs.
        val next = ReaderEpubTurnView(context, page(Color.YELLOW), -1, "slide", Color.TRANSPARENT)
        frame.turn = next
        layout(frame)
        frame.draw(Canvas(image))
        check(image.getPixel(100, 100) == Color.YELLOW)
        old.draw(Canvas(image))
        check(image.getPixel(100, 100) == Color.YELLOW)
        check(completions == 0 && frame.turn === next)
        frame.turn = null
        frame.draw(Canvas(image))
        check(image.getPixel(100, 100) == Color.BLUE)
    }

    @Test fun transparentSnapshotHidesLiveTextUntilRemoval() = onMain { context ->
        val frame = ReaderEpubFrame(context)
        frame.addView(View(context).apply { setBackgroundColor(Color.RED) })
        frame.turn = ReaderEpubTurnView(context, page(Color.TRANSPARENT), 1, "slide", Color.TRANSPARENT)
        layout(frame)
        val paper = page(Color.BLUE)
        frame.draw(Canvas(paper))
        check(paper.getPixel(50, 50) == Color.BLUE)
        frame.turn = null
        frame.draw(Canvas(paper))
        check(paper.getPixel(50, 50) == Color.RED)
    }

    @Test fun chromeReceivesTheActualTopAndBottomFoldEdges() = onMain { context ->
        val turn = ReaderEpubTurnView(context, page(Color.RED), 1, "curl", Color.WHITE, 0f)
        turn.layout(0, 0, 200, 200)
        val edges = mutableListOf<Pair<Float, Float>>()
        turn.onFold = { forward, top, bottom ->
            check(forward)
            edges.add(top to bottom)
        }
        val paper = Canvas(page(Color.WHITE))
        val target = page(Color.GREEN)
        for (progress in listOf(0f, .5f, 1f)) turn.drawFrame(paper, target, progress)
        check(edges.first() == (1f to 1f) && edges.last() == (0f to 0f))
        check(edges[1].first == .5f && edges[1].second > .5f)
        turn.close()
    }

    @Test fun chapterEdgeKeepsOutgoingTextUntilDestinationIsReady() = onMain { context ->
        for (direction in listOf(-1, 1)) {
            val turn = ReaderEpubTurnView(context, page(Color.RED), direction, "curl", Color.WHITE)
            turn.layout(0, 0, 200, 200)
            val paper = page(Color.WHITE)
            turn.drag(.95f)
            turn.draw(Canvas(paper))
            check(paper.getPixel(100, 100) == Color.RED)
            val edge = if (direction > 0) 199 else 0
            check(paper.getPixel(edge, 100) == Color.RED)
            turn.showTarget(page(Color.GREEN), 300) {}
            turn.draw(Canvas(paper))
            check(paper.getPixel(100, 100) == Color.RED)
            check(paper.getPixel(edge, 100) == Color.GREEN)
            turn.close()
        }
    }

    @Test fun curlingFollowsDragBeforeReleaseAndCanRollBackWithoutNavigating() = onMain { context ->
        val turn = ReaderEpubTurnView(context, page(Color.BLACK), 1, "curl", Color.WHITE)
        turn.layout(0, 0, 200, 200)
        val paper = page(Color.BLACK)
        turn.drag(.25f)
        turn.preview(page(Color.GREEN))
        turn.draw(Canvas(paper))
        check(paper.getPixel(20, 100) == Color.BLACK)
        check(paper.getPixel(190, 100) == Color.GREEN)
        // The reflected text is washed into the paper, not a second black page.
        check(Color.red(paper.getPixel(125, 100)) in 150..230)
        turn.drag(.65f)
        turn.draw(Canvas(paper))
        check(paper.getPixel(125, 100) == Color.GREEN)
        turn.rollback(0) {}
        turn.draw(Canvas(paper))
        check(paper.getPixel(190, 100) == Color.BLACK)
        turn.close()
    }

    @Test fun reversePreviewWaitsForBothVisualCommitAndFinalFrame() = onMain { context ->
        val turn = ReaderEpubTurnView(context, page(Color.WHITE), -1, "curl", Color.WHITE, .1f)
        turn.layout(0, 0, 200, 200)
        val paper = page(Color.BLACK)
        turn.drag(.5f)
        turn.preview(page(Color.BLUE))
        turn.draw(Canvas(paper))
        check(paper.getPixel(40, 10) == Color.BLUE && paper.getPixel(40, 180) == Color.BLUE)
        turn.commitPreview(0)
        var finished = false
        check(turn.awaitPreview { finished = true })
        turn.draw(Canvas(paper))
        check(!finished && paper.getPixel(160, 100) == Color.BLUE)
        turn.close()
    }

    @Test fun coverAndCurlDoNotShowTheLowerPageThroughTheUpperPage() = onMain { context ->
        for (style in listOf("cover", "curl")) for (direction in listOf(-1, 1)) {
            val reverseCover = style == "cover" && direction < 0
            val clear = page(Color.TRANSPARENT)
            val text = page(Color.GREEN)
            val turn = ReaderEpubTurnView(context, if (reverseCover) text else clear,
                direction, style, Color.TRANSPARENT)
            turn.layout(0, 0, 200, 200)
            val paper = page(Color.BLUE)
            turn.drawFrame(Canvas(paper), if (reverseCover) clear else text, .5f)
            val upper = if (style == "curl" && direction < 0) 160 else 40
            check(Color.green(paper.getPixel(upper, 100)) == 0)
            check(Color.green(paper.getPixel(200 - upper, 100)) > 0)
        }
    }
}
