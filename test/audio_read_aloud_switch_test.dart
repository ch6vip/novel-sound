import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/audio_extra.dart';
import 'package:fqapp/models/audio_time_track.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/pages/audio_read_aloud_art.dart';
import 'package:fqapp/pages/audio_read_aloud_view.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/pages/read_aloud_caption.dart';
import 'package:fqapp/pages/read_aloud_native_background_confirm.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/book_open_preferences.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/listening_session.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_store.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/read_aloud_display.dart';
import 'package:fqapp/services/read_aloud_playback_settings.dart';
import 'package:fqapp/services/read_aloud_background.dart';
import 'package:fqapp/services/read_aloud_scene_assets.dart';
import 'package:fqapp/services/reader_ai_features.dart'
    show PortraitDestination;
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/services/narration_mix.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart';
import 'support/read_aloud_preview.dart';

// flutter test --no-pub --dart-define=AUDIO_READ_ALOUD_CAPTURE_DIR=build/pr-assets/audio-read-aloud test/audio_read_aloud_switch_test.dart
const _boundary = Key('audio-read-aloud-test-surface');
const _methods = MethodChannel('fqapp/system_tts');
const _events = MethodChannel('fqapp/system_tts_events');
const _playerMethods = MethodChannel('fqapp/native_player');
const _first = '山风吹过窗边。';
const _second = '桌上的纸页轻轻翻动。';
const _third = '门外传来清晰的脚步声。';
const _yunxi = 'zh-CN-YunxiNeural';
const _xiaoxiao = 'zh-CN-XiaoxiaoNeural';
const _voices = [
  {'name': _yunxi, 'locale': 'zh-CN', 'label': '云希', 'network': false},
  {'name': _xiaoxiao, 'locale': 'zh-CN', 'label': '晓晓', 'network': false},
];

final _readAloudView = find.byType(AudioReadAloudView);

