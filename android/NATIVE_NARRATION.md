# Android independent narration queue

The player page offers **准备全书文本，启用独立后台朗读**. Preparation is
cancellable and may fetch every chapter from the current book source. It exports
transformed text, role boundaries and resolved source recipes, not pre-rendered
audio. The manifest is committed only after every chapter succeeds. A failed or
cancelled preparation leaves the existing session paused and never adopts a
partial queue.

The default export uses saved voices. If this book already has an active
automatic-casting grant, both preparation controls offer an unchecked option
for this export only. It identifies the provider, endpoint and model and
discloses the possible cost per chapter. An opted-in export can submit
missing voices through the ordinary budget and consent checks, once per
eligible chapter. A change of destination or a new grant invalidates the
confirmation, including reauthorization of the same model.
Cancellation stops outstanding work and keeps earlier saved assignments.
The plan contains neither the AI grant nor an AI key. Automatic rebuilds
and prefetch do not request casting.

With role reading, cloud consent and this book's AI setting enabled, the
export dialog offers a separate, initially unchecked storyboard option.
The user approves this export's provider, endpoint, model and chapter scope.
Only chapters missing a valid storyboard can send their text. At most seven
complete paragraphs within 500 characters of the preceding prepared chapter
can be used for early dialogue. No additional chapter fetch is needed.
Every long chapter requires confirmation of its window and request counts
before its first window. The budget covers each request, including the one
possible format repair per window. A declined request interrupts export.
Completed chapters stay cached. Manual speaker corrections and existing
boards take priority. The plan writer reloads the saved board before casting.

After adoption `NativeNarrationService` owns the queue, ExoPlayer, file TTS engine,
HTTP executor, bounded audio cache, focus, noisy receiver, notification, CPU/Wi-Fi
leases and elapsed-realtime sleep timer. It never acquires a
`PlaybackRuntimeHost` lease. `NativePlayerPlugin` only supplies control/query
methods; detaching its engine cannot stop this service. The old retained-engine
path remains available for ordinary playback and unsupported rules.

Sleep timers travel with the start request: the remaining duration becomes an
elapsed-realtime deadline before service readiness, and chapter timers use an
absolute chapter target. An expired deadline prevents autoplay. Rebuilding a
plan preserves the remaining timer; a dormant plan holds timer edits until play,
and a recreated UI reads the active service timer without resetting it.

## Upstream comparison

* listen-time `0198717516c770a42bf493650399d55f55f02833`:
  `core/media/.../PlaybackService.kt` owns the player and media session;
  `app/.../book/BookReadAloudController.kt` owns synthesis, prefetch and the paused
  file/utterance/millisecond position. The native queue follows these ownership
  boundaries and keeps `wantPlay` through transitions before a decoder is ready.
* Legado NG `18f1160bb27a97de246f58b9737a54ac39a57f9e`:
  `BaseReadAloudService.onAudioFocusChange` and `AudioPlayService.onAudioFocusChange`
  distinguish transient loss from ducking. Our Android focus sessions continue
  on `CAN_DUCK` by default and resume only after a real interruption. Ordinary
  audiobooks delegate ducking to Media3. The optional `tts_pause_when_ducked`
  preference restores pause-on-duck at the next focus request or player creation.
  A notification requesting exclusive transient focus still pauses playback.
  `HttpReadAloudService.onDestroy` cancels producers and chapter preloads, releases
  the player, then releases cache retention. Here cancellation fences every
  callback; temporary files cannot become live cache entries after close. Decoder
  release precedes cache eviction. Task removal intentionally stops the session,
  consistent with `BaseService.onTaskRemoved`.
* Unlike those Kotlin applications, our existing book-source adapters and text
  transformations include Dart closures. These are resolved during preparation.
  Native playback reads the immutable chapter plan. System voices and static
  HTTP rules do not start a Dart runtime. For approved JavaScript rules a cache
  miss starts a separate, plugin-free Dart executor owned by the service.
  It uses the same disposable JS interpreter isolate as the foreground path.
  The UI engine and its network backend can remain detached. The executor
  stops after 30 idle seconds. Script settings and voice choices travel with
  the private plan. The service checks current local consent and the saved
  source before and after evaluation, then uses the native HTTP transport.
  The plan cannot authorize a script or retain a generated request URL.

## Lifecycle and compatibility

* Ordinary Android narration uses the existing foreground player, audio focus,
  music mixer and scheduler. A foreground cache miss can start a growing WAV
  from Android system PCM callbacks or an approved PCM16 SSE/WebSocket rule.
  The messenger that opened the file owns it. Pausing keeps the lease so a
  new decoder can resume from the same position. A growing decoder failure
  can retry the validated final file once at that position. The full-file
  path handles speculative prefetch, saved decoder offsets, unsupported
  callbacks and whole-clip loudness measurement. An incomplete stream never
  counts as buffered text or a reusable disk entry.

