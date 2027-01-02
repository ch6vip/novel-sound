# EpubFlux Android

Unmodified Android engine and Maven POM extracted from the
[0.2.0-rc.6 SDK](https://github.com/wangyyyqw/EpubFlux/releases/tag/0.2.0-rc.6).
The SDK is distributed as a local Maven repository. Only the Android engine is
included here. The sample app and Compose reader are not required.
[Source](https://github.com/wangyyyqw/EpubFlux/tree/0.2.0-rc.6)
and [packaged licenses and notices](../../android/app/src/main/assets/licenses/epubflux).

Verify EpubFlux-0.2.0-rc.6.zip before extracting. SHA-256
`a85cfd3b28e093c713cc9fa072c6a01743c4f949a393431df9f94a187252f1bd`.

## Native paging on Android

The rc.6 sources in the SDK are the reference for these integration points.

* `ui/ReaderSession.kt` provides `prepareTarget`, `pageAt` and `commit`.
  Flutter owns reading order and chapter changes. Only warm an immediate SDK
  neighbor that matches Flutter's actual neighbor. A missing or skipped
  chapter takes the regular load path. Keep the outgoing bitmap attached
  until the next chapter has a verified source map.
* `engine/EpubPageData.kt` uses `prepareReaderPagePaint` and `drawPaperPage`.
  The Android view uses the same pair for the visible page and previews
  without moving the SDK cursor. The raster cache uses weak SDK page identity
  and is invalidated when options change. The SDK session owns preparation jobs.
* The visible frame and up to two neighbors share the smaller of 48 MiB and
  one sixth of the process heap limit. If a full-resolution page exceeds
  half that allowance, only the bitmap resolution is reduced so a replacement
  fits alongside the displayed page. CSS layout and offsets are unchanged.
  SDK image budgets are separate.
  The limit measures retained ARGB pixels, excluding SDK layouts, temporary
  allocations, GPU textures and images awaiting garbage collection.
  Under pressure the view drops neighbors and disables speculative drawing
  and back-page retention for the rest of the session. Speculative SDK
  chapter reservations are returned even on cancellation and timeout.
  Failed visible rendering uses the existing WebView and saved-text fallback.

### Reproducing the allocation benchmark

From the repository root with Kotlin/JVM and a JDK installed, run

```sh
kotlinc android/app/src/main/kotlin/com/fqapp/fqapp/FluxFrames.kt \
  scripts/FluxFramesBenchmark.kt -include-runtime -d /tmp/fluxbench.jar
java -Xmx96m -jar /tmp/fluxbench.jar
java -Xmx256m -jar /tmp/fluxbench.jar
```

The fixed trace uses 121 synthetic 1080 × 1920 pages and 360 displays with
backtracking. Both runs include filling the pixel buffers. Total time includes
warming, foreground timing excludes it. Sequential reading without revisits
can move work earlier without reducing total draws. This benchmark measures
buffer reuse only. For SDK timings run `ReaderFluxDeviceTest` on Android and
filter logcat by `FluxPerf`. These command timings include channel delivery
and exclude the animation after the position event.
