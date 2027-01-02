import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_read_aloud_voices.dart';
import 'package:fqapp/pages/read_aloud_voice_parameters.dart';
import 'package:fqapp/pages/read_aloud_roles.dart';
import 'package:fqapp/pages/read_aloud_engine_manager.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_voice.dart';
import 'package:fqapp/services/legado_http_tts_store.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/services/system_tts_voice_binding.dart';

import 'support/fakes.dart' show MemoryReaderStore;
import 'support/read_aloud_preview.dart';

const _native = MethodChannel('fqapp/system_tts');
const _events = MethodChannel('fqapp/system_tts_events');
const _player = MethodChannel('fqapp/native_player');
const _bookText = '窗外的雨渐渐停了。';
const _rolePreviewBoundary = ValueKey('role-roster-preview');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  late List<Map<String, Object?>> voices;
  ReadAloudVoiceSelection? picked;
  final sourceStore = LegadoHttpTtsStore.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sourceStore.resetForTest();
    AudioPreferences.instance.resetForTest();
    einkModeNotifier.value = false;
    picked = null;
    calls = [];
    voices = [
      {'name': 'shared', 'locale': 'zh-CN', 'label': '共有音色'},
      {'name': 'english', 'locale': 'en-US', 'label': 'English'},
    ];
    messenger.setMockMethodCallHandler(_native, (call) async {
      calls.add(call);
      return switch (call.method) {
        'initialize' => 4000,
        'fileSynthesisSupported' => false,
        'engines' => {
          'defaultEngine': 'native.a',
          'engines': [
            {'package': 'native.a', 'label': '系统引擎 A'},
            {'package': 'native.b', 'label': '系统引擎 B'},
          ],
        },
        'voices' => voices,
        _ => null,
      };
    });
    messenger.setMockMethodCallHandler(_events, (_) async => null);
    messenger.setMockMethodCallHandler(_player, (_) async => null);
    await const SystemTtsPreferences(
      engine: 'native.a',
      voice: 'shared',
    ).save();
    await sourceStore.saveRule(
      LegadoHttpTtsRule.fromJson({
        'id': 'web',
        'name': 'HTTP 音源',
        'url': 'https://example.invalid/tts?t={{speakTextEncoded}}',
        'speakersJson': [
          {
            'toneID': 'shared',
            'speakerName': '共有网络音色',
            'tags': ['中文', '女声'],
          },
        ],
      }),
    );
  });

  tearDown(() {
    einkModeNotifier.value = false;
    sourceStore.resetForTest();
    for (final channel in [_native, _events, _player]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  Future<SystemTtsPlayback> open(
    WidgetTester tester, {
    double scale = 1,
    Brightness brightness = Brightness.light,
    bool eink = false,
    bool manageRoles = false,
    bool manageEngines = false,
    String text = _bookText,
    LegadoHttpTtsSynthesizer? synthesizer,
    void Function(SystemTtsPlayback)? configureRoles,
  }) async {
    await loadReadAloudPreviewFonts(tester);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final playback = SystemTtsPlayback(
      SystemTtsBook(
        bookId: 'voice-picker',
        title: '测试书',
        startIndex: 0,
        chapters: [Chapter(itemId: '1', title: '第一章', volumeName: '')],
        initialContent: ChapterContent.fromPlainText(text),
        historyStore: MemoryReaderStore(),
      ),
      beforePlay: () async {},
      onStop: () {},
      httpSynthesizer: synthesizer,
    );
    playback.start(autoplay: false);
    await _flush(tester);
    expect(playback.roles, isNotNull);
    expect(playback.loading, isFalse);
    configureRoles?.call(playback);
    einkModeNotifier.value = eink;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: RepaintBoundary(key: _rolePreviewBoundary, child: child!),
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                if (manageRoles) {
                  await showReadAloudRoles(context, playback, liquid: false);
                } else if (manageEngines) {
                  await showReadAloudEngineManager(context, liquid: false);
                } else {
                  picked = await showReadAloudVoicePicker(
                    context,
                    playback,
                    liquid: false,
                  );
                }
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      final closed = playback.close();
      await _flush(tester);
      await closed;
    });
    await tester.tap(find.text('打开'));
    await _flush(tester);
    return playback;
  }

  testWidgets('engine browsing and cancelled confirmation preserve narration', (
    tester,
  ) async {
    final playback = await open(tester);
    final offset = playback.physicalSpokenOffset;
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-voice-engine-system:native.b')),
    );
    await _flush(tester);
    await tester.tap(
      find.byKey(
        const ValueKey('audio-read-aloud-voice-system:native.b-shared'),
      ),
    );
    await _flush(tester);
    expect(find.text('切换朗读引擎'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await _flush(tester);
    expect(picked, isNull);
    expect(playback.engine, 'native.a');
    expect(playback.voice, 'shared');
    expect(playback.physicalSpokenOffset, offset);
    expect(playback.wantPlay, isFalse);
    expect(calls.where((call) => call.method == 'speak'), isEmpty);
    expect(
      find.byKey(const ValueKey('audio-read-aloud-voice-sheet')),
      findsOneWidget,
    );
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets(
    'confirming a new engine returns qualified choice without applying it',
    (tester) async {
      final playback = await open(tester);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-voice-engine-system:native.b')),
      );
      await _flush(tester);
      await tester.tap(
        find.byKey(
          const ValueKey('audio-read-aloud-voice-system:native.b-shared'),
        ),
      );
      await _flush(tester);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-voice-confirm-engine')),
      );
      await _flush(tester);
      expect(picked?.engine, ListenEngine.system);
      expect(picked?.systemEngine, 'native.b');
      expect(picked?.voiceId, 'shared');
      expect(playback.engine, 'native.a');
      expect(playback.wantPlay, isFalse);
      expect(calls.where((call) => call.method == 'speak'), isEmpty);
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'search, language and unknown gender filters can locate selection again',
    (tester) async {
      await open(tester);
      await tester.enterText(
        find.byKey(const ValueKey('audio-read-aloud-voice-search')),
        '不存在',
      );
      await _flush(tester);
      expect(find.text('没有匹配的发音人'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('read-aloud-voice-locate')));
      await _flush(tester);
      expect(
        find.byKey(const ValueKey('audio-read-aloud-voice-shared')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('read-aloud-voice-filters')));
      await _flush(tester);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-voice-language-英语')),
      );
      await _flush(tester);
      expect(
        find.byKey(const ValueKey('audio-read-aloud-voice-shared')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('audio-read-aloud-voice-english')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('read-aloud-voice-locate')));
      await _flush(tester);
      expect(
        find.byKey(const ValueKey('audio-read-aloud-voice-shared')),
        findsOneWidget,
      );
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets('refresh reloads native catalog without speaking chapter text', (
    tester,
  ) async {
    await open(tester);
    voices = [
      {'name': 'new', 'locale': 'zh-CN', 'label': '新音色'},
    ];
    await tester.tap(find.byKey(const ValueKey('read-aloud-voice-refresh')));
    await _flush(tester);
    expect(
      find.byKey(const ValueKey('audio-read-aloud-voice-new')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('audio-read-aloud-voice-shared')),
      findsNothing,
    );
    expect(calls.where((call) => call.method == 'speak'), isEmpty);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets(
    'preview uses only sample text with saved controls and stops on close',
    (tester) async {
      const choice = ReadAloudVoiceSelection(
        engine: ListenEngine.system,
        systemEngine: 'native.a',
        voiceId: 'shared',
      );
      await ReadAloudVoiceParameterStore().write(
        choice.key,
        const ReadAloudVoiceParameters(rate: 5, pitch: 1.3),
      );
      final playback = await open(tester);
      await tester.tap(
        find.byKey(const ValueKey('audio-read-aloud-voice-preview-shared')),
      );
      await _flush(tester);
      final spoken = calls.where((call) => call.method == 'speak').toList();
      expect(spoken, hasLength(1));
      expect((spoken.single.arguments as Map)['text'], '你好，这是我的声音。');
      final initializations = calls
          .where((call) => call.method == 'initialize')
          .toList();
      expect((initializations.last.arguments as Map)['rate'], 5);
      expect((initializations.last.arguments as Map)['pitch'], 1.3);
      final stops = calls.where((call) => call.method == 'stop').length;
      await tester.tap(find.byKey(const ValueKey('read-aloud-voice-close')));
      await _flush(tester);
      expect(
        calls.where((call) => call.method == 'stop').length,
        greaterThan(stops),
      );
      expect(playback.wantPlay, isFalse);
      expect(picked, isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  for (final appearance in [Brightness.light, Brightness.dark]) {
    testWidgets(
      'narrow large-text voice drawer renders in ${appearance.name}',
      (tester) async {
        await open(tester, scale: 2, brightness: appearance);
        expect(
          find.byKey(const ValueKey('audio-read-aloud-voice-sheet')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const ValueKey('read-aloud-voice-close')));
        await _flush(tester);
      },
      variant: TargetPlatformVariant({TargetPlatform.android}),
    );
  }

  testWidgets('eink voice drawer remains interactive with large text', (
    tester,
  ) async {
    await open(tester, scale: 2, eink: true);
    expect(tester.takeException(), isNull);
    await tester.tap(
      find.byKey(const ValueKey('audio-read-aloud-voice-shared')),
    );
    await _flush(tester);
    expect(picked?.voiceId, 'shared');
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('parameter slider reaches five times speed in tenths', (
    tester,
  ) async {
    ({ReadAloudVoiceParameters? parameters})? result;
    final samples = <ReadAloudVoiceParameters>[];
    var stopped = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showReadAloudVoiceParameters(
                  context,
                  title: '测试声音',
                  initial: const ReadAloudVoiceParameters(rate: 1, pitch: 1),
                  supportsPitch: false,
                  liquid: false,
                  onPreview: (value) async {
                    samples.add(value);
                  },
                  onStopPreview: () async {
                    stopped++;
                  },
                );
              },
              child: const Text('参数'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('参数'));
    await _flush(tester);
    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('read-aloud-voice-parameter-rate')),
    );
    expect(slider.max, 5);
    expect(slider.divisions, 45);
    expect(
      find.byKey(const ValueKey('read-aloud-voice-parameter-pitch')),
      findsNothing,
    );
    slider.onChanged!(5);
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-voice-parameter-preview')),
    );
    await _flush(tester);
    expect(samples.single.safeRate, 5);
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-voice-parameter-save')),
    );
    await _flush(tester);
    expect(result?.parameters?.safeRate, 5);
    expect(stopped, greaterThan(0));
    expect(calls.where((call) => call.method == 'speak'), isEmpty);
  });

  Future<void> addRole(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('read-aloud-roles-menu')));
    await _flush(tester);
    await tester.tap(find.byKey(const ValueKey('read-aloud-roles-add')));
    await _flush(tester);
    await tester.enterText(
      find.byKey(const ValueKey('read-aloud-role-name')),
      '小雨',
    );
    await tester.enterText(
      find.byKey(const ValueKey('read-aloud-role-aliases')),
      '雨儿，小雨姑娘',
    );
    await tester.enterText(
      find.byKey(const ValueKey('read-aloud-role-profile')),
      '青年女声',
    );
    await tester.tap(
      find.byKey(const ValueKey('read-aloud-role-save-identity')),
    );
    await _flush(tester);
  }

  testWidgets('closing role manager discards added identities and aliases', (
    tester,
  ) async {
    final playback = await open(tester, manageRoles: true);
    final original = playback.roles!;
    await addRole(tester);
    expect(find.byKey(const ValueKey('read-aloud-role-小雨')), findsOneWidget);
    expect(original.cast, isNot(contains('小雨')));
    await tester.tap(find.byKey(const ValueKey('read-aloud-roles-close')));
    await _flush(tester);
    expect(playback.roles, same(original));
    expect(original.aliases, isEmpty);
    expect(calls.where((call) => call.method == 'speak'), isEmpty);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('applying role identities persists using existing role storage', (
    tester,
  ) async {
    final playback = await open(tester, manageRoles: true);
    final original = playback.roles!;
    await addRole(tester);
    await tester.tap(find.byKey(const ValueKey('read-aloud-roles-apply')));
    await _flush(tester);
    expect(playback.roles, isNot(same(original)));
    expect(playback.roles!.aliases['雨儿'], '小雨');
    expect(playback.roles!.profiles['小雨'], '青年女声');
    final preferences = await SharedPreferences.getInstance();
    expect(
      preferences.getString('tts_profiles_v1_voice-picker'),
      contains('小雨姑娘'),
    );
    expect(playback.wantPlay, isFalse);
    expect(calls.where((call) => call.method == 'speak'), isEmpty);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('role stage binding stays in draft until explicitly applied', (
    tester,
  ) async {
    final playback = await open(tester, manageRoles: true);
    final original = playback.roles!;
    await addRole(tester);
    await tester.ensureVisible(
      find.byKey(const ValueKey('read-aloud-role-小雨')),
    );
    await tester.tap(find.byKey(const ValueKey('read-aloud-role-小雨')));
    await _flush(tester);
    await tester.ensureVisible(
      find.byKey(const ValueKey('read-aloud-role-stage-青年')),
    );
    await tester.tap(find.byKey(const ValueKey('read-aloud-role-stage-青年')));
    await _flush(tester);
    expect(find.text('小雨 · 青年 · 发音人'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('audio-read-aloud-voice-shared')),
    );
    await _flush(tester);
    expect(original.stageVoices, isEmpty);
    await tester.ensureVisible(find.text('完成'));
    await tester.tap(find.text('完成'));
    await _flush(tester);
    await tester.tap(find.byKey(const ValueKey('read-aloud-roles-apply')));
    await _flush(tester);
    final voice = playback.roles!.stageVoices['小雨']!['青年']!;
    final binding = SystemTtsVoiceBinding.decode(voice);
    expect(binding.engine, 'native.a');
    expect(binding.voice, 'shared');
    expect(calls.where((call) => call.method == 'speak'), isEmpty);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets(
    'manual speaker correction applies without reading the dialogue',
    (tester) async {
      final playback = await open(tester, manageRoles: true, text: '林默说：“你好。”');
      final original = playback.roles!;
      await tester.tap(find.byKey(const ValueKey('read-aloud-roles-menu')));
      await _flush(tester);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-roles-configure')),
      );
      await _flush(tester);
      await tester.ensureVisible(
        find.byKey(const ValueKey('read-aloud-role-line-0')),
      );
      await tester.tap(find.byKey(const ValueKey('read-aloud-role-line-0')));
      await _flush(tester);
      await tester.enterText(
        find.byKey(const ValueKey('read-aloud-role-correction-name')),
        '苏雨',
      );
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-role-correction-save')),
      );
      await _flush(tester);
      expect(original.manual, isEmpty);
      await tester.tap(find.byKey(const ValueKey('read-aloud-roles-apply')));
      await _flush(tester);
      expect(playback.roles!.manual[0], '苏雨');
      expect(playback.wantPlay, isFalse);
      expect(calls.where((call) => call.method == 'speak'), isEmpty);
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets('role roster uses a full page and resolves narrator summaries', (
    tester,
  ) async {
    final playback = await open(tester, manageRoles: true);
    final original = playback.roles!;
    final offset = playback.physicalSpokenOffset;
    final page = find.byKey(const ValueKey('read-aloud-roles-drawer'));
    expect(tester.getRect(page), const Rect.fromLTWH(0, 0, 360, 800));
    expect(find.text('角色朗读'), findsOneWidget);
    expect(find.text('还没有配音角色。'), findsOneWidget);
    expect(find.text('共有音色 · 系统引擎 A'), findsOneWidget);
    expect(find.text('旁'), findsOneWidget);
    expect(tester.widget<CircleAvatar>(find.byType(CircleAvatar)).radius, 20);
    final narrator = find.byKey(const ValueKey('read-aloud-role-旁白'));
    expect(tester.getSize(narrator).height, 70);
    expect(tester.getSize(narrator).width, 332);
    expect(find.byKey(const ValueKey('read-aloud-roles-apply')), findsNothing);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.byKey(const ValueKey('read-aloud-roles-close')));
    await _flush(tester);
    expect(find.text('打开'), findsOneWidget);
    expect(playback.roles, same(original));
    expect(playback.physicalSpokenOffset, offset);
    expect(playback.wantPlay, isFalse);
    expect(calls.where((call) => call.method == 'speak'), isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets(
    'role search and management remain reachable from the grid menu',
    (tester) async {
      await open(tester, manageRoles: true);
      await addRole(tester);
      await tester.tap(find.byKey(const ValueKey('read-aloud-roles-menu')));
      await _flush(tester);
      expect(
        find.byKey(const ValueKey('read-aloud-roles-auto')),
        findsOneWidget,
      );
      await tester.tap(find.text('搜索角色'));
      await _flush(tester);
      await tester.enterText(
        find.byKey(const ValueKey('read-aloud-role-search')),
        '不存在',
      );
      await _flush(tester);
      expect(find.text('没有匹配的角色。'), findsOneWidget);
      expect(find.byKey(const ValueKey('read-aloud-role-小雨')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('read-aloud-roles-menu')));
      await _flush(tester);
      await tester.tap(find.text('收起搜索'));
      await _flush(tester);
      expect(find.byKey(const ValueKey('read-aloud-role-小雨')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('read-aloud-roles-menu')));
      await _flush(tester);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-roles-configure')),
      );
      await _flush(tester);
      expect(
        find.byKey(const ValueKey('read-aloud-roles-enabled')),
        findsOneWidget,
      );
      final automatic = find.byKey(
        const ValueKey('read-aloud-roles-auto-cast'),
      );
      expect(tester.widget<SwitchListTile>(automatic).value, isFalse);
      expect(tester.widget<SwitchListTile>(automatic).onChanged, isNotNull);
      await tester.ensureVisible(
        find.byKey(const ValueKey('read-aloud-silhouette-style')),
      );
      await _flush(tester);
      expect(
        find.byKey(const ValueKey('read-aloud-silhouette-style')).hitTestable(),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('read-aloud-roles-identify')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('read-aloud-roles-apply')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets('role summaries resolve HTTP sources and native stage voices', (
    tester,
  ) async {
    await open(
      tester,
      manageRoles: true,
      configureRoles: (playback) {
        playback.roles!.voices['旁白'] = const HttpTtsVoiceBinding(
          'web',
          toneId: 'shared',
        ).encode();
        playback.roles!.stageVoices['小雨'] = {
          '青年': const SystemTtsVoiceBinding(
            engine: 'native.b',
            voice: 'shared',
          ).encode(),
        };
      },
    );
    expect(find.text('共有网络音色 · HTTP 音源'), findsOneWidget);
    expect(find.text('青年 · 共有音色 · 系统引擎 B'), findsOneWidget);
    expect(find.textContaining('阶段配音'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('role roster uses the NG multicolor backdrop and card surface', (
    tester,
  ) async {
    await open(
      tester,
      manageRoles: true,
      configureRoles: (playback) {
        playback.roles!.voices['小雨'] = const SystemTtsVoiceBinding(
          engine: 'native.b',
          voice: 'shared',
        ).encode();
      },
    );
    expect(
      find.byKey(const ValueKey('read-aloud-ng-multicolor')),
      findsOneWidget,
    );
    final role = find.byKey(const ValueKey('read-aloud-role-旁白'));
    expect(
      Theme.of(tester.element(role)).colorScheme.surface,
      const Color(0x99FFFFFF),
    );
    expect(tester.getSize(role).height, greaterThanOrEqualTo(70));
    await captureReadAloudPreview(
      tester,
      'roles-ng-light',
      _rolePreviewBoundary,
    );
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  for (final mode in ['light', 'dark', 'eink']) {
    testWidgets('role roster keeps $mode controls usable with large text', (
      tester,
    ) async {
      await open(
        tester,
        manageRoles: true,
        scale: 2.2,
        brightness: mode == 'dark' ? Brightness.dark : Brightness.light,
        eink: mode == 'eink',
      );
      tester.view.physicalSize = const Size(320, 700);
      await _flush(tester);
      expect(find.text('角色朗读').hitTestable(), findsOneWidget);
      expect(
        find.byKey(const ValueKey('read-aloud-roles-menu')).hitTestable(),
        findsOneWidget,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('read-aloud-role-旁白'))).height,
        greaterThanOrEqualTo(70),
      );
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('read-aloud-ng-multicolor')),
        mode == 'light' ? findsOneWidget : findsNothing,
      );
      await captureReadAloudPreview(
        tester,
        'roles-ng-$mode-large',
        _rolePreviewBoundary,
      );
    }, variant: TargetPlatformVariant({TargetPlatform.android}));
  }

  testWidgets(
    'engine directory exposes saved catalogs without changing narration',
    (tester) async {
      final playback = await open(
        tester,
        manageEngines: true,
        scale: 2,
        brightness: Brightness.dark,
      );
      expect(
        find.byKey(const ValueKey('read-aloud-engine-manager')),
        findsOneWidget,
      );
      expect(find.text('系统引擎 A'), findsOneWidget);
      expect(find.text('HTTP 音源'), findsOneWidget);
      expect(playback.engine, 'native.a');
      expect(playback.wantPlay, isFalse);
      expect(calls.where((call) => call.method == 'speak'), isEmpty);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  Future<void> tab(WidgetTester tester, String sourceKey) async {
    final finder = find.byKey(ValueKey('read-aloud-voice-engine-$sourceKey'));
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await _flush(tester);
  }

  testWidgets(
    'HTTP selection returns the confirmed source and its own controls',
    (tester) async {
      await tester.runAsync(
        () => sourceStore.saveRule(
          LegadoHttpTtsRule.fromJson({
            'id': 'web-two',
            'name': '第二 HTTP 音源',
            'url': 'https://example.invalid/second?t={{speakTextEncoded}}',
            'speakersJson': [
              {'toneID': 'shared', 'speakerName': '共有网络音色'},
            ],
          }),
        ),
      );
      final rule = sourceStore.rules.last;
      final selection = ReadAloudVoiceSelection(
        engine: ListenEngine.http,
        voiceId: 'shared',
        httpRule: rule,
      );
      await ReadAloudVoiceParameterStore().write(
        selection.key,
        const ReadAloudVoiceParameters(rate: 4.2, pitch: 1),
      );
      final playback = await open(tester);
      await tab(tester, 'http:web-two');
      await tester.tap(
        find.byKey(
          const ValueKey('audio-read-aloud-voice-http:web-two-shared'),
        ),
      );
      await _flush(tester);
      expect(find.textContaining('第二 HTTP 音源'), findsWidgets);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-voice-confirm-engine')),
      );
      await _flush(tester);
      expect(picked?.httpRule, same(rule));
      expect(picked?.voiceId, 'shared');
      expect(picked?.parameters?.safeRate, 4.2);
      expect(playback.isHttpTts, isFalse);
      expect(calls.where((call) => call.method == 'speak'), isEmpty);
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'source deletion while confirmation is open rejects stale selection',
    (tester) async {
      await open(tester);
      await tab(tester, 'http:web');
      await tester.tap(
        find.byKey(const ValueKey('audio-read-aloud-voice-http:web-shared')),
      );
      await _flush(tester);
      await tester.runAsync(() => sourceStore.delete('web'));
      await _flush(tester);
      await tester.tap(
        find.byKey(const ValueKey('read-aloud-voice-confirm-engine')),
      );
      await _flush(tester);
      expect(picked, isNull);
      expect(find.text('音源已更新或删除，请刷新目录后重试。'), findsOneWidget);
      expect(calls.where((call) => call.method == 'speak'), isEmpty);
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'HTTP preview receives qualified source and controls and cancels on source change',
    (tester) async {
      final synthesis = _GatedSynthesis();
      final rule = sourceStore.rules.single;
      final selection = ReadAloudVoiceSelection(
        engine: ListenEngine.http,
        voiceId: 'shared',
        httpRule: rule,
      );
      await ReadAloudVoiceParameterStore().write(
        selection.key,
        const ReadAloudVoiceParameters(rate: 5, pitch: 1.5),
      );
      final playback = await open(tester, synthesizer: synthesis);
      await tab(tester, 'http:web');
      await tester.tap(
        find.byKey(
          const ValueKey('audio-read-aloud-voice-preview-http:web-shared'),
        ),
      );
      await _flush(tester);
      expect(synthesis.texts, ['你好，这是我的声音。']);
      expect(synthesis.rates, [5]);
      expect(synthesis.rules.single.id, rule.id);
      expect(synthesis.rules.single.selectedToneId, 'shared');
      expect(playback.wantPlay, isFalse);
      await tester.runAsync(
        () => sourceStore.saveRule(rule.copyWith(name: '已更新音源')),
      );
      await _flush(tester);
      expect(synthesis.requests.single.isCancelled, isTrue);
      synthesis.gate.complete();
      await _flush(tester);
      expect(synthesis.texts, isNot(contains(_bookText)));
      expect(picked, isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );
}

Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  await tester.pump();
}

class _GatedSynthesis extends LegadoHttpTtsSynthesizer {
  final gate = Completer<void>();
  final texts = <String>[];
  final rates = <double>[];
  final rules = <LegadoHttpTtsRule>[];
  final requests = <BackendRequest>[];

  @override
  Future<LegadoHttpTtsAudio> synthesize({
    required LegadoHttpTtsRule rule,
    required String text,
    required double rate,
    BackendRequest? cancellation,
  }) async {
    rules.add(rule);
    texts.add(text);
    rates.add(rate);
    final request = cancellation ?? (throw StateError('Missing cancellation'));
    requests.add(request);
    await gate.future;
    if (request.isCancelled) throw BackendRequestAborted('试听已取消');
    throw StateError(
      'The source-change test must cancel before audio is returned',
    );
  }
}
