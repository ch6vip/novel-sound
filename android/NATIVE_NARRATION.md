# Android independent narration queue

The player page offers **准备全书文本，启用独立后台朗读**. Preparation is
cancellable and may fetch every chapter from the current book source. It exports
transformed text, role boundaries and resolved source recipes, not pre-rendered
audio. The manifest is committed only after every chapter succeeds. A failed or
cancelled preparation leaves the existing session paused and never adopts a
partial queue.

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
  Native playback reads the complete immutable plan and does not call a Flutter
  isolate or the Dart-started backend for the next chapter.

## Lifecycle and compatibility

* Current and next audio are retained; synthesis is on demand. A matching current
  Flutter cache file is copied before handing over its millisecond position.
  If its identity changed, the new utterance starts at zero rather than seeking
  into unrelated audio. Decoder failures invalidate the bad file before retry.
* Pause cancels pending synthesis/prefetch and snapshots the decoder position.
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
  logical navigation is not exported as a separate native queue. Ambient music
  mixing remains on the existing Flutter playback path; this service supports the
  system/HTTP **speech voice pool**, not the ambient mixer.

## Verification

`flutter test test/android_system_file_playback_test.dart
test/native_narration_test.dart test/narration_checkpoint_test.dart` covers
handoff, cancellation, cache identity/millisecond transfer, reattachment and paused
restoration. Existing HTTP compatibility and mixed/system playback tests cover the
shared request preparation and fallback path.

`./gradlew :app:testDebugUnitTest :app:compileDebugAndroidTestKotlin` compiles the
real Android implementation and runs queue, manifest, HTTP and gain tests. The PR
Android runtime job includes both tasks.

The device test `NativeNarrationServiceTest` starts the real service against a
local silent-WAV fixture, destroys a real FlutterEngine with NativePlayerPlugin
attached, and checks in-file pause/resume, screen-off advancement, transient
focus loss/gain, noisy headset events, next-chapter synthesis, the sleep timer,
and CPU/Wi-Fi lock release after stop. Automatic Android CI runs host FFI
and JVM tests and compiles the instrumentation tests. It does not run a device
or download system images. Successful default-branch runs populate the Gradle
dependency cache for pull requests.

For device evidence, manually dispatch **Android narration device test** on
the default branch. It requires a dedicated, isolated Linux x64 runner with
the `android-narration` label, the project's Flutter and Android toolchains
(including JDK 17 and adb), and exactly one booted API 35 x86_64 userdebug
emulator. No image is installed or started. The job fails its preflight if
the emulator is missing or incompatible. Without a matching runner the job
stays queued. Restrict the runner to this trusted workflow and use a disposable
test environment with no personal data. The test clears logcat and uploads
device logs and reports as artifacts for seven days.

Run `bash scripts/test_native_narration_device.sh` with a connected x86_64
userdebug emulator supporting `su 0`. Root is used only by the test fixture to
inject the protected system headset-disconnect broadcast; the app does not
request root. Use actual headset disconnection for physical-device acceptance.
Compilation and JVM tests do not substitute for device execution. Emulator
screen-off testing does not establish OEM battery-policy behavior: on a real
phone, also test a sustained locked-screen session, battery saver, notification
controls, Bluetooth disconnect/reconnect, and no restart after an explicit stop.
