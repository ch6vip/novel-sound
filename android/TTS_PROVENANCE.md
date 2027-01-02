# Listen Time 朗读适配来源审计

审计快照为 novel-sound 的 `f33047b`。起点为 `043acc10` 的 Legado HTTP 朗读和 `4f32070` 的管理功能。以 `1985d10` 为后续对照基线，覆盖 #1066、#1068、#1076、#1077 的 TTS、后台诊断、原生队列改动及关联测试。表中提交为选取的相关提交，未列出文件的全部 Git 历史。既有项只表示在对照基线中已有。未跟踪的旧稿、未公开的开发过程和第三方全部依赖不在本次范围内。

## 比对证据

- [早期参考版本](https://github.com/marckuku/listen-time/tree/05b984d0accea8dd35e2fcf33ce1c24486e8e073) 对应 docs 下五份 TTS 设计记录。[后期参考版本](https://github.com/marckuku/listen-time/tree/0198717516c770a42bf493650399d55f55f02833) 对应 [原生队列说明](NATIVE_NARRATION.md)。两版 LICENSE 和 NOTICE 相同。另有 Legado NG 对照记录，不将该项目算作 Listen Time。
- 上游按文件名定位 BookReadAloudController、BookTtsSourcesScreen、SpeechSettingsScreens、HttpTtsLoginUiEngine、HttpTtsModels、HttpTtsStore、HttpTtsSynthesizer、AnalyzeUrl、MultiRoleModels、MultiRoleSheets、MultiRoleAssigner、MultiRoleStore、PlaybackService、SleepTimerController、SleepTimerStore 的 Kotlin 文件。逐文件去掉空白、空行、导入、包声明和整行注释，比较连续三行合计至少 60 字符的完全相同文本。命中两处 Android API 调用，见下表。这种检查无法排除翻译、改写或短片段复用。
- 结合提交和实现复核，最接近上游的行为包括 `expandTemplate` 采用基准语速加五再缩放，`normalizeSpeakText` 先替换回车、换行和制表符再折叠连续空白，`_maybePrewarmHttpChapter` 采用单声 75% 或剩 6 段、多角色 60% 或剩 15 段的较早阈值。上游对应 `toLegadoSpeakSpeed`、`normalizeSpeakText` 和 BookReadAloudController 的预热逻辑。相同参数本身不足以认定复制。

## 许可处理

[署名及修改记录](../assets/licenses/listen-time/PORTING.md) · [上游声明](../assets/licenses/listen-time/NOTICE) · [AGPL 全文](../assets/licenses/listen-time/LICENSE) · [GPL 全文](../LICENSE)

“重点”表示存在紧密的规则对应，保留上游署名和 AGPL-3.0-or-later 声明，分发前应结合实际改编范围复核。“行为”表示功能有对应关系。“本地”表示本仓平台接入、格式或测试。后两类未发现足以确认代码复制的证据。来自上游的受保护表达及其改编部分仍适用上游许可。这份记录不改变既有文件的整体授权，也不证明独立开发或完整合规。发行者应按实际构建提交提供对应源码和构建脚本，并核实远程交互适用条件。

| 文件 | 相关提交 | 对照结果 |
| --- | --- | --- |
| `.github/workflows/android-apk.yml` | d41e075, 0c1c9bd, 08ace6c, 8f728b7 | 本地 · Android 服务声明、构建或测试配置。 |
| `.github/workflows/release.yml` | 08ace6c | 本地 · Android 服务声明、构建或测试配置。 |
| `android/NATIVE_NARRATION.md` | d41e075, 9ccaffd, 08ace6c, f33047b | 本地 · 记录参考提交和实现差异。 |
| `android/app/build.gradle.kts` | dc11ed3 | 本地 · Android 服务声明、构建或测试配置。 |
| `android/app/src/androidTest/java/com/fqapp/fqapp/NativeNarrationServiceTest.kt` | d41e075, fda911d, dc11ed3, f33047b | 本地 · NativeNarrationService 回归用例，检查本仓接口和行为。 |
| `android/app/src/androidTest/java/com/fqapp/fqapp/PlaybackRuntimeHostTest.kt` | 0602543 | 本地 · PlaybackRuntimeHost 回归用例，检查本仓接口和行为。 |
| `android/app/src/main/AndroidManifest.xml` | d41e075 | 本地 · Android 服务声明、构建或测试配置。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/AndroidNarrationFocus.kt` | 0f589a2 | 行为 · Android 语音焦点的请求和释放。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/BackgroundPlaybackDiagnostics.kt` | 7abf45e | 本地 · 对照 Legado NG 的诊断与电池设置。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/BackgroundSettingsPolicy.kt` | 7abf45e | 本地 · 对照 Legado NG 的诊断与电池设置。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/ForegroundStartGate.kt` | 4d32eca | 本地 · 就绪回执、撤销和超时。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/ListenKeepAliveService.kt` | 88456e6, 4d32eca, afe9da7, 0602543 | 本地 · 普通模式前台通知、运行时租约及耳机事件。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/ListenServiceLease.kt` | afe9da7, d807ec6 | 本地 · 前台服务退出通知和所有者校验。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/ListenWakeLease.kt` | 88456e6 | 行为 · 参考 30 分钟租期，使用本地可取消定时回调。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/MainActivity.kt` | 0602543 | 本地 · 引擎重连与平台入口。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/NarrationFocus.kt` | 0f589a2 | 行为 · 临时失焦与恢复，按本地会话所有者隔离。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/NarrationLoop.kt` | 基线 | 既有 · 对照基线已有，未见本轮移植增量。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/NativeNarrationAudio.kt` | d41e075 | 行为 · 文件合成和 HTTP 音频复用，消费本地导出请求，使用 OkHttp。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/NativeNarrationGain.kt` | d41e075 | 本地 · 本仓 systemTtsWavGain 的 PCM16 衰减实现。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/NativeNarrationPlan.kt` | d41e075 | 本地 · 全书清单、章节与片段契约校验。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/NativeNarrationQueue.kt` | d41e075 | 行为 · BookReadAloudController 预取和暂停位置，改用不可变计划、代次和单段前瞻。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/NativeNarrationService.kt` | d41e075, 9ccaffd | 行为 · PlaybackService、BookReadAloudController 的播放所有权和失焦响应，本地 Service、ExoPlayer 与状态快照。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/NativeNarrationSleep.kt` | 9ccaffd | 行为 · SleepTimerController 的定时概念，本地单调时钟截止点和章号。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/NativePlayerPlugin.kt` | 88456e6, 0f589a2, 4d32eca, 7abf45e, afe9da7, d41e075, 9ccaffd | 本地 · Flutter 原生播放器桥，匹配处为 Media3 语音属性构造。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/PlaybackRuntimeHost.kt` | 0602543 | 本地 · Activity 与 Service 的 FlutterEngine 托管。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/RetainedPlaybackRuntime.kt` | 0602543 | 本地 · 运行时引用计数和延迟释放。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/SystemTtsPlugin.kt` | d5d9843, 28dd120 | 本地 · 系统引擎桥，匹配处为 Android AudioAttributes 构造。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/SystemTtsVoiceSelection.kt` | 28dd120 | 本地 · 默认语音与引擎选择。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/TtsFileSynthesizer.kt` | d5d9843, 28dd120, d41e075 | 行为 · 对应 synthesizeSystemToFile，使用 Android 文件 API 和本地回调队列。 |
| `android/app/src/main/kotlin/com/fqapp/fqapp/TtsUtteranceQueue.kt` | 基线 | 既有 · 对照基线已有，未见本轮移植增量。 |
| `android/app/src/test/kotlin/com/fqapp/fqapp/BackgroundSettingsPolicyTest.kt` | 7abf45e | 本地 · BackgroundSettingsPolicy 回归用例，检查本仓接口和行为。 |
| `android/app/src/test/kotlin/com/fqapp/fqapp/ForegroundStartGateTest.kt` | 4d32eca | 本地 · ForegroundStartGate 回归用例，检查本仓接口和行为。 |
| `android/app/src/test/kotlin/com/fqapp/fqapp/ListenServiceLeaseTest.kt` | afe9da7, d807ec6 | 本地 · ListenServiceLease 回归用例，检查本仓接口和行为。 |
| `android/app/src/test/kotlin/com/fqapp/fqapp/ListenWakeLeaseTest.kt` | 88456e6 | 本地 · ListenWakeLease 回归用例，检查本仓接口和行为。 |
| `android/app/src/test/kotlin/com/fqapp/fqapp/NarrationFocusTest.kt` | 0f589a2 | 本地 · NarrationFocus 回归用例，检查本仓接口和行为。 |
| `android/app/src/test/kotlin/com/fqapp/fqapp/NativeNarrationGainTest.kt` | d41e075 | 本地 · NativeNarrationGain 回归用例，检查本仓接口和行为。 |
| `android/app/src/test/kotlin/com/fqapp/fqapp/NativeNarrationHttpTest.kt` | d41e075 | 本地 · NativeNarrationHttp 回归用例，检查本仓接口和行为。 |
| `android/app/src/test/kotlin/com/fqapp/fqapp/NativeNarrationPlanTest.kt` | d41e075 | 本地 · NativeNarrationPlan 回归用例，检查本仓接口和行为。 |
| `android/app/src/test/kotlin/com/fqapp/fqapp/NativeNarrationQueueTest.kt` | d41e075 | 本地 · NativeNarrationQueue 回归用例，检查本仓接口和行为。 |
| `android/app/src/test/kotlin/com/fqapp/fqapp/NativeNarrationSleepTest.kt` | 9ccaffd | 本地 · NativeNarrationSleep 回归用例，检查本仓接口和行为。 |
| `android/app/src/test/kotlin/com/fqapp/fqapp/RetainedPlaybackRuntimeTest.kt` | 0602543 | 本地 · RetainedPlaybackRuntime 回归用例，检查本仓接口和行为。 |
| `android/app/src/test/kotlin/com/fqapp/fqapp/SystemTtsVoiceSelectionTest.kt` | 28dd120 | 本地 · SystemTtsVoiceSelection 回归用例，检查本仓接口和行为。 |
| `android/app/src/test/kotlin/com/fqapp/fqapp/TtsFileSynthesizerTest.kt` | d5d9843, 28dd120 | 本地 · TtsFileSynthesizer 回归用例，检查本仓接口和行为。 |
| `android/app/src/test/kotlin/com/fqapp/fqapp/TtsUtteranceQueueTest.kt` | 基线 | 本地 · TtsUtteranceQueue 回归用例，检查本仓接口和行为。 |
| `docs/android-system-tts-files.md` | d5d9843, 28dd120, 88456e6, 0f589a2, 4d32eca, 7abf45e, e5cb71d | 本地 · 记录参考提交和实现差异。 |
| `docs/http-tts-chapter-roles-management.md` | 0e3bd15, c5ee35b | 本地 · 记录参考提交和实现差异。 |
| `docs/http-tts-prefetch-cache-resume.md` | d9c9875, ae0c7c3 | 本地 · 记录参考提交和实现差异。 |
| `docs/http-tts-request-compatibility.md` | 7141ed0 | 本地 · 记录参考提交和实现差异。 |
| `docs/tts-mixed-voice-pool.md` | c5ee35b, 9e6ca17, d5d9843 | 本地 · 记录参考提交和实现差异。 |
| `lib/pages/audio_page.dart` | 043acc10, 7abf45e, e5cb71d, 0602543 | 本地 · 朗读入口和后台诊断导航。 |
| `lib/pages/background_playback_diagnostics_page.dart` | 7abf45e, e5cb71d | 本地 · 对照 Legado NG 的诊断与电池设置。 |
| `lib/pages/legado_http_tts_page.dart` | 043acc10, 4f32070, 0e3bd15 | 行为 · BookTtsSourcesScreen 的规则管理，Flutter 导入、预览和确认界面。 |
| `lib/pages/reader/reader_page_configuration.dart` | 043acc10 | 既有 · 阅读页接入与引擎偏好。 |
| `lib/pages/reader/reader_page_listening_launch.dart` | 043acc10 | 既有 · 阅读页接入与引擎偏好。 |
| `lib/pages/reader/reader_page_menu_players.dart` | 043acc10 | 既有 · 阅读页接入与引擎偏好。 |
| `lib/pages/reader_page.dart` | 043acc10 | 既有 · 阅读页接入与引擎偏好。 |
| `lib/pages/settings_page.dart` | 043acc10, 7abf45e, e5cb71d | 本地 · 引擎选择及诊断入口。 |
| `lib/pages/system_tts_settings_page.dart` | 基线 | 既有 · 对照基线已有，未见本轮移植增量。 |
| `lib/pages/tts_player_page.dart` | d41e075, 9ccaffd | 本地 · 独立后台入口和进度条布局。 |
| `lib/services/audio_playback_controller.dart` | afe9da7 | 本地 · 播放会话退出与进度刷新。 |
| `lib/services/audio_preferences.dart` | 043acc10 | 既有 · 阅读页接入与引擎偏好。 |
| `lib/services/background_playback_diagnostics.dart` | 7abf45e | 本地 · 对照 Legado NG 的诊断与电池设置。 |
| `lib/services/legado_http_tts_cache.dart` | d9c9875, 0e3bd15, 9e6ca17 | 重点 · BookReadAloudController 合成重试、缓存复用和淘汰。此处使用 Dart 文件租约。 |
| `lib/services/legado_http_tts_catalog.dart` | 4f32070 | 既有 · 说话人和情绪的本地解析，对应 HttpTtsModels。 |
| `lib/services/legado_http_tts_import.dart` | 4f32070, 0e3bd15 | 行为 · HttpTtsStore 批量刷新，本地导入计划合并与冲突统计。 |
| `lib/services/legado_http_tts_preview.dart` | 4f32070, 0e3bd15 | 本地 · 试听取消和本地播放器接入。 |
| `lib/services/legado_http_tts_rule.dart` | 043acc10, 4f32070, 7141ed0 | 重点 · HttpTtsModels、AnalyzeUrl、HttpTtsSynthesizer 的请求选项和语速基准换算。仅展开白名单变量。 |
| `lib/services/legado_http_tts_store.dart` | 043acc10, 4f32070, 0e3bd15 | 行为 · HttpTtsStore 的来源选择和批量删除，本地串行持久化。 |
| `lib/services/legado_http_tts_synthesizer.dart` | 043acc10, 4f32070, 7141ed0, 0e3bd15, d41e075 | 重点 · HttpTtsSynthesizer 的空白折叠、响应 MIME 判断。Dart 另有响应封装和网络限制。 |
| `lib/services/legado_http_tts_voice.dart` | 0e3bd15, c5ee35b | 行为 · MultiRoleModels 角色选择，本地 JSON 绑定来源及情绪。 |
| `lib/services/narration_checkpoint.dart` | 0602543, d41e075 | 本地 · 本地 JSON 检查点及原子保存。 |
| `lib/services/narration_delivery.dart` | 基线 | 既有 · 对照基线已有，未见本轮移植增量。 |
| `lib/services/narration_mix.dart` | 基线 | 既有 · 对照基线已有，未见本轮移植增量。 |
| `lib/services/narration_restore.dart` | 0602543, d41e075 | 本地 · 按书源恢复暂停会话。 |
| `lib/services/narration_roles.dart` | 基线 | 既有 · 对照基线已有，未见本轮移植增量。 |
| `lib/services/narration_sentence.dart` | 基线 | 既有 · 对照基线已有，未见本轮移植增量。 |
| `lib/services/native_narration.dart` | d41e075, 9ccaffd | 本地 · Dart 与 Kotlin 计划导出和通道协议。 |
| `lib/services/native_player.dart` | 0f589a2, 4d32eca, afe9da7, d807ec6 | 本地 · 平台消息和焦点事件转发。 |
| `lib/services/playback_clock.dart` | 4d32eca | 行为 · SleepTimerController 使用经过时间，Dart 与原生时钟同步。 |
| `lib/services/reader_ai_narration.dart` | 基线 | 既有 · 对照基线已有，未见本轮移植增量。 |
| `lib/services/system_tts.dart` | 043acc10, d9c9875, ae0c7c3, 0e3bd15, c5ee35b, 9e6ca17, d5d9843, 28dd120, 88456e6, 0f589a2, 4d32eca, afe9da7, 0602543, 7bf235f, d41e075, 9ccaffd | 重点 · BookReadAloudController 的单声/多角色预取、跨章预热、语速及暂停偏移。原有直接朗读与 Flutter 生命周期分开看。 |
| `lib/services/system_tts_file_synthesizer.dart` | d5d9843, 28dd120 | 行为 · 系统文件合成、缓存标识和本地 WAV 电平处理。 |
| `lib/services/system_tts_voice_binding.dart` | c5ee35b | 行为 · 系统语音池，本地带版本的引擎和声音标识。 |
| `lib/widgets/audio/audio_floating_capsule.dart` | 043acc10, 0602543 | 本地 · 悬浮播放控件与会话恢复。 |
| `lib/widgets/audio/audio_playback_scope.dart` | 043acc10, 0602543 | 本地 · 播放控制器装配和恢复。 |
| `lib/widgets/audio/tts_atmosphere.dart` | 基线 | 既有 · 对照基线已有，未见本轮移植增量。 |
| `lib/widgets/audio/tts_delivery_sheet.dart` | 基线 | 既有 · 对照基线已有，未见本轮移植增量。 |
| `lib/widgets/audio/tts_live_control_sheet.dart` | 0e3bd15, c5ee35b | 本地 · 朗读设置与角色入口。 |
| `lib/widgets/audio/tts_mix_sheet.dart` | 基线 | 既有 · 对照基线已有，未见本轮移植增量。 |
| `lib/widgets/audio/tts_player_panel.dart` | 基线 | 既有 · 对照基线已有，未见本轮移植增量。 |
| `lib/widgets/audio/tts_roles_sheet.dart` | 0e3bd15, c5ee35b, 9e6ca17 | 行为 · MultiRoleSheets 的角色音源选择，Flutter 编辑器。 |
| `lib/widgets/audio/tts_transcript.dart` | 基线 | 既有 · 对照基线已有，未见本轮移植增量。 |
| `lib/widgets/reader/reader_narration_visibility.dart` | 基线 | 既有 · 对照基线已有，未见本轮移植增量。 |
| `scripts/ci_changes.py` | fda911d | 本地 · Android 服务声明、构建或测试配置。 |
| `scripts/test_native_narration_device.sh` | 0c1c9bd, f33047b | 本地 · Android 服务声明、构建或测试配置。 |
| `test/android_system_file_playback_test.dart` | d5d9843, 28dd120, 88456e6, 0f589a2, 4d32eca, afe9da7, 0602543, 7bf235f, d41e075, 9ccaffd | 本地 · android_system_file_playback 回归用例，检查本仓接口和行为。 |
| `test/audio_floating_capsule_test.dart` | 0602543 | 本地 · audio_floating_capsule 回归用例，检查本仓接口和行为。 |
| `test/audio_playback_settings_sheet_test.dart` | 7abf45e, e5cb71d | 本地 · audio_playback_settings_sheet 回归用例，检查本仓接口和行为。 |
| `test/background_playback_diagnostics_test.dart` | 7abf45e, e5cb71d | 本地 · background_playback_diagnostics 回归用例，检查本仓接口和行为。 |
| `test/legado_http_tts_cache_test.dart` | d9c9875, 0e3bd15, 9e6ca17 | 本地 · legado_http_tts_cache 回归用例，检查本仓接口和行为。 |
| `test/legado_http_tts_management_test.dart` | 4f32070, d9c9875, ae0c7c3, 0e3bd15 | 本地 · legado_http_tts_management 回归用例，检查本仓接口和行为。 |
| `test/legado_http_tts_page_test.dart` | 4f32070, 0e3bd15 | 本地 · legado_http_tts_page 回归用例，检查本仓接口和行为。 |
| `test/legado_http_tts_request_compatibility_test.dart` | 7141ed0, 0e3bd15 | 本地 · legado_http_tts_request_compatibility 回归用例，检查本仓接口和行为。 |
| `test/legado_http_tts_roles_ui_test.dart` | 0e3bd15, c5ee35b, 9e6ca17 | 本地 · legado_http_tts_roles_ui 回归用例，检查本仓接口和行为。 |
| `test/legado_http_tts_selection_test.dart` | 4f32070, d9c9875 | 本地 · legado_http_tts_selection 回归用例，检查本仓接口和行为。 |
| `test/legado_http_tts_test.dart` | 043acc10, 4f32070, 0e3bd15 | 本地 · legado_http_tts 回归用例，检查本仓接口和行为。 |
| `test/legado_http_tts_voice_test.dart` | 0e3bd15 | 本地 · legado_http_tts_voice 回归用例，检查本仓接口和行为。 |
| `test/linux_tts_lifetime_test.py` | 基线 | 本地 · linux_tts_lifetime 回归用例，检查本仓接口和行为。 |
| `test/mixed_tts_playback_test.dart` | c5ee35b, 9e6ca17 | 本地 · mixed_tts_playback 回归用例，检查本仓接口和行为。 |
| `test/narration_checkpoint_test.dart` | 0602543 | 本地 · narration_checkpoint 回归用例，检查本仓接口和行为。 |
| `test/native_narration_test.dart` | d41e075 | 本地 · native_narration 回归用例，检查本仓接口和行为。 |
| `test/native_player_test.dart` | 0f589a2, afe9da7, d807ec6 | 本地 · native_player 回归用例，检查本仓接口和行为。 |
| `test/p1_system_tts_enhancements_test.dart` | d9c9875 | 本地 · p1_system_tts_enhancements 回归用例，检查本仓接口和行为。 |
| `test/playback_clock_test.dart` | 4d32eca | 本地 · playback_clock 回归用例，检查本仓接口和行为。 |
| `test/reader_listen_capsule_test.dart` | 9ccaffd | 本地 · reader_listen_capsule 回归用例，检查本仓接口和行为。 |
| `test/reader_narration_color_test.dart` | 基线 | 本地 · reader_narration_color 回归用例，检查本仓接口和行为。 |
| `test/reader_narration_visibility_test.dart` | 基线 | 本地 · reader_narration_visibility 回归用例，检查本仓接口和行为。 |
| `test/reader_player_tts_control_test.dart` | 基线 | 本地 · reader_player_tts_control 回归用例，检查本仓接口和行为。 |
| `test/system_tts_offline_chapter_test.dart` | 基线 | 本地 · system_tts_offline_chapter 回归用例，检查本仓接口和行为。 |
| `test/system_tts_settings_visual_test.dart` | 基线 | 本地 · system_tts_settings_visual 回归用例，检查本仓接口和行为。 |
| `test/system_tts_test.dart` | 基线 | 本地 · system_tts 回归用例，检查本仓接口和行为。 |
| `test/text_replacement_tts_test.dart` | 基线 | 本地 · text_replacement_tts 回归用例，检查本仓接口和行为。 |
