// Standalone Kotlin/JVM allocation benchmark. See third_party/epubflux/README.md.
// Uses synthetic ARGB buffers, not Android Canvas or a simulated frame rate.
package com.fqapp.fqapp

import kotlin.system.measureNanoTime

private const val width = 1080
private const val height = 1920
private val bytes = FluxFrames.cost(width, height)
private class Page(val color: Int)

@Volatile private var displayed: IntArray? = null

fun main() {
    val heap = Runtime.getRuntime().maxMemory()
    val pages = List(121) { Page(it) }
    repeat(2) { warmup ->
        for (cached in listOf(false, true)) {
            displayed = null
            System.gc()
            val frames = FluxFrames<Page, IntArray>(FluxFrames.budget(heap))
            val foreground = mutableListOf<Long>()
            var renders = 0
            var peak = 0L
            fun paint(page: Page): IntArray {
                renders++
                return IntArray(width * height).also { it.fill(page.color) }
            }
            val total = measureNanoTime {
                for (index in 0 until pages.lastIndex) {
                    val here = pages[index]
                    val next = pages[index + 1]
                    fun display(page: Page) {
                        foreground.add(measureNanoTime {
                            displayed = if (cached) frames.display(page, bytes) { paint(page) } else paint(page)
                        })
                        check(displayed!![width * height - 1] == page.color)
                    }
                    display(here)
                    if (cached) {
                        frames.retain(listOf(next))
                        frames.warm(next, bytes) { paint(next) }
                        peak = maxOf(peak, frames.bytes)
                    }
                    display(next)
                    display(here)
                }
            }
            if (warmup == 1) {
                foreground.sort()
                println("heap=$heap cached=$cached turns=${foreground.size} renders=$renders " +
                    "allocatedBytes=${renders * bytes} peakCacheBytes=$peak totalMs=${total / 1_000_000} " +
                    "foregroundP95us=${foreground[foreground.size * 95 / 100] / 1000}")
            }
            check(renders == if (cached) 121 else 360)
            check(peak <= frames.budget)
        }
    }
}