SystemTtsPlayback _tts(WidgetTester tester) =>
    tester.widget<AudioReadAloudView>(_readAloudView).tts;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  late List<Map<String, Object?>> systemVoices;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    BookOpenPreferences.instance.resetForTest();
    ListeningSession.instance.clear();
    calls = [];
    systemVoices = [];
    messenger.setMockMethodCallHandler(_events, (_) async => null);
    messenger.setMockMethodCallHandler(_playerMethods, (_) async => null);
    messenger.setMockMethodCallHandler(_methods, (call) async {
      calls.add(call);
      return switch (call.method) {
        'initialize' => 4000,
        'fileSynthesisSupported' => false,
        'engines' => <String, Object?>{
          'engines': <Map<String, Object?>>[],
          'defaultEngine': null,
        },
        'voices' => systemVoices,
        _ => null,
      };
    });
  });

  tearDown(() {
    for (final channel in [_methods, _events, _playerMethods]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  List<MethodCall> spoken() =>
      calls.where((call) => call.method == 'speak').toList();

  Future<void> useControl(WidgetTester tester, Finder control) async {
    await tester.ensureVisible(control);
    await _flush(tester);
    await tester.tap(control);
    await _flush(tester);
  }

  testWidgets('scenes wait for speech output and stop on pause', (
    tester,
  ) async {
    const originalDir = String.fromEnvironment('NG_SCENE_DIR');
    if (originalDir.isNotEmpty) {
      final temp = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('ng-render-'),
      ))!;
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      messenger.setMockMethodCallHandler(paths, (_) async => temp.path);
      addTearDown(() async {
        messenger.setMockMethodCallHandler(paths, null);
        await temp.delete(recursive: true);
      });
      await tester.runAsync(() async {
        for (final effect in ReadAloudMotionEffect.values.where(
          (e) => e.isScene,
        )) {
          await ReadAloudSceneAssets.instance.installFromDirectory(
            effect,
            Directory(originalDir),
          );
        }
      });
      expect(tester.takeException(), isNull);
    }
    final backgrounds = ReadAloudBackgroundStore.instance;
    addTearDown(backgrounds.discardPreview);
    final app = await _mount(tester, size: const Size(390, 844));
    app.players.single.emitPosition(const Duration(seconds: 17));
    await _flush(tester);
    await useControl(tester, find.text('朗读'));
    final speech = _tts(tester);
    expect(speech.wantPlay, isTrue);
    expect(speech.outputStarted, isFalse);
    backgrounds.preview(
      const ReadAloudBackgroundSettings(
        kind: ReadAloudBackgroundKind.motion,
        effect: ReadAloudMotionEffect.cats,
      ),
    );
    await tester.pump();
    final animated = find.byKey(
      const ValueKey('read-aloud-background-animated'),
    );
    final still = find.byKey(const ValueKey('read-aloud-background-still'));
    expect(still, findsOneWidget);
    await messenger.handlePlatformMessage(
      _events.name,
      const StandardMethodCodec().encodeSuccessEnvelope({
        'type': 'start',
        'id': (spoken().first.arguments as Map)['id'],
      }),
      (_) {},
    );
    await _flush(tester);
    expect(speech.outputStarted, isTrue);
    for (final effect in ReadAloudMotionEffect.values.where((e) => e.isScene)) {
      backgrounds.preview(backgrounds.value.copyWith(effect: effect));
      await tester.pump();
      if (originalDir.isNotEmpty) {
        final ready = find.byKey(
          const ValueKey('read-aloud-original-scene-ready'),
        );
        for (var i = 0; i < 450 && ready.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        expect(ready, findsOneWidget, reason: effect.name);
      }
      await tester.pump(const Duration(milliseconds: 615));
      expect(animated, findsOneWidget, reason: effect.name);
      await _capture(tester, 'scene-${effect.name}');
      if (originalDir.isNotEmpty && effect == ReadAloudMotionEffect.cats) {
        await tester.pump(const Duration(seconds: 4));
        await _capture(tester, 'scene-cats-playing');
      }
    }
    await tester.tap(find.byKey(const ValueKey('audio-read-aloud-toggle')));
    await _flush(tester);
    expect(speech.outputStarted, isFalse);
    expect(still, findsOneWidget);
    expect(animated, findsNothing);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets(
    'long captions and transcript follow native UTF-16 ranges without truncation',
    (tester) async {
      final app = await _mount(tester);
      final text = "${'山里的风轻轻吹过门外的小路'.padRight(210, '林')}，屋里也安静了。";
      app.contentGate = Completer<ChapterContent>()
        ..complete(
          ChapterContent(blocks: [ChapterParagraph(text, paraIndex: 1)]),
        );
      await useControl(tester, find.text('朗读'));
      final call = spoken()
          .map((e) => e.arguments as Map)
          .firstWhere((a) => a['text'].toString().contains('山里的风'));
      Future<void> emit(String type, int start) async {
        await messenger.handlePlatformMessage(
          _events.name,
          const StandardMethodCodec().encodeSuccessEnvelope({
            'type': type,
            'id': call['id'],
            'start': start,
          }),
          (_) {},
        );
        await _flush(tester);
      }

      await emit('start', 0);
      await emit('range', 190);
      final caption = tester.widget<Text>(
        find.byKey(const ValueKey('audio-read-aloud-caption')),
      );
      expect(caption.data, text);
      expect(caption.maxLines, isNull);
      final scroll = tester.widget<SingleChildScrollView>(
        find.byKey(const ValueKey('read-aloud-caption-scroll')),
      );
      expect(scroll.controller!.offset, greaterThan(0));
      await _capture(tester, 'following-caption');
      await useControl(
        tester,
        find.byKey(const ValueKey('audio-read-aloud-page-text')),
      );
      final transcript = tester.widget<CustomScrollView>(
        find.byKey(const ValueKey('audio-read-aloud-transcript')),
      );
      expect(transcript.controller!.offset, greaterThan(0));
      await _capture(tester, 'following-transcript');
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets('cancelling independent background leaves the session intact', (
    tester,
  ) async {
    await _mount(tester);
    await useControl(tester, find.text('朗读'));
    final tts = _tts(tester);
    expect(tts.wantPlay, isTrue);
    final before = spoken().length;
    await useControl(tester, find.text('更多'));
    await useControl(
      tester,
      find.byKey(const ValueKey('read-aloud-native-background')),
    );
    expect(find.text('启用独立后台朗读？').hitTestable(), findsOneWidget);
    expect(find.text('准备全书').hitTestable(), findsOneWidget);
    expect(
      find.byKey(const ValueKey('read-aloud-native-cast-once')),
      findsNothing,
    );
    expect(find.text('此次准备不会请求 AI 选音。'), findsOneWidget);
    await _capture(tester, 'background-confirm');
    await useControl(tester, find.text('取消'));
    expect(find.text('启用独立后台朗读？'), findsNothing);
    expect(tts.nativePreparing, isFalse);
    expect(tts.nativeBackground, isFalse);
    expect(tts.wantPlay, isTrue);
    expect(spoken().length, before);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  for (final mode in ['light', 'dark', 'eink', 'large']) {
    testWidgets('background single-use casting stays opt-in in $mode', (
      tester,
    ) async {
      await loadReadAloudPreviewFonts(tester);
      const destination = (
        providerId: 'casting-provider',
        modelId: 'casting-model',
        baseUrl: 'https://casting.example.invalid/v1',
      );
      final size = mode == 'large'
          ? const Size(320, 700)
          : const Size(430, 932);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      ReadAloudNativeBackgroundSelection? selection;
      var completed = 0;
      await pumpReaderWidget(
        tester,
        RepaintBoundary(
          key: _boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: _previewTheme(
              AppTheme.createTheme(
                mode == 'dark' ? Brightness.dark : Brightness.light,
                einkMode: mode == 'eink',
              ),
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(mode == 'large' ? 2.2 : 1),
              ),
              child: child!,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    selection = await showReadAloudNativeBackgroundConfirmation(
                      context,
                      chapterCount: 2,
                      castDestination: destination,
                    );
                    completed++;
                  },
                  child: const Text('打开后台确认'),
                ),
              ),
            ),
          ),
        ),
      );
      final checkbox = find.byKey(
        const ValueKey('read-aloud-native-cast-once'),
      );
      final confirm = find.byKey(const ValueKey('read-aloud-native-confirm'));
      Future<void> open() async {
        await useControl(tester, find.text('打开后台确认'));
        expect(tester.widget<CheckboxListTile>(checkbox).value, isFalse);
      }

      await open();
      expect(find.textContaining(destination.providerId), findsOneWidget);
      expect(find.textContaining(destination.modelId), findsOneWidget);
      expect(find.textContaining(destination.baseUrl), findsOneWidget);
      expect(find.textContaining('本次最多处理 2 章'), findsOneWidget);
      expect(find.textContaining('少量短对白'), findsOneWidget);
      expect(find.textContaining('可能按章收费'), findsOneWidget);
      expect(find.textContaining('已有绑定保持不变'), findsOneWidget);
      expect(find.textContaining('取消准备会保留'), findsOneWidget);
      await _capture(tester, 'background-casting-$mode');
      await useControl(tester, confirm);
      expect(completed, 1);
      expect(selection, isNotNull);
      expect(selection!.castDestination, isNull);
      expect(selection!.storyboardDestination, isNull);

      await open();
      await useControl(tester, checkbox);
      expect(tester.widget<CheckboxListTile>(checkbox).value, isTrue);
      await useControl(tester, checkbox);
      await useControl(tester, confirm);
      expect(completed, 2);
      expect(selection!.castDestination, isNull);

      await open();
      await useControl(tester, checkbox);
      await useControl(tester, find.text('取消'));
      expect(completed, 3);
      expect(selection, isNull);

      await open();
      await useControl(tester, checkbox);
      expect(find.text('准备并单次选音'), findsOneWidget);
      await useControl(tester, confirm);
      expect(completed, 4);
      expect(selection!.castDestination, destination);
      expect(selection!.storyboardDestination, isNull);

      await open();
      await useControl(tester, find.text('取消'));
      expect(completed, 5);
      expect(selection, isNull);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant({TargetPlatform.android}));
  }

  for (final mode in ['light', 'dark', 'eink', 'large']) {
    testWidgets('background storyboard consent stays independent in $mode', (
      tester,
    ) async {
      await loadReadAloudPreviewFonts(tester);
      const first = (
        providerId: 'shared-ai-provider',
        modelId: 'shared-ai-model',
        baseUrl: 'https://shared.example.invalid/v1',
      );
      const second = (
        providerId: 'storyboard-provider',
        modelId: 'storyboard-model',
        baseUrl: 'https://storyboard.example.invalid/v1',
      );
      PortraitDestination? castDestination = first;
      PortraitDestination? storyboardDestination = first;
      ReadAloudNativeBackgroundSelection? selection;
      bool? windowsAccepted;
      var active = true;
      final size = mode == 'large'
          ? const Size(320, 700)
          : const Size(430, 932);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpReaderWidget(
        tester,
        RepaintBoundary(
          key: _boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: _previewTheme(
              AppTheme.createTheme(
                mode == 'dark' ? Brightness.dark : Brightness.light,
                einkMode: mode == 'eink',
              ),
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(mode == 'large' ? 2.2 : 1),
              ),
              child: child!,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => Column(
                  children: [
                    TextButton(
                      onPressed: () async {
                        selection =
                            await showReadAloudNativeBackgroundConfirmation(
                              context,
                              chapterCount: 2,
                              castDestination: castDestination,
                              storyboardDestination: storyboardDestination,
                            );
                      },
                      child: const Text('打开双重授权'),
                    ),
                    TextButton(
                      onPressed: () async {
                        windowsAccepted =
                            await showReadAloudNativeStoryboardWindowsConfirmation(
                              context,
                              chapterTitle: '第三章 山雨将至',
                              requests: 3,
                              maximumRequests: 6,
                              current: () => active,
                            );
                      },
                      child: const Text('打开长章确认'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final cast = find.byKey(const ValueKey('read-aloud-native-cast-once'));
      final storyboard = find.byKey(
        const ValueKey('read-aloud-native-storyboard-once'),
      );
      final confirm = find.byKey(const ValueKey('read-aloud-native-confirm'));
      Future<void> open() async {
        await useControl(tester, find.text('打开双重授权'));
        if (castDestination != null) {
          expect(tester.widget<CheckboxListTile>(cast).value, isFalse);
        }
        if (storyboardDestination != null) {
          expect(tester.widget<CheckboxListTile>(storyboard).value, isFalse);
        }
      }

      await open();
      expect(find.textContaining(first.baseUrl), findsOneWidget);
      expect(find.textContaining(first.providerId), findsOneWidget);
      expect(find.textContaining('普通章节含重试最多请求 2 次'), findsOneWidget);
      expect(find.textContaining('正文、前章末尾'), findsOneWidget);
      expect(find.textContaining('已有人物与声音阶段'), findsOneWidget);
      expect(find.textContaining('逐次可能收费'), findsOneWidget);
      expect(find.textContaining('保留已有分镜和手动修改'), findsOneWidget);
      await tester.ensureVisible(storyboard);
      await _flush(tester);
      await _capture(tester, 'background-storyboard-$mode');
      await useControl(tester, confirm);
      expect(selection!.castDestination, isNull);
      expect(selection!.storyboardDestination, isNull);

      await open();
      await useControl(tester, storyboard);
      expect(find.text('准备并生成分镜'), findsOneWidget);
      await useControl(tester, confirm);
      expect(selection!.castDestination, isNull);
      expect(selection!.storyboardDestination, first);
      expect(selection!.storyboardOnDemand, isFalse);

      await open();
      await useControl(tester, storyboard);
      final live = find.byKey(const ValueKey('read-aloud-native-board-live'));
      expect(tester.widget<CheckboxListTile>(live).value, isFalse);
      await useControl(tester, live);
      expect(find.text('按播放进度生成'), findsOneWidget);
      await _capture(tester, 'background-storyboard-live-$mode');
      final resume = find.byKey(
        const ValueKey('read-aloud-native-board-resume'),
      );
      expect(tester.widget<CheckboxListTile>(resume).value, isFalse);
      await useControl(tester, resume);
      await _capture(tester, 'background-storyboard-resume-$mode');
      await useControl(tester, live);
      expect(resume, findsNothing);
      await useControl(tester, live);
      expect(tester.widget<CheckboxListTile>(resume).value, isFalse);
      await useControl(tester, resume);
      await useControl(tester, confirm);
      expect(selection!.storyboardDestination, first);
      expect(selection!.storyboardOnDemand, isTrue);
      expect(selection!.resumeStoryboard, isTrue);

      await open();
      await useControl(tester, cast);
      await useControl(tester, confirm);
      expect(selection!.castDestination, first);
      expect(selection!.storyboardDestination, isNull);

      await open();
      await useControl(tester, cast);
      await useControl(tester, storyboard);
      expect(find.text('准备并生成分镜及选音'), findsOneWidget);
      await useControl(tester, storyboard);
      await useControl(tester, confirm);
      expect(selection!.castDestination, first);
      expect(selection!.storyboardDestination, isNull);

      await open();
      await useControl(tester, cast);
      await useControl(tester, storyboard);
      await useControl(tester, confirm);
      expect(selection!.castDestination, first);
      expect(selection!.storyboardDestination, first);

      await open();
      await useControl(tester, cast);
      await useControl(tester, storyboard);
      await useControl(tester, find.text('取消'));
      expect(selection, isNull);

      storyboardDestination = second;
      await open();
      expect(find.textContaining(first.baseUrl), findsOneWidget);
      expect(find.textContaining(second.baseUrl), findsOneWidget);
      await useControl(tester, confirm);
      expect(selection!.castDestination, isNull);
      expect(selection!.storyboardDestination, isNull);

      castDestination = null;
      await open();
      expect(cast, findsNothing);
      expect(find.textContaining(second.baseUrl), findsOneWidget);
      await useControl(tester, storyboard);
      await useControl(tester, confirm);
      expect(selection!.castDestination, isNull);
      expect(selection!.storyboardDestination, second);

      storyboardDestination = null;
      await open();
      expect(cast, findsNothing);
      expect(storyboard, findsNothing);
      await useControl(tester, confirm);
      expect(selection!.castDestination, isNull);
      expect(selection!.storyboardDestination, isNull);

      final windowsConfirm = find.byKey(
        const ValueKey('read-aloud-native-storyboard-windows-confirm'),
      );
      final windowsCancel = find.byKey(
        const ValueKey('read-aloud-native-storyboard-windows-cancel'),
      );
      await useControl(tester, find.text('打开长章确认'));
      expect(find.textContaining('第三章 山雨将至'), findsOneWidget);
      expect(find.textContaining('分成 3 段依次发送，含重试最多 6 次'), findsOneWidget);
      await _capture(tester, 'background-storyboard-windows-$mode');
      await useControl(tester, windowsCancel);
      expect(windowsAccepted, isFalse);

      await useControl(tester, find.text('打开长章确认'));
      await tester.binding.handlePopRoute();
      await _flush(tester);
      expect(windowsAccepted, isFalse);

      await useControl(tester, find.text('打开长章确认'));
      await useControl(tester, windowsConfirm);
      expect(windowsAccepted, isTrue);

      await useControl(tester, find.text('打开长章确认'));
      active = false;
      await useControl(tester, windowsConfirm);
      expect(windowsAccepted, isFalse);
      await useControl(tester, find.text('打开长章确认'));
      expect(windowsConfirm, findsNothing);
      expect(windowsAccepted, isFalse);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant({TargetPlatform.android}));
  }

  testWidgets('display switches persist and lock paging to cover', (
    tester,
  ) async {
    await _mount(tester);
    await useControl(tester, find.text('朗读'));
    final tts = _tts(tester);
    await useControl(tester, find.text('更多'));
    expect(find.text('朗读设置'), findsOneWidget);
    await _capture(tester, 'settings');
    for (final key in ['liquid-false', 'cover', 'pages', 'simple-true']) {
      await useControl(tester, find.byKey(ValueKey('read-aloud-setting-$key')));
    }
    await _capture(tester, 'display-settings');
    await useControl(tester, find.byTooltip('关闭朗读设置'));
    expect(find.byKey(const ValueKey('audio-read-aloud-cover')), findsNothing);
    expect(
      find.byKey(const ValueKey('audio-read-aloud-page-text')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('read-aloud-simple')), findsOneWidget);
    await tester.drag(
      find.byKey(const ValueKey('read-aloud-simple')),
      const Offset(-330, 0),
    );
    await _flush(tester);
    expect(
      find.byKey(const ValueKey('audio-read-aloud-transcript')),
      findsNothing,
    );
    final restored = ReadAloudDisplay();
    await restored.load();
    expect(restored[ReadAloudOption.pages], isFalse);
    expect(restored[ReadAloudOption.cover], isFalse);
    expect(restored[ReadAloudOption.simple], isTrue);
    expect(restored.liquid, isFalse);
    restored.dispose();
    expect(tts.wantPlay, isTrue);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('recommended accessibility timeout delays idle controls', (
    tester,
  ) async {
    const background = MethodChannel('fqapp/read_aloud_background');
    messenger.setMockMethodCallHandler(
      background,
      (call) async => call.method == 'recommendedTimeout' ? 18000 : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(background, null));
    await _mount(tester);
    await useControl(tester, find.text('朗读'));
    await useControl(tester, find.text('更多'));
    await useControl(
      tester,
      find.byKey(const ValueKey('read-aloud-setting-autoHide')),
    );
    await useControl(tester, find.byTooltip('关闭朗读设置'));
    final expand = find.byKey(const ValueKey('read-aloud-expand'));
    await tester.pump(const Duration(seconds: 7));
    expect(expand, findsNothing);
    await tester.pump(const Duration(seconds: 12));
    await _flush(tester);
    expect(expand.hitTestable(), findsOneWidget);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('cache and log drawers keep the narrow player paused', (
    tester,
  ) async {
    await _mount(tester, size: const Size(320, 720), textScale: 1.5);
    await useControl(tester, find.byTooltip('暂停'));
    await useControl(tester, find.text('朗读'));
    await useControl(tester, find.text('更多'));
    await useControl(tester, find.text('任务日志'));
    expect(find.byKey(const ValueKey('read-aloud-task-log')), findsOneWidget);
    await _capture(tester, 'task-log');
    await useControl(tester, find.byTooltip('关闭朗读任务日志'));
    await useControl(tester, find.text('音频缓存容量与清理'));
    expect(
      find.byKey(const ValueKey('read-aloud-cache-panel')),
      findsOneWidget,
    );
    await _capture(tester, 'cache');
    await useControl(tester, find.byTooltip('关闭朗读音频缓存'));
    await useControl(tester, find.byTooltip('关闭朗读设置'));
    expect(_tts(tester).wantPlay, isFalse);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('dialogue live preview, reset and local storyboard navigation', (
    tester,
  ) async {
    await _mount(tester, withDialogue: true);
    await useControl(tester, find.byTooltip('暂停'));
    await useControl(tester, find.text('朗读'));
    final tts = _tts(tester);
    final mode = find.byKey(const ValueKey('audio-read-aloud-mode'));
    await useControl(tester, mode);
    await useControl(
      tester,
      find.byKey(const ValueKey('audio-read-aloud-multi')),
    );
    expect(
      find.byKey(const ValueKey('read-aloud-stage-voices')),
      findsOneWidget,
    );
    await useControl(tester, find.byTooltip('关闭朗读模式'));
    await useControl(
      tester,
      find.byKey(const ValueKey('audio-read-aloud-page-dialogue')),
    );
    await useControl(tester, find.text('更多'));
    await useControl(tester, find.text('对白设置'));
    await useControl(
      tester,
      find.byKey(const ValueKey('read-aloud-setting-reveal')),
    );
    final slider = find.byKey(const ValueKey('read-aloud-dialogue-font'));
    await tester.ensureVisible(slider);
    await _flush(tester);
    await tester.drag(slider, const Offset(80, 0));
    await _flush(tester);
    final saved = ReadAloudDisplay();
    await saved.load();
    expect(saved[ReadAloudOption.reveal], isTrue);
    expect(
      saved.scale(DialogueScale.font),
      greaterThan(DialogueScale.font.initial),
    );
    saved.dispose();
    await _capture(tester, 'dialogue-options');
    await useControl(tester, find.text('还原'));
    final reset = ReadAloudDisplay();
    await reset.load();
    expect(reset[ReadAloudOption.reveal], isFalse);
    expect(reset.scale(DialogueScale.font), DialogueScale.font.initial);
    reset.dispose();
    await useControl(tester, find.byTooltip('返回朗读设置'));
    await useControl(tester, find.byTooltip('关闭朗读设置'));
    await useControl(tester, mode);
    await useControl(tester, find.byTooltip('引擎设置'));
    expect(find.text('预取并发数'), findsOneWidget);
    await _capture(tester, 'engine-settings');
    await useControl(tester, find.byTooltip('返回朗读模式'));
    expect(find.text('多人模式'), findsOneWidget);
    expect(find.text('多人朗读'), findsOneWidget);
    expect(find.text('分镜结果'), findsOneWidget);
    expect(find.text('查看当前书的分镜缓存与片段路由'), findsOneWidget);
    expect(find.byIcon(Icons.movie_rounded), findsOneWidget);
    await useControl(
      tester,
      find.byKey(const ValueKey('read-aloud-stage-voices')),
    );
    expect(tts.roles!.stagedVoices, isFalse);
    final reloaded = tts.roles!.draft()..stagedVoices = true;
    await reloaded.load();
    expect(reloaded.stagedVoices, isFalse);
    await useControl(
      tester,
      find.byKey(const ValueKey('read-aloud-thought-effect')),
    );
    expect(tts.thoughtEnabled, isFalse);
    await useControl(tester, find.text('分镜结果'));
    expect(find.text('分镜'), findsOneWidget);
    expect(find.textContaining('尚未生成'), findsOneWidget);
    await _capture(tester, 'storyboard-catalog');
    await useControl(
      tester,
      find.byKey(const ValueKey('read-aloud-story-cache-current-uncached')),
    );
    expect(find.text('生成分镜'), findsOneWidget);
    await _capture(tester, 'storyboard');
    await useControl(
      tester,
      find.byKey(const ValueKey('read-aloud-story-preview-0')),
    );
    expect(find.text('生成分镜'), findsNothing);
    expect(tts.wantPlay, isFalse);
    expect(spoken(), isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('idle hide waits for playback and restores on pause', (
    tester,
  ) async {
    await _mount(tester);
    await useControl(tester, find.text('朗读'));
    final tts = _tts(tester);
    await useControl(tester, find.text('更多'));
    await useControl(
      tester,
      find.byKey(const ValueKey('read-aloud-setting-autoHide')),
    );
    await tester.pump(const Duration(seconds: 6));
    expect(find.byKey(const ValueKey('read-aloud-expand')), findsNothing);
    await useControl(tester, find.byTooltip('关闭朗读设置'));
    await tester.pump(const Duration(seconds: 5));
    await _flush(tester);
    final expand = find.byKey(const ValueKey('read-aloud-expand'));
    expect(expand.hitTestable(), findsOneWidget);
    await _capture(tester, 'idle-player');
    await tester.longPress(expand);
    await tester.pump();
    expect(tts.wantPlay, isFalse);
    expect(
      find.descendant(of: expand, matching: find.byIcon(Icons.pause)),
      findsOneWidget,
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(expand.hitTestable(), findsOneWidget);
    await _flush(tester);
    expect(tts.wantPlay, isFalse);
    expect(
      find.byKey(const ValueKey('audio-read-aloud-toggle')).hitTestable(),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 6));
    expect(expand, findsNothing);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets(
    'cover mode captures the actual transcript viewport before opening text',
    (tester) async {
      await _mount(tester, size: const Size(320, 720), textScale: 1.5);
      await tester.tap(find.text('朗读'));
      await _flush(tester);
      final playback = _tts(tester);
      final original = playback.playbackSettings.readByPage;
      try {
        final measured = find.byKey(
          const ValueKey('read-aloud-measured-transcript-viewport'),
          skipOffstage: false,
        );
        expect(measured, findsOneWidget);
        final bodySize = tester.getSize(measured);
        expect(bodySize.height, greaterThan(0));
        expect(playback.readAloudPageLayout!.viewport, bodySize);
        expect(
          playback.readAloudPageLayout!.scaler.scale(17),
          closeTo(25.5, .01),
        );
        await playback.setReadAloudPlaybackOption(
          ReadAloudPlaybackOption.readByPage,
          true,
        );
        await _flush(tester);
        expect(playback.readAloudPageRanges, isNotEmpty);
        await tester.tap(
          find.byKey(const ValueKey('audio-read-aloud-page-text')),
        );
        await _flush(tester);
        final visible = find
            .byKey(const ValueKey('read-aloud-transcript-viewport'))
            .hitTestable();
        expect(visible, findsOneWidget);
        expect(tester.getSize(visible), bodySize);
        expect(playback.readAloudPageLayout!.viewport, bodySize);
        expect(tester.takeException(), isNull);
      } finally {
        await playback.setReadAloudPlaybackOption(
          ReadAloudPlaybackOption.readByPage,
          original,
        );
      }
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  for (final configuration in [
    (name: 'phone', size: const Size(430, 932), scale: 1.0),
    (name: 'narrow', size: const Size(320, 720), scale: 1.5),
    (name: 'wide', size: const Size(1100, 760), scale: 1.0),
  ]) {
    testWidgets(
      'control visibility preserves cover and caption geometry (${configuration.name})',
      (tester) async {
        await _mount(
          tester,
          size: configuration.size,
          textScale: configuration.scale,
        );
        await useControl(tester, find.text('朗读'));
        final tts = _tts(tester);
        await useControl(tester, find.text('更多'));
        await useControl(
          tester,
          find.byKey(const ValueKey('read-aloud-setting-autoHide')),
        );
        await useControl(tester, find.byTooltip('关闭朗读设置'));
        final cover = find.byKey(const ValueKey('audio-read-aloud-cover'));
        final caption = find.byKey(const ValueKey('read-aloud-card'));
        final title = find.byKey(const ValueKey('audio-read-aloud-book-title'));
        final before = [
          tester.getRect(cover),
          tester.getRect(caption),
          tester.getRect(title),
        ];
        final spokenBefore = spoken().length;
        final offsetBefore = tts.spokenOffset;
        await tester.pump(const Duration(seconds: 5));
        await _flush(tester);
        final expand = find.byKey(const ValueKey('read-aloud-expand'));
        expect(expand.hitTestable(), findsOneWidget);
        expect(tester.getRect(cover), before[0]);
        expect(tester.getRect(caption), before[1]);
        expect(tester.getRect(title), before[2]);
        expect(
          find.byKey(const ValueKey('audio-read-aloud-toggle')).hitTestable(),
          findsNothing,
        );
        await _capture(tester, 'stable-controls-hidden-${configuration.name}');
        await tester.tap(expand);
        await _flush(tester);
        expect(tester.getRect(cover), before[0]);
        expect(tester.getRect(caption), before[1]);
        expect(tester.getRect(title), before[2]);
        expect(tts.spokenOffset, offsetBefore);
        expect(tts.wantPlay, isTrue);
        expect(spoken().length, spokenBefore);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({TargetPlatform.android}),
    );
  }

  for (final configuration in [
    (name: 'phone', size: const Size(430, 932), scale: 1.0),
    (name: 'narrow', size: const Size(320, 720), scale: 1.5),
    (name: 'wide', size: const Size(1100, 760), scale: 1.0),
  ]) {
    testWidgets(
      'hidden controls expand the transcript viewport (${configuration.name})',
      (tester) async {
        await _mount(
          tester,
          size: configuration.size,
          textScale: configuration.scale,
        );
        await useControl(tester, find.text('朗读'));
        await useControl(tester, find.text('更多'));
        await useControl(
          tester,
          find.byKey(const ValueKey('read-aloud-setting-autoHide')),
        );
        await useControl(tester, find.byTooltip('关闭朗读设置'));
        if (configuration.name != 'wide') {
          await useControl(
            tester,
            find.byKey(const ValueKey('audio-read-aloud-page-text')),
          );
        }
        final viewport = find.byKey(
          const ValueKey('read-aloud-transcript-viewport'),
        );
        final before = tester.getRect(viewport);
        final playback = _tts(tester);
        final spokenBefore = spoken().length;
        final offsetBefore = playback.spokenOffset;
        await tester.pump(const Duration(seconds: 5));
        await _flush(tester);
        final after = tester.getRect(viewport);
        expect(after.top, lessThan(before.top));
        expect(after.height, greaterThan(before.height));
        if (configuration.name != 'wide') {
          expect(
            tester
                .getSize(
                  find.byKey(const ValueKey('read-aloud-transcript-top-inset')),
                )
                .height,
            0,
          );
          expect(
            tester
                .getSize(
                  find.byKey(
                    const ValueKey('read-aloud-transcript-bottom-inset'),
                  ),
                )
                .height,
            48,
          );
        }
        await _capture(tester, 'expanded-transcript-${configuration.name}');
        await tester.tap(find.byKey(const ValueKey('read-aloud-expand')));
        await _flush(tester);
        expect(tester.getRect(viewport), before);
        expect(playback.spokenOffset, offsetBefore);
        expect(playback.wantPlay, isTrue);
        expect(spoken().length, spokenBefore);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({TargetPlatform.android}),
    );
  }

  testWidgets('slow page drags use the NG 64dp threshold in both directions', (
    tester,
  ) async {
    await _mount(tester);
    await useControl(tester, find.text('朗读'));
    final pager = find.byKey(const ValueKey('read-aloud-pages'));
    final controller = tester.widget<PageView>(pager).controller!;
    final playback = _tts(tester);
    final spokenBefore = spoken().length;
    await tester.timedDrag(
      pager,
      const Offset(-50, 0),
      const Duration(seconds: 3),
    );
    await _flush(tester);
    expect(controller.page, closeTo(0, .001));
    await tester.timedDrag(
      pager,
      const Offset(-100, 0),
      const Duration(seconds: 3),
    );
    await _flush(tester);
    expect(controller.page, closeTo(1, .001));
    await tester.timedDrag(
      pager,
      const Offset(100, 0),
      const Duration(seconds: 3),
    );
    await _flush(tester);
    expect(controller.page, closeTo(0, .001));
    expect(playback.wantPlay, isTrue);
    expect(spoken().length, spokenBefore);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('horizontal wheel scroll starts from the toolbar-selected page', (
    tester,
  ) async {
    await _mount(tester);
    await useControl(tester, find.text('朗读'));
    final pager = find.byKey(const ValueKey('read-aloud-pages'));
    final controller = tester.widget<PageView>(pager).controller!;
    await useControl(
      tester,
      find.byKey(const ValueKey('audio-read-aloud-page-text')),
    );
    expect(controller.page, closeTo(1, .001));
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(pager),
        scrollDelta: const Offset(-80, 0),
      ),
    );
    await _flush(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.position.isScrollingNotifier.value, isFalse);
    expect(controller.page, closeTo(0, .001));
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('motion shade softens only for an empty immersive cover', (
    tester,
  ) async {
    await _mount(tester);
    await useControl(tester, find.text('朗读'));
    final backgrounds = ReadAloudBackgroundStore.instance;
    addTearDown(backgrounds.discardPreview);
    backgrounds.preview(
      const ReadAloudBackgroundSettings(
        kind: ReadAloudBackgroundKind.motion,
        effect: ReadAloudMotionEffect.fluid,
        fluidIntensity: 0,
      ),
    );
    await useControl(tester, find.text('更多'));
    for (final option in [
      ReadAloudOption.autoHide,
      ReadAloudOption.cover,
      ReadAloudOption.bookName,
      ReadAloudOption.subtitle,
    ]) {
      await useControl(
        tester,
        find.byKey(ValueKey('read-aloud-setting-${option.name}')),
      );
    }
    await useControl(tester, find.byTooltip('关闭朗读设置'));
    final shade = find.byKey(const ValueKey('read-aloud-control-shade'));
    expect(tester.widget<AnimatedOpacity>(shade).opacity, 1);
    await tester.pump(const Duration(seconds: 5));
    await _flush(tester);
    expect(tester.widget<AnimatedOpacity>(shade).opacity, .26);
    await _capture(tester, 'immersive-background-shade');
    await tester.tap(find.byKey(const ValueKey('read-aloud-expand')));
    await _flush(tester);
    expect(tester.widget<AnimatedOpacity>(shade).opacity, 1);
    await useControl(
      tester,
      find.byKey(const ValueKey('audio-read-aloud-page-text')),
    );
    await tester.pump(const Duration(seconds: 5));
    await _flush(tester);
    expect(tester.widget<AnimatedOpacity>(shade).opacity, 1);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('simple subtitle reserves two lines without moving the cover', (
    tester,
  ) async {
    await _mount(tester);
    await useControl(tester, find.text('朗读'));
    final cover = find.byKey(const ValueKey('audio-read-aloud-cover'));
    final before = tester.getRect(cover);
    await useControl(tester, find.text('更多'));
    await useControl(
      tester,
      find.byKey(const ValueKey('read-aloud-setting-simple-true')),
    );
    await useControl(tester, find.byTooltip('关闭朗读设置'));
    expect(tester.getRect(cover), before);
    final scroll = tester.widget<SingleChildScrollView>(
      find.byKey(const ValueKey('read-aloud-caption-scroll')),
    );
    expect(
      tester.getSize(find.byType(ReadAloudFollowingCaption)).height,
      closeTo(58, .1),
    );
    expect(
      scroll.controller!.position.viewportDimension,
      lessThanOrEqualTo(58),
    );
    final indicator = find.byKey(
      const ValueKey('read-aloud-chapter-indicator'),
    );
    expect(tester.getSize(indicator), const Size(14, 16));
    expect(
      find.descendant(of: indicator, matching: find.byType(Container)),
      findsNWidgets(4),
    );
    await _capture(tester, 'simple-two-line-player');
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets(
    'wide layout keeps text alongside cover and restores portrait pages',
    (tester) async {
      await _mount(tester, size: const Size(1100, 760));
      await useControl(tester, find.text('朗读'));
      final cover = find.byKey(const ValueKey('audio-read-aloud-cover'));
      final transcript = find.byKey(
        const ValueKey('audio-read-aloud-transcript'),
      );
      expect(cover.hitTestable(), findsOneWidget);
      expect(transcript.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(cover).right,
        lessThan(tester.getRect(transcript).left),
      );
      await _capture(tester, 'wide');
      tester.view.physicalSize = const Size(430, 932);
      await tester.binding.setSurfaceSize(const Size(430, 932));
      await _flush(tester);
      expect(
        find.byKey(const ValueKey('audio-read-aloud-page-text')),
        findsOneWidget,
      );
      expect(cover.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets('eink catalog order, timer and rate apply to the paused book', (
    tester,
  ) async {
    einkModeNotifier.value = true;
    addTearDown(() => einkModeNotifier.value = false);
    await _mount(tester);
    await useControl(tester, find.byTooltip('暂停'));
    await useControl(tester, find.text('朗读'));
    final tts = _tts(tester);
    await _capture(tester, 'eink');
    await useControl(tester, find.text('目录'));
    await useControl(tester, find.byTooltip('改为倒序'));
    expect(tts.directory.first.itemId, 'novel-2');
    expect(tts.chapter.itemId, 'novel-1');
    await _capture(tester, 'eink-catalog');
    await useControl(tester, find.byTooltip('改为正序'));
    await useControl(
      tester,
      find.byKey(const ValueKey('read-aloud-catalog-novel-2')),
    );
    expect(tts.chapter.itemId, 'novel-2');
    await useControl(tester, find.text('定时'));
    await useControl(tester, find.text('60分'));
    expect(tts.sleepRemaining!.inMinutes, inInclusiveRange(59, 60));
    await _capture(tester, 'eink-timer');
    await tester.binding.handlePopRoute();
    await _flush(tester);
    await useControl(tester, find.text('1.0x'));
    await useControl(tester, find.text('5.0x'));
    expect(tts.rate, 5);
    expect((await SystemTtsPreferences.load()).safeRate, 5);
    expect(tts.wantPlay, isFalse);
    expect(spoken(), isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets(
    'paused recording switches to mapped text without starting speech',
    (tester) async {
      final app = await _mount(tester);
      final audio = app.players.single;
      audio.emitPosition(const Duration(seconds: 17));
      await _flush(tester);
      await tester.tap(find.byTooltip('暂停'));
      await _flush(tester);
      expect(audio.isPlaying, isFalse);
      await tester.tap(find.text('朗读'));
      await _flush(tester);

      expect(_readAloudView, findsOneWidget);
      final tts = _tts(tester);
      expect(tts.book.bookId, 'novel-book');
      expect(tts.chapter.itemId, 'novel-1');
      expect(tts.isHttpTts, isFalse);
      expect(tts.wantPlay, isFalse);
      expect(
        tts.spokenText.substring(tts.physicalSpokenOffset),
        startsWith(_second),
      );
      expect(spoken(), isEmpty);
      expect(audio.isPlaying, isFalse);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('听书'));
      await _flush(tester);
      expect(_readAloudView, findsNothing);
      expect(app.players.last.isPlaying, isFalse);
      // The second sentence starts at 15s, but the recording was paused at 17s.
      expect(app.players.last.position, const Duration(seconds: 17));
      final bars = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
        find.byKey(const ValueKey('audio-listening-system-bars')),
      );
      expect(bars.value.statusBarIconBrightness, Brightness.dark);
      expect(tts.wantPlay, isFalse);
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'playing recording yields to speech and resumes at the mapped range',
    (tester) async {
      final app = await _mount(tester);
      final audio = app.players.single;
      audio.emitPosition(const Duration(seconds: 17));
      await _flush(tester);
      expect(audio.isPlaying, isTrue);
      await tester.tap(find.text('朗读'));
      await _flush(tester);

      expect(_readAloudView, findsOneWidget);
      final tts = _tts(tester);
      expect(tts.wantPlay, isTrue);
      expect(audio.isPlaying, isFalse);
      expect(spoken(), isNotEmpty);
      expect((spoken().first.arguments as Map)['text'], startsWith(_second));
      await tester.tap(
        find.byKey(const ValueKey('audio-read-aloud-page-text')),
      );
      await _flush(tester);
      await tester.tap(
        find.byKey(const ValueKey('audio-read-aloud-next-sentence')),
      );
      await _flush(tester);
      expect(
        tts.spokenText.substring(tts.physicalSpokenOffset),
        startsWith(_third),
      );
      final stopsBeforeReturn = calls.where((c) => c.method == 'stop').length;

      await tester.tap(find.text('听书'));
      await _flush(tester);
      expect(_readAloudView, findsNothing);
      expect(app.players.last.isPlaying, isTrue);
      expect(app.players.last.position, const Duration(seconds: 30));
      expect(tts.wantPlay, isFalse);
      expect(
        calls.where((c) => c.method == 'stop').length,
        greaterThan(stopsBeforeReturn),
      );
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets('paused engine change preserves the sentence and silence', (
    tester,
  ) async {
    final rules = LegadoHttpTtsStore.instance..resetForTest();
    addTearDown(rules.resetForTest);
    await rules.saveRule(
      LegadoHttpTtsRule.fromJson({
        'id': 'test',
        'name': '测试在线声音',
        'url':
            'https://example.invalid/tts?t={{speakTextEncoded}}&voice={{currentToneID}}',
        'speakersJson': [
          {'toneID': 'rain', 'speakerName': '雨声'},
        ],
      }),
    );
    final app = await _mount(tester);
    app.players.single.emitPosition(const Duration(seconds: 17));
    await _flush(tester);
    await tester.tap(find.byTooltip('暂停'));
    await _flush(tester);
    await tester.tap(find.text('朗读'));
    await _flush(tester);
    final start = _tts(tester).physicalSpokenOffset;
    for (final engine in ['http', 'system']) {
      final previous = _tts(tester);
      await tester.tap(find.byKey(const ValueKey('audio-read-aloud-mode')));
      await _flush(tester);
      expect(find.text('朗读模式'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('audio-read-aloud-engine')));
      await _flush(tester);
      await tester.tap(find.byKey(ValueKey('listen-engine-$engine')));
      await _flush(tester);
      expect(previous.closed, isTrue);
      expect(_tts(tester).isHttpTts, engine == 'http');
      if (engine == 'http') {
        final playback = _tts(tester);
        await tester.tap(
          find.byKey(const ValueKey('audio-read-aloud-speaker')),
        );
        await _flush(tester);
        expect(find.text('雨声'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('audio-read-aloud-voice-rain')),
        );
        await _flush(tester);
        expect(_tts(tester), same(playback));
        expect(playback.httpVoiceId, 'rain');
        expect(find.text('发音人 · 雨声'), findsOneWidget);
        expect(rules.selectedRule?.selectedToneId, isNull);
      }
      expect(_tts(tester).physicalSpokenOffset, start);
      expect(_tts(tester).wantPlay, isFalse);
      expect(spoken(), isEmpty);
    }
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets(
    'cancelled progress drag discards its preview and release seeks once',
    (tester) async {
      final app = await _mount(tester, withDialogue: true);
      app.players.single.emitPosition(const Duration(seconds: 17));
      await _flush(tester);
      await tester.tap(find.text('朗读'));
      await _flush(tester);
      await tester.tap(find.byKey(const ValueKey('audio-read-aloud-toggle')));
      await _flush(tester);
      final tts = _tts(tester);
      final offset = tts.physicalSpokenOffset;
      final calls = spoken().length;
      final progress = find.byKey(const ValueKey('audio-read-aloud-progress'));
      final start = tester.widget<Slider>(progress).value;
      final bounds = tester.getRect(progress);
      final end = start > 0
          ? bounds.centerLeft + const Offset(5, 0)
          : bounds.centerRight - const Offset(5, 0);
      final drag = await tester.startGesture(bounds.center);
      await drag.moveTo(Offset.lerp(bounds.center, end, .5)!);
      await tester.pump();
      await drag.moveTo(end);
      await tester.pump();
      expect(tester.widget<Slider>(progress).value, isNot(start));
      expect(tts.physicalSpokenOffset, offset);
      await drag.cancel();
      await _flush(tester);
      expect(tester.widget<Slider>(progress).value, start);
      expect(tts.physicalSpokenOffset, offset);
      await tester.tapAt(end);
      await _flush(tester);
      expect(tts.physicalSpokenOffset, isNot(offset));
      expect(tts.wantPlay, isFalse);
      expect(spoken(), hasLength(calls));
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets('cover and transcript swipe without restarting narration', (
    tester,
  ) async {
    final app = await _mount(tester);
    app.players.single.emitPosition(const Duration(seconds: 17));
    await _flush(tester);
    await tester.tap(find.text('朗读'));
    await _flush(tester);
    final tts = _tts(tester);
    final offset = tts.physicalSpokenOffset;
    final speechCalls = spoken().length;
    final stopCalls = calls.where((call) => call.method == 'stop').length;
    final contentRequests = app.contentRequests.length;
    final pager = find.descendant(
      of: _readAloudView,
      matching: find.byType(PageView),
    );
    expect(pager, findsOneWidget);
    expect(
      find.byKey(const ValueKey('audio-read-aloud-cover')).hitTestable(),
      findsOneWidget,
    );
    await tester.drag(pager, const Offset(-340, 0));
    await _flush(tester);
    expect(
      find.byKey(const ValueKey('audio-read-aloud-transcript')).hitTestable(),
      findsOneWidget,
    );
    final header = find.byKey(const ValueKey('audio-read-aloud-text-header'));
    expect(
      find.descendant(of: header, matching: find.byType(ReadAloudCover)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: header,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              widget.data == tts.book.title &&
              widget.style?.fontSize == 16 &&
              widget.maxLines == 1,
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: header, matching: find.text(tts.chapterTitle)),
      findsOneWidget,
    );
    expect(_tts(tester), same(tts));
    expect(tts.physicalSpokenOffset, offset);
    expect(tts.wantPlay, isTrue);
    expect(spoken().length, speechCalls);
    expect(calls.where((call) => call.method == 'stop').length, stopCalls);
    await tester.drag(pager, const Offset(340, 0));
    await _flush(tester);
    expect(
      find.byKey(const ValueKey('audio-read-aloud-cover')).hitTestable(),
      findsOneWidget,
    );
    expect(_tts(tester), same(tts));
    expect(tts.physicalSpokenOffset, offset);
    expect(spoken().length, speechCalls);
    expect(calls.where((call) => call.method == 'stop').length, stopCalls);
    expect(app.contentRequests.length, contentRequests);
    expect(find.text('听书'), findsOneWidget);
    expect(find.text('朗读'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('paused refresh retains its chapter, position and silence', (
    tester,
  ) async {
    final app = await _mount(tester);
    app.players.single.emitPosition(const Duration(seconds: 17));
    await _flush(tester);
    await tester.tap(find.byTooltip('暂停'));
    await _flush(tester);
    await tester.tap(find.text('朗读'));
    await _flush(tester);
    final tts = _tts(tester);
    final chapter = tts.chapter.itemId;
    final offset = tts.physicalSpokenOffset;
    expect(tts.spokenText.substring(offset), startsWith(_second));
    final beforeRefresh = app.contentRequests.length;
    await tester.tap(find.byKey(const ValueKey('audio-read-aloud-refresh')));
    await _flush(tester);
    expect(app.contentRequests.length, beforeRefresh + 1);
    expect(app.contentRequests.last, chapter);
    expect(_tts(tester), same(tts));
    expect(tts.chapter.itemId, chapter);
    expect(tts.physicalSpokenOffset, offset);
    expect(tts.wantPlay, isFalse);
    expect(tts.spokenText.substring(offset), startsWith(_second));
    expect(app.players.single.isPlaying, isFalse);
    expect(spoken(), isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('music button opens the existing narration mix controls', (
    tester,
  ) async {
    await _mount(tester);
    await tester.tap(find.byTooltip('暂停'));
    await _flush(tester);
    await tester.tap(find.text('朗读'));
    await _flush(tester);
    final tts = _tts(tester);
    final offset = tts.physicalSpokenOffset;
    await tester.tap(find.byKey(const ValueKey('audio-read-aloud-music')));
    await _flush(tester);
    expect(find.text('背景音乐与音效'), findsOneWidget);
    final mixSheet = find.byKey(const ValueKey('read-aloud-music-panel'));
    expect(mixSheet, findsOneWidget);
    expect(
      find.descendant(of: mixSheet, matching: find.text('内置背景音乐')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: mixSheet, matching: find.text('环境音效')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: mixSheet, matching: find.byType(Slider)),
      findsOneWidget,
    );
    expect(find.textContaining('环境音效音量'), findsOneWidget);
    for (final name in ['effect-volume', 'progress']) {
      expect(find.byKey(ValueKey('read-aloud-music-$name')), findsOneWidget);
    }
    final musicVolume = find.byKey(
      const ValueKey('read-aloud-music-music-volume'),
    );
    expect(musicVolume, findsNothing);
    final volumeButton = find.byKey(
      const ValueKey('read-aloud-music-volume-popup'),
    );
    expect(volumeButton, findsOneWidget);
    await tester.tap(volumeButton);
    await _flush(tester);
    expect(find.text('配乐音量'), findsOneWidget);
    expect(musicVolume, findsOneWidget);
    final volumeSlider = tester.widget<Slider>(musicVolume);
    expect(volumeSlider.max, .6);
    expect(volumeSlider.onChanged, isNotNull);
    expect(volumeSlider.onChangeEnd, isNotNull);
    volumeSlider.onChanged!(.34);
    await tester.pump();
    expect(tester.widget<Slider>(musicVolume).value, .34);
    tester.widget<Slider>(musicVolume).onChangeEnd!(.34);
    await _flush(tester);
    expect(tts.mix.musicVolume, .34);
    expect((await NarrationMix.load(tts.book.bookId)).musicVolume, .34);
    Navigator.pop(tester.element(musicVolume));
    await _flush(tester);
    expect(musicVolume, findsNothing);
    expect(
      find.byKey(const ValueKey('read-aloud-music-progress')),
      findsOneWidget,
    );
    await _capture(tester, 'music');
    await useControl(
      tester,
      find.byKey(const ValueKey('read-aloud-music-score-night')),
    );
    await useControl(
      tester,
      find.byKey(const ValueKey('read-aloud-music-ambience-rain')),
    );
    expect(tts.mix.score, Score.night);
    expect(tts.mix.effect, Ambience.rain);
    final saved = await NarrationMix.load(tts.book.bookId);
    expect(saved.score, Score.night);
    expect(saved.effect, Ambience.rain);
    expect(_tts(tester), same(tts));
    expect(tts.physicalSpokenOffset, offset);
    expect(tts.wantPlay, isFalse);
    expect(spoken(), isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('main playback controls change chapters from the cover page', (
    tester,
  ) async {
    final app = await _mount(tester);
    await tester.tap(find.text('朗读'));
    await _flush(tester);
    final tts = _tts(tester);
    expect(tts.chapter.itemId, 'novel-1');
    expect(
      find.byKey(const ValueKey('audio-read-aloud-cover')).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('audio-read-aloud-next-chapter')),
    );
    await _flush(tester);
    expect(_tts(tester), same(tts));
    expect(tts.chapter.itemId, 'novel-2');
    expect(app.contentRequests, contains('novel-2'));
    await tester.tap(
      find.byKey(const ValueKey('audio-read-aloud-previous-chapter')),
    );
    await _flush(tester);
    expect(tts.chapter.itemId, 'novel-1');
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('paused entry configures roles and voices before first speech', (
    tester,
  ) async {
    systemVoices = _voices;
    final app = await _mount(tester, withDialogue: true);
    app.players.single.emitPosition(const Duration(seconds: 17));
    await _flush(tester);
    await tester.tap(find.byTooltip('暂停'));
    await _flush(tester);
    await tester.tap(find.text('朗读'));
    await _flush(tester);
    final tts = _tts(tester);
    final offset = tts.physicalSpokenOffset;
    expect(tts.wantPlay, isFalse);
    expect(spoken(), isEmpty);
    await tester.tap(find.byKey(const ValueKey('audio-read-aloud-mode')));
    await _flush(tester);
    await tester.tap(find.byKey(const ValueKey('audio-read-aloud-multi')));
    await _flush(tester);
    expect(tts.roles?.enabled, isTrue);
    expect(tts.wantPlay, isFalse);
    expect(tts.physicalSpokenOffset, offset);
    expect(spoken(), isEmpty);
    expect(find.text('朗读模式'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('read-aloud-stage-voices')),
      findsOneWidget,
    );
    await _capture(tester, 'mode-multi-after-switch');
    await tester.tap(find.byKey(const ValueKey('audio-read-aloud-single')));
    await _flush(tester);
    expect(tts.roles?.enabled, isFalse);
    expect(find.text('朗读模式'), findsOneWidget);
    expect(find.byKey(const ValueKey('read-aloud-stage-voices')), findsNothing);
    await _capture(tester, 'mode-single-after-switch');
    await useControl(tester, find.byTooltip('关闭朗读模式'));
    await tester.tap(find.byKey(const ValueKey('audio-read-aloud-speaker')));
    await _flush(tester);
    expect(
      find.byKey(const ValueKey('audio-read-aloud-voice-sheet')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('audio-read-aloud-voice-preview-$_yunxi')),
    );
    await _flush(tester);
    expect(spoken(), hasLength(1));
    final sampleArguments = spoken().single.arguments as Map;
    expect((sampleArguments['id'] as String).startsWith('sample-'), isTrue);
    expect(sampleArguments['text'], '你好，这是我的声音。');
    expect(tts.physicalSpokenOffset, offset);
    expect(tts.wantPlay, isFalse);
    final stops = calls.where((call) => call.method == 'stop').length;
    await tester.tap(
      find.byKey(const ValueKey('audio-read-aloud-voice-stop-preview')),
    );
    await _flush(tester);
    expect(
      calls.where((call) => call.method == 'stop').length,
      greaterThan(stops),
    );
    await tester.tap(
      find.byKey(const ValueKey('audio-read-aloud-voice-$_xiaoxiao')),
    );
    await _flush(tester);
    expect(tts.voice, _xiaoxiao);
    expect((await SystemTtsPreferences.load()).voice, _xiaoxiao);
    expect(_tts(tester), same(tts));
    expect(tts.physicalSpokenOffset, offset);
    expect(tts.wantPlay, isFalse);
    expect(spoken(), hasLength(1));
    expect((spoken().single.arguments as Map)['text'], '你好，这是我的声音。');
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('single and multi narration persist without resuming playback', (
    tester,
  ) async {
    final app = await _mount(
      tester,
      withDialogue: true,
      size: const Size(450, 1000),
      systemPadding: const EdgeInsets.only(top: 32, bottom: 28),
    );
    app.players.single.emitPosition(const Duration(seconds: 17));
    await _flush(tester);
    await tester.tap(find.text('朗读'));
    await _flush(tester);
    await tester.tap(find.byKey(const ValueKey('audio-read-aloud-toggle')));
    await _flush(tester);
    final tts = _tts(tester);
    final offset = tts.physicalSpokenOffset;
    final speechCalls = spoken().length;
    expect(tts.wantPlay, isFalse);
    expect(tts.roles?.enabled, isFalse);
    expect(
      find.byKey(const ValueKey('audio-read-aloud-page-dialogue')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('audio-read-aloud-mode')));
    await _flush(tester);
    expect(find.text('朗读模式'), findsOneWidget);
    expect(find.text('单人模式'), findsOneWidget);
    expect(find.text('多人模式'), findsOneWidget);
    expect(find.byIcon(Icons.person_rounded), findsOneWidget);
    expect(find.byIcon(Icons.groups_rounded), findsOneWidget);
    final single = tester.getRect(
      find.byKey(const ValueKey('audio-read-aloud-single')),
    );
    final multi = tester.getRect(
      find.byKey(const ValueKey('audio-read-aloud-multi')),
    );
    expect(single.height, 124);
    expect(multi.size, single.size);
    expect(multi.left - single.right, 10);
    await tester.tap(find.byKey(const ValueKey('audio-read-aloud-multi')));
    await _flush(tester);
    expect(_tts(tester), same(tts));
    expect(tts.roles?.enabled, isTrue);
    expect(tts.physicalSpokenOffset, offset);
    expect(tts.wantPlay, isFalse);
    expect(spoken().length, speechCalls);
    final saved = NarrationRoles(
      tts.book.bookId,
      tts.speechId,
      tts.spokenText,
      tts.engine,
    );
    await saved.load();
    expect(saved.enabled, isTrue);
    expect(saved.cast, contains('林默'));
    expect(find.text('朗读模式'), findsOneWidget);
    await useControl(tester, find.byTooltip('关闭朗读模式'));
    await tester.tap(
      find.byKey(const ValueKey('audio-read-aloud-page-dialogue')),
    );
    await _flush(tester);
    final transcript = find
        .byKey(const ValueKey('audio-read-aloud-transcript'))
        .hitTestable();
    expect(transcript, findsOneWidget);
    final pager = tester.widget<PageView>(
      find.descendant(of: _readAloudView, matching: find.byType(PageView)),
    );
    // NG places dialogue to the left of the cover.
    expect(pager.controller!.page, 0);
    // Speaker names are separate from the spoken text in the NG bubble.
    final speaker = find.descendant(
      of: transcript,
      matching: find.text('“我们一起去看看。”'),
    );
    await tester.drag(transcript, const Offset(0, -170));
    await _flush(tester);
    expect(
      find.descendant(of: transcript, matching: find.text('林默')),
      findsOneWidget,
    );
    expect(speaker, findsOneWidget);
    await tester.tap(speaker.first);
    await _flush(tester);
    expect(tts.wantPlay, isFalse);
    expect(spoken().length, speechCalls);
    expect(tts.spokenOffset, saved.lines.first.start);
    for (final line in ['“我们一起去看看。”', '“门外是谁？”']) {
      final label = find.descendant(of: transcript, matching: find.text(line));
      final style = tester.widget<Text>(label).style!;
      expect(
        tester.getSize(label).height,
        lessThanOrEqualTo((style.fontSize! * style.height!).ceil() + 1),
        reason: '短句应在一个气泡中单行显示 $line',
      );
    }
    await _capture(tester, 'reference-dialogue');
    await tester.tap(find.byTooltip('查看林默的台词').hitTestable().first);
    await _flush(tester);
    expect(find.text('林默 · 本章台词'), findsOneWidget);
    await _capture(tester, 'reference-lines');
    await tester.tap(find.byKey(const ValueKey('audio-read-aloud-line-0')));
    await _flush(tester);
    expect(find.text('林默 · 本章台词'), findsNothing);
    expect(tts.wantPlay, isFalse);
    expect(spoken().length, speechCalls);
    final dialogueOffset = tts.physicalSpokenOffset;
    await tester.longPress(speaker.first);
    await _flush(tester);
    expect(find.text('修改说话人'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '小林');
    await tester.tap(find.text('确定'));
    await _flush(tester);
    await tester.tap(find.text('应用配置'));
    await _flush(tester);
    expect(tts.roles!.speaker(0), '小林');
    await saved.load();
    expect(saved.speaker(0), '小林');
    expect(find.byTooltip('查看小林的台词'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('audio-read-aloud-mode')));
    await _flush(tester);
    await _capture(tester, 'reference-multi');
    await tester.tap(find.byKey(const ValueKey('audio-read-aloud-single')));
    await _flush(tester);
    expect(tts.roles?.enabled, isFalse);
    expect(pager.controller!.page, 0);
    await useControl(tester, find.byTooltip('关闭朗读模式'));
    expect(
      find.byKey(const ValueKey('audio-read-aloud-cover')).hitTestable(),
      findsOneWidget,
    );
    expect(tts.physicalSpokenOffset, dialogueOffset);
    expect(tts.wantPlay, isFalse);
    expect(spoken().length, speechCalls);
    expect(
      find.byKey(const ValueKey('audio-read-aloud-page-dialogue')),
      findsNothing,
    );
    await saved.load();
    expect(saved.enabled, isFalse);
    expect(_tts(tester), same(tts));
    expect(find.text('听书'), findsOneWidget);
    expect(find.text('朗读'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('voice search and preview preserve pause and save selection', (
    tester,
  ) async {
    systemVoices = _voices;
    final app = await _mount(
      tester,
      size: const Size(450, 1000),
      systemPadding: const EdgeInsets.only(top: 32, bottom: 28),
    );
    app.players.single.emitPosition(const Duration(seconds: 17));
    await _flush(tester);
    await tester.tap(find.text('朗读'));
    await _flush(tester);
    await tester.tap(find.byKey(const ValueKey('audio-read-aloud-toggle')));
    await _flush(tester);
    final tts = _tts(tester);
    final offset = tts.physicalSpokenOffset;
    await tester.tap(find.byKey(const ValueKey('audio-read-aloud-speaker')));
    await _flush(tester);
    expect(
      find.byKey(const ValueKey('audio-read-aloud-voice-sheet')),
      findsOneWidget,
    );
    expect(find.textContaining('云希'), findsWidgets);
    expect(find.textContaining('晓晓'), findsWidgets);
    await _capture(tester, 'reference-voices');
    final voiceBeforeSample = (await SystemTtsPreferences.load()).voice;
    await tester.tap(
      find.byKey(const ValueKey('audio-read-aloud-voice-preview-$_yunxi')),
    );
    await _flush(tester);
    final sample = spoken().where((call) {
      final arguments = call.arguments as Map;
      return (arguments['id'] as String).startsWith('sample-');
    });
    expect(sample, isNotEmpty);
    expect((sample.last.arguments as Map)['text'], '你好，这是我的声音。');
    expect(tts.wantPlay, isFalse);
    expect(tts.physicalSpokenOffset, offset);
    expect((await SystemTtsPreferences.load()).voice, voiceBeforeSample);
    final stops = calls.where((call) => call.method == 'stop').length;
    await tester.tap(
      find.byKey(const ValueKey('audio-read-aloud-voice-stop-preview')),
    );
    await _flush(tester);
    expect(
      calls.where((call) => call.method == 'stop').length,
      greaterThan(stops),
    );
    await tester.enterText(
      find.byKey(const ValueKey('audio-read-aloud-voice-search')),
      '晓晓',
    );
    await _flush(tester);
    expect(
      find.byKey(const ValueKey('audio-read-aloud-voice-$_yunxi')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('audio-read-aloud-voice-$_xiaoxiao')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('audio-read-aloud-voice-$_xiaoxiao')),
    );
    await _flush(tester);
    expect(
      find.byKey(const ValueKey('audio-read-aloud-voice-sheet')),
      findsNothing,
    );
    expect(tts.voice, _xiaoxiao);
    expect((await SystemTtsPreferences.load()).voice, _xiaoxiao);
    expect(tts.physicalSpokenOffset, offset);
    expect(tts.wantPlay, isFalse);
    expect(_tts(tester), same(tts));
    await tester.tap(find.byKey(const ValueKey('audio-read-aloud-speaker')));
    await _flush(tester);
    await tester.longPress(find.text('系统默认音色'));
    await _flush(tester);
    expect(
      (calls.lastWhere((c) => c.method == 'setVoice').arguments
          as Map)['voice'],
      isNull,
    );
    expect((spoken().last.arguments as Map)['text'], '你好，这是我的声音。');
    await tester.tap(find.byTooltip('关闭发音人选择'));
    await _flush(tester);
    expect(tts.voice, _xiaoxiao);
    expect((await SystemTtsPreferences.load()).voice, _xiaoxiao);
    expect(tts.wantPlay, isFalse);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('original text opens the current chapter in the reader', (
    tester,
  ) async {
    final app = await _mount(tester);
    app.players.single.emitPosition(const Duration(seconds: 17));
    await _flush(tester);
    await tester.tap(find.byTooltip('暂停'));
    await _flush(tester);
    await tester.tap(find.text('朗读'));
    await _flush(tester);
    final tts = _tts(tester);
    expect(find.byType(ReaderPage), findsNothing);
    await tester.tap(find.text('原文'));
    await _flush(tester);
    await pumpReaderAndSettle(tester);
    expect(find.byType(ReaderPage), findsOneWidget);
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.bookId, 'novel-book');
    expect(reader.chapters[reader.startIndex].itemId, 'novel-1');
    final page = tester.widget<ReaderPagedView>(find.byType(ReaderPagedView));
    expect(page.layout.blocks.map((block) => block.text), contains(_second));
    expect(tts.closed, isFalse);
    expect(tts.wantPlay, isFalse);
    expect(spoken(), isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  for (final playing in [false, true]) {
    testWidgets(
      'book cover opens details and preserves speech intent ($playing)',
      (tester) async {
        // Explicit book information must stay in details even when ordinary book
        // taps are configured to continue reading immediately.
        await BookOpenPreferences.instance.setDiscoverDirectReader(true);
        final app = await _mount(tester);
        app.players.single.emitPosition(const Duration(seconds: 17));
        await _flush(tester);
        if (!playing) await useControl(tester, find.byTooltip('暂停'));
        await useControl(tester, find.text('朗读'));
        final tts = _tts(tester);
        if (playing) {
          final arguments = spoken().first.arguments as Map;
          for (final type in ['start', 'range']) {
            await messenger.handlePlatformMessage(
              _events.name,
              const StandardMethodCodec().encodeSuccessEnvelope({
                'type': type,
                'id': arguments['id'],
                'start': 2,
              }),
              (_) {},
            );
          }
          await _flush(tester);
        }
        final offset = tts.spokenOffset;
        final speechId = tts.speechId;
        final chapter = tts.canonicalIndex;
        final spokenBefore = spoken().length;
        final stopsBefore = calls.where((call) => call.method == 'stop').length;
        await useControl(
          tester,
          find.byKey(const ValueKey('audio-read-aloud-book-info')),
        );
        expect(find.byType(DetailPage), findsOneWidget);
        expect(find.byType(ReaderPage), findsNothing);
        final detail = tester.widget<DetailPage>(find.byType(DetailPage));
        expect(detail.item.id, 'novel-book');
        expect(detail.item.kind, 'book');
        expect(detail.autoOpenReader, isFalse);
        expect(detail.chapterCache, same(tts.book.cache));
        expect(detail.readerStore, same(tts.book.historyStore));
        expect(detail.chapterLoader, same(tts.book.textLoader));
        expect(
          (await detail.directoryLoader!('novel-book')).single,
          tts.book.chapters,
        );
        expect(tts.closed, isFalse);
        expect(tts.wantPlay, playing);
        expect(tts.spokenOffset, offset);
        expect(tts.speechId, speechId);
        expect(tts.canonicalIndex, chapter);
        expect(spoken().length, spokenBefore);
        expect(
          calls.where((call) => call.method == 'stop').length,
          stopsBefore,
        );
        await _capture(tester, 'book-info-${playing ? 'playing' : 'paused'}');
        app.navigator.currentState!.pop();
        await _flush(tester);
        expect(_tts(tester), same(tts));
        expect(tts.wantPlay, playing);
        expect(tts.spokenOffset, offset);
        expect(tts.speechId, speechId);
        expect(spoken().length, spokenBefore);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({TargetPlatform.android}),
    );
  }

  testWidgets('body load failure leaves recording live and can be retried', (
    tester,
  ) async {
    final app = await _mount(tester);
    app.contentFailure = StateError('测试正文读取失败');
    await tester.tap(find.text('朗读'));
    await _flush(tester);
    expect(_readAloudView, findsNothing);
    expect(app.players.single.isPlaying, isTrue);
    expect(spoken(), isEmpty);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(tester.takeException(), isNull);

    app.contentFailure = null;
    await tester.tap(find.text('朗读'));
    await _flush(tester);
    expect(_readAloudView, findsOneWidget);
    expect(app.players.single.isPlaying, isFalse);
    expect(spoken(), isNotEmpty);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('returning to listening cancels an outstanding body request', (
    tester,
  ) async {
    final app = await _mount(tester);
    final gate = app.contentGate = Completer<ChapterContent>();
    await tester.tap(find.text('朗读'));
    await _flush(tester);
    expect(app.contentRequests, isNotEmpty);
    expect(_readAloudView, findsNothing);

    await tester.tap(find.text('听书'));
    await _flush(tester);
    gate.complete(_content());
    await _flush(tester);
    expect(_readAloudView, findsNothing);
    expect(app.players.single.isPlaying, isTrue);
    expect(spoken(), isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('recording without an original novel remains playable', (
    tester,
  ) async {
    final app = await _mount(tester, withNovel: false);
    await tester.tap(find.text('朗读'));
    await _flush(tester);
    expect(_readAloudView, findsNothing);
    expect(app.players.single.isPlaying, isTrue);
    expect(spoken(), isEmpty);
    expect(app.directoryRequests, isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  for (final mode in ['light', 'dark', 'eink', 'large']) {
    testWidgets('storyboard page preserves NG layout in $mode', (tester) async {
      einkModeNotifier.value = mode == 'eink';
      addTearDown(() => einkModeNotifier.value = false);
      await _mount(
        tester,
        withDialogue: true,
        size: mode == 'large' ? const Size(320, 700) : const Size(360, 800),
        brightness: mode == 'dark' ? Brightness.dark : Brightness.light,
        textScale: mode == 'large' ? 2.2 : 1,
      );
      await useControl(tester, find.byTooltip('暂停'));
      await useControl(tester, find.text('朗读'));
      await useControl(
        tester,
        find.byKey(const ValueKey('audio-read-aloud-mode')),
      );
      await useControl(
        tester,
        find.byKey(const ValueKey('audio-read-aloud-multi')),
      );
      expect(_tts(tester).roles!.enabled, isTrue);
      await useControl(tester, find.text('分镜结果'));
      expect(find.text('分镜').hitTestable(), findsOneWidget);
      expect(
        find.byKey(const ValueKey('read-aloud-ng-multicolor')),
        mode == 'dark' || mode == 'eink' ? findsNothing : findsOneWidget,
      );
      final current = find.byKey(
        const ValueKey('read-aloud-story-cache-current-uncached'),
      );
      expect(current.hitTestable(), findsOneWidget);
      expect(tester.getSize(current).height, greaterThanOrEqualTo(60));
      await _capture(tester, 'storyboard-ng-$mode');
      await useControl(tester, current);
      expect(find.text('生成分镜').hitTestable(), findsOneWidget);
      await _capture(tester, 'storyboard-ng-$mode-detail');
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant({TargetPlatform.android}));
  }

  for (final style in AppThemeStyle.values) {
    for (final brightness in Brightness.values) {
      testWidgets('player theme ${style.name} ${brightness.name}', (
        tester,
      ) async {
        final oled = brightness == Brightness.dark;
        oledModeNotifier.value = oled;
        themeModeNotifier.value = oled ? ThemeMode.dark : ThemeMode.light;
        addTearDown(() {
          oledModeNotifier.value = false;
          themeModeNotifier.value = ThemeMode.system;
        });
        await _mount(tester, brightness: brightness, style: style);
        await useControl(tester, find.text('朗读'));
        expect(_readAloudView, findsOneWidget);
        await useControl(tester, find.text('更多'));
        expect(find.text('朗读设置'), findsOneWidget);
        await _capture(tester, 'theme-${style.name}-${brightness.name}');
        await useControl(tester, find.byTooltip('关闭朗读设置'));
        expect(tester.takeException(), isNull);
      }, variant: TargetPlatformVariant({TargetPlatform.android}));
    }
  }
  for (final configuration in [
    (
      name: 'reference',
      size: const Size(450, 1000),
      brightness: Brightness.light,
      scale: 1.0,
    ),
    (
      name: 'light',
      size: const Size(430, 932),
      brightness: Brightness.light,
      scale: 1.0,
    ),
    (
      name: 'dark',
      size: const Size(430, 932),
      brightness: Brightness.dark,
      scale: 1.0,
    ),
    (
      name: 'narrow-large-text',
      size: const Size(320, 720),
      brightness: Brightness.light,
      scale: 1.5,
    ),
  ]) {
    testWidgets(
      'phone renders listening and reading aloud (${configuration.name})',
      (tester) async {
        final app = await _mount(
          tester,
          size: configuration.size,
          brightness: configuration.brightness,
          textScale: configuration.scale,
          systemPadding: configuration.name == 'reference'
              ? const EdgeInsets.only(top: 32, bottom: 28)
              : EdgeInsets.zero,
        );
        await _capture(tester, '${configuration.name}-listening');
        await tester.tap(find.text('朗读'));
        await _flush(tester);
        expect(_readAloudView, findsOneWidget);
        expect(app.players.single.isPlaying, isFalse);
        expect(find.text('听书'), findsOneWidget);
        expect(find.text('朗读'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _capture(tester, '${configuration.name}-reading-aloud');
        if (configuration.name == 'narrow-large-text') {
          await tester.ensureVisible(
            find.byKey(const ValueKey('audio-read-aloud-mode')),
          );
          await _flush(tester);
          await tester.tap(find.byKey(const ValueKey('audio-read-aloud-mode')));
          await _flush(tester);
          await _capture(tester, 'narrow-large-text-mode');
          await tester.tap(find.text('发音人'));
          await _flush(tester);
          tester.view.viewInsets = const FakeViewPadding(bottom: 320);
          addTearDown(tester.view.resetViewInsets);
          await _flush(tester);
          await _capture(tester, 'narrow-large-text-voices');
          expect(find.text('系统默认音色').hitTestable(), findsOneWidget);
          tester.view.resetViewInsets();
          await tester.tap(find.byTooltip('关闭发音人选择'));
          await _flush(tester);
          await tester.ensureVisible(
            find.byKey(const ValueKey('audio-read-aloud-page-text')),
          );
          await _flush(tester);
        }
        if (configuration.name == 'reference') {
          expect(
            find.byKey(const ValueKey('audio-read-aloud-cover')).hitTestable(),
            findsOneWidget,
          );
          await _capture(tester, 'reference-cover');
          final music = tester.getRect(
            find.byKey(const ValueKey('audio-read-aloud-music')),
          );
          final speaker = tester.getRect(
            find.byKey(const ValueKey('audio-read-aloud-speaker')),
          );
          expect(music.top, greaterThanOrEqualTo(32));
          expect(speaker.bottom, lessThanOrEqualTo(1000 - 28));
        }
        await tester.tap(
          find.byKey(const ValueKey('audio-read-aloud-page-text')),
        );
        await _flush(tester);
        expect(
          find
              .byKey(const ValueKey('audio-read-aloud-transcript'))
              .hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await _capture(tester, '${configuration.name}-text');
        if (configuration.name == 'reference' || configuration.name == 'dark') {
          await tester.tap(find.byKey(const ValueKey('audio-read-aloud-mode')));
          await _flush(tester);
          expect(find.text('朗读模式'), findsOneWidget);
          final title = find.text('朗读模式');
          final palette = Theme.of(tester.element(title)).colorScheme;
          expect(palette.brightness, configuration.brightness);
          expect(tester.widget<Text>(title).style!.color, palette.onSurface);
          expect(
            tester.widget<Text>(find.text('朗读引擎')).style!.color,
            palette.onSurface,
          );
          expect(
            tester.widget<Text>(find.text('多人模式')).style!.color,
            palette.onSurface,
          );
          expect(
            tester.widget<Text>(find.text('单人模式')).style!.color,
            palette.onSurface,
          );
          await _capture(tester, '${configuration.name}-mode');
        }
      },
      variant: TargetPlatformVariant({TargetPlatform.android}),
    );
  }
}

Future<_Harness> _mount(
  WidgetTester tester, {
  bool withNovel = true,
  bool withDialogue = false,
  Size size = const Size(430, 932),
  Brightness brightness = Brightness.light,
  AppThemeStyle style = AppThemeStyle.archive,
  double textScale = 1,
  EdgeInsets systemPadding = EdgeInsets.zero,
}) async {
  final app = _Harness(withNovel: withNovel, withDialogue: withDialogue);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.padding = tester.view.viewPadding = FakeViewPadding(
    top: systemPadding.top,
    bottom: systemPadding.bottom,
    left: systemPadding.left,
    right: systemPadding.right,
  );
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPadding);
  addTearDown(tester.view.resetViewPadding);
  await tester.binding.setSurfaceSize(size);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await _flush(tester);
    await tester.binding.setSurfaceSize(null);
  });
  await loadReadAloudPreviewFonts(tester);
  final theme = _previewTheme(
    AppTheme.createTheme(
      brightness,
      style: style,
      einkMode: einkModeNotifier.value,
      oledMode: oledModeNotifier.value,
    ),
  );
  await pumpReaderWidget(
    tester,
    RepaintBoundary(
      key: _boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme,
        navigatorKey: app.navigator,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: AudioPlaybackScope(navigatorKey: app.navigator, child: child!),
        ),
        home: const Scaffold(body: Text('书架')),
      ),
    ),
  );
  unawaited(
    app.navigator.currentState!.push<void>(
      MaterialPageRoute(builder: (_) => app.page()),
    ),
  );
  await _flush(tester);
  app.players.single.emitDuration(const Duration(minutes: 5));
  app.players.single.emitPosition(const Duration(seconds: 1));
  await _flush(tester);
  return app;
}

ThemeData _previewTheme(ThemeData theme) {
  // The test engine uses Ahem for ListTile styles with no system family.
  // In captures give them the same CJK fallback loaded for the body.
  if (const String.fromEnvironment('AUDIO_READ_ALOUD_CAPTURE_DIR').isEmpty) {
    return theme;
  }
  final tile = theme.listTileTheme;
  return theme.copyWith(
    listTileTheme: tile.copyWith(
      titleTextStyle: (tile.titleTextStyle ?? theme.textTheme.bodyLarge)
          ?.copyWith(fontFamily: 'Roboto'),
      subtitleTextStyle: tile.subtitleTextStyle?.copyWith(fontFamily: 'Roboto'),
    ),
  );
}

Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  await tester.pump();
}

ChapterContent _content({bool withDialogue = false}) => ChapterContent(
  blocks: [
    const ChapterParagraph(_first, paraIndex: 1),
    const ChapterParagraph(_second, paraIndex: 2),
    const ChapterParagraph(_third, paraIndex: 3),
    if (withDialogue) ...[
      const ChapterParagraph('林默说：“我们一起去看看。”', paraIndex: 4),
      const ChapterParagraph('苏雨问：“门外是谁？”', paraIndex: 5),
    ],
  ],
);

const _track = AudioTimeTrack(
  [
    AudioSyncPoint(
      startTime: 0,
      endTime: 15000,
      startPara: 1,
      startParaOff: 0,
      endPara: 1,
      endParaOff: 7,
      novelItemId: 'novel-1',
    ),
    AudioSyncPoint(
      startTime: 15000,
      endTime: 30000,
      startPara: 2,
      startParaOff: 0,
      endPara: 2,
      endParaOff: 10,
      novelItemId: 'novel-1',
    ),
    AudioSyncPoint(
      startTime: 30000,
      endTime: 60000,
      startPara: 3,
      startParaOff: 0,
      endPara: 3,
      endParaOff: 11,
      novelItemId: 'novel-1',
    ),
  ],
  textItemId: 'novel-1',
  novelItemId: 'novel-1',
  novelChapterTitle: '第一章 风过纸页',
);

class _Harness {
  _Harness({required this.withNovel, this.withDialogue = false});

  final bool withNovel;
  final bool withDialogue;
  final navigator = GlobalKey<NavigatorState>();
  final store = ControlledReaderStore();
  final players = <ControlledNativePlayer>[];
  final directoryRequests = <String>[];
  final contentRequests = <String>[];
  Completer<ChapterContent>? contentGate;
  Object? contentFailure;

  AudioPage page() => AudioPage(
    bookId: 'audio-book',
    title: '风过纸页',
    chapters: [
      Chapter(itemId: 'audio-1', title: '第一集', volumeName: ''),
      Chapter(itemId: 'audio-2', title: '第二集', volumeName: ''),
    ],
    historyStore: store,
    initialToneId: '0',
    sourceLoader: (id, {toneId}) async => AudioSource(
      itemId: id,
      url: 'https://example.invalid/$id.mp3',
      toneId: toneId ?? '0',
    ),
    voicesLoader: () async => const [],
    excerptLoader: (_) async => null,
    subtitleLoader: (_, _) async => const SubtitleTrack([
      SubtitleCue(startMs: 0, text: _first),
      SubtitleCue(startMs: 15000, text: _second),
      SubtitleCue(startMs: 30000, text: _third),
    ]),
    timePointLoader: (_, _) async => _track,
    contentLoader: (id) async {
      contentRequests.add(id);
      if (contentFailure != null) throw contentFailure!;
      if (contentGate case final gate?) return gate.future;
      return _content(withDialogue: withDialogue);
    },
    directoryLoader: (id) async {
      directoryRequests.add(id);
      return [
        Chapter(itemId: 'novel-1', title: '第一章 风过纸页', volumeName: ''),
        Chapter(itemId: 'novel-2', title: '第二章 门外来客', volumeName: ''),
      ];
    },
    extrasLoader: (_) async => AudioExtras(
      tones: AudioToneSet(
        genreType: 1,
        narratorTones: const [AudioTone(id: '0', title: '主播：测试声音')],
        relatedNovel: withNovel
            ? const RelatedWork(
                kind: 'book',
                id: 'novel-book',
                title: '风过纸页',
                label: '原著小说',
              )
            : null,
      ),
    ),
    playerFactory: () {
      final player = _GatedPlayer();
      players.add(player);
      return player;
    },
  );
}

class _GatedPlayer extends ControlledNativePlayer {
  @override
  Future<void> play() async {
    await NativePlayer.beforePlay?.call(this);
    await super.play();
  }
}

Future<void> _capture(WidgetTester tester, String name) =>
    captureReadAloudPreview(tester, name, _boundary);