* The service can play PCM16 during synthesis from Android TTS callbacks and
  explicitly configured SSE or WebSocket sources. The growing WAV is temporary.
  Both Android players also accept MP3, ADTS AAC and Ogg Opus from incremental
  HTTP, SSE and WebSocket responses. The encoded probe checks actual frames
  before exposing a growing input to Media3. A MIME type alone cannot start
  playback. Unsupported framing falls back to the complete synthesis.
  The Android service resets an unpublished probe on a transport retry.
  The foreground player discards a partial probe and uses the complete retried
  response. Neither path appends a new response to an already playing stream.
  Only complete audio enters the reusable cache. The service keeps the file
  path for engines without supported callbacks, other encodings, and sources
  that require whole-clip gain measurement.

* Clearing a book during Dart cache publication invalidates the result even
  if the file was written before the asynchronous budget check completed.
  The native cache remembers a budget overrun while entries are in use and
  retries eviction on release. A retired stream is deleted when the last
  owner releases it. The two engines still account for each other by snapshot.

* Current and next audio are retained; synthesis is on demand. A matching current
  Flutter cache file is copied before handing over its millisecond position.
  If its identity changed, the new utterance starts at zero rather than seeking
  into unrelated audio. Decoder failures invalidate the bad file before retry.
* Pause retires speculative work and snapshots the decoder position. A retained
  foreground stream can finish synthesis while paused.
  Late synthesis, prefetch and decoder callbacks cannot restart playback.
* Native start is acknowledged only after foreground publication, plan validation
  and queue installation. Explicit cancellation fences a pending service intent
  and delayed validation. A detached UI response callback cannot kill playback.
* A recreated UI queries the existing service. Process death restores a paused
  plan; only an explicit play action starts a new foreground service. Position
  files are atomic and fenced against writes from retiring service instances.
* HTTP request expansion shares `LegadoHttpTtsSynthesizer.prepareRequest` with the
  existing transport, including charset bytes, JSON/form escaping and independent
  response `contentType`. Native requests pin validated DNS, disallow redirects,
  restrict JSON audio links to the same origin and enforce response bounds.
* Android's existing cleartext policy is preserved: HTTPS and permitted loopback
  HTTP work; other cleartext addresses are rejected before handoff. GET rules with
  request bodies remain on the original transport because OkHttp does not support
  that combination. The original playback mode is still available for these rules.
* HTTP source changes invalidate adoption/reconnection. Voice/rate/pitch/role
  changes regenerate the immutable plan. New chapters and changed source text
  require preparation again. Plans and credentials stay in app-private storage,
  excluded by the existing backup policy; successful preparation removes older
  generated plans. No source books are deleted.
* Native playback uses physical chapters from the selected chapter order. EPUB
  logical navigation is not exported as a separate native queue.
* Two service-owned `NarrationLoop` players follow actual speech playback,
  interruption and the sleep fade. They share speech focus. Built-in music,
  ambient effects and the book's existing local queue can continue without
  the Flutter UI. This differs from NG's grace period during buffering.
  File ownership and SAF access are checked by the same player as ordinary
  playback. Queue management and online playback remain in ordinary mode.
  Online slots carry no URLs or credentials. An unavailable slot stops the
  music layer and leaves speech and the other layer running.
* The private options file retains the automatic queue position. Cold resume
  only accepts a local cursor after checking the saved queue against the
  current book. File damage or an obsolete queue cannot replace music paths
  or prevent the book from resuming.

## Compatibility checklist

The reference is Legado NG `18f1160b`. Each result below is scoped to its
listed environment. Device tests used a separate debug app on MuMu Android 12
with synthetic books, local audio and loopback servers. The rows describe
separate checks, including separate tests of synthesis and decoding.

| Operation | Status | Evidence or remaining gap |
| --- | --- | --- |
| Resolve approved JavaScript on demand | Verified | A two-chapter Flutter export kept the voice choice. The service executor produced PCM from a scripted HTTP SSE response before the final event and published a 64,044-byte WAV on completion. |
| Play and reopen a growing stream | Verified | Media3 advanced beyond 250 ms before EOF. The foreground bridge and service decoder reopened at 600 ms. Bridge teardown removed its own temporary files. |
| Recover after a missing stream or decoder failure | Verified | Controlled Flutter players reused the original synthesis, kept the paused position and released the cache lease after cancellation. |
| Stream system voices, HTTP, SSE and WebSocket audio | Partial | Android supports PCM16 callbacks and framed MP3, ADTS AAC and Ogg Opus. Other codecs and whole-clip gain measurement use complete files. Vendor voices need device testing. |
| Pause at real page boundaries | Partial | Queue tests cover waiting for timing, layout changes and cancellation. Without speech marks the cue time is estimated. |
| Eviction across books and engines | Partial | JVM and Flutter tests exercise late publication, deferred eviction, lease protection and orphan cleanup. Concurrent writes can temporarily exceed the shared snapshot budget. |
| Background ownership and interruption | Implemented | The device CI service test exercises screen-off playback, focus, chapter changes and release. OEM battery management, calls and physical Bluetooth remain device checks. |
| Select voices across chapters | Verified | Local TLS fixtures and storage tests cover scoped opt-in, withdrawal, budget reservation, saved choices and hidden future roles. Manual changes take priority. |
| Allocate AI context and recognize scenes | Partial | Compatible model catalogues, bounded prompts and approved multi-window requests were tested locally. Token estimates and model quality require provider validation. |
| Automatically cast an offline plan | Verified | With a local HTTPS provider, a two-chapter export sent zero requests by default and two after confirmation. Disk recipes preserved manual and existing automatic voices, and excluded AI credentials. Android method channels were simulated. |
| Fill missing storyboards during export | Verified | With a local HTTPS provider, the two-chapter fixture with one saved chapter sent zero requests by default and one after confirmation. A separate long chapter sent zero requests after rejection or three windows after approval. Disk checks cover the existing cache, manual corrections and exported voice recipes. An insufficient token budget prevented the first request. Native method channels were simulated. |
| Generate during detached playback | Not implemented | The independent service consumes the prepared plan. It cannot upload text for new AI analysis or obtain the user's consent after the UI is gone. |
| Play compressed audio before EOF | Verified | On MuMu Android 12 the foreground bridge advanced past 250 ms on each of MP3, ADTS AAC and Ogg Opus with the last fifth withheld. The service HTTP producer played a partial MP3 and the complete cache matched the server bytes. |
| Group voice metadata and preserve casting across chapters | Verified | Tests exercise byte and token budgets, private metadata filtering, the 12-chapter pending window and isolation of a same-name guest from future or expired voices. Older saved roles remain stable. |
| Change pagination after engine destruction | Verified | The running service persisted a two-page layout, paused midway through a twelve-second WAV, kept play intent and resumed within the same chapter on MuMu Android 12. This checks the estimated midpoint, not word alignment. |
| Service music and ambience | Verified | On MuMu Android 12 the built-in music and rain decoders survived Flutter teardown, paused and resumed with speech and at the page boundary, and released on stop. The check reads actual player state. |
| Local music and online queue handoff | Partial | JVM and Flutter tests cover queue policy, cold cursor validation and switching back to ordinary playback. A real external SAF provider and online account playback still need device checks. |
| Player, roles and storyboards | Partial | Flutter rendering covers the two playback tabs, mode changes, gestures, light and dark themes, narrow layouts and e-ink mode. Flutter refraction and device refresh still need hardware comparison. |

## Verification

`flutter test test/android_system_file_playback_test.dart
test/native_narration_test.dart test/narration_checkpoint_test.dart` covers
handoff, cancellation, cache identity/millisecond transfer, reattachment and paused
restoration. Existing HTTP compatibility and mixed/system playback tests cover the
shared request preparation and fallback path.

`./gradlew :app:testDebugUnitTest :app:compileDebugAndroidTestKotlin` compiles the
real Android implementation and runs queue, manifest, HTTP and gain tests. The PR
Android runtime job includes both tasks.

`ReadAloudPcmBridgeDeviceTest` checks the ordinary Android player, PCM and
compressed playback before EOF, reopen at a saved position, duration and
detach cleanup. `NativeNarrationServiceTest` also checks scripted SSE, MP3
from a loopback server, byte-for-byte cache reuse, and an in-flight page
layout change after engine destruction. Its lifecycle test starts the real service against a
local silent-WAV fixture, destroys a real FlutterEngine with NativePlayerPlugin
attached, and checks in-file pause/resume, screen-off advancement, transient
focus loss/gain, noisy headset events, next-chapter synthesis, the sleep timer,
and CPU/Wi-Fi lock release after stop. The Android runtime CI job runs it on an
API 35 x86_64 emulator and retains device logs plus test reports.

Run `bash scripts/test_native_narration_device.sh` with a connected x86_64
userdebug emulator supporting `su 0`. Root is used only by the test fixture to
inject the protected system headset-disconnect broadcast; the app does not
request root. Use actual headset disconnection for physical-device acceptance.
Compilation and JVM tests do not substitute for device execution. Emulator
screen-off testing does not establish OEM battery-policy behavior: on a real
phone, also test a sustained locked-screen session, battery saver, notification
controls, Bluetooth disconnect/reconnect, and no restart after an explicit stop.
