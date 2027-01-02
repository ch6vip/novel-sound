import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:fqapp/pages/system_tts_settings_page.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/narration_mode.dart';
import 'package:fqapp/widgets/wenku/wenku_ui.dart';

import 'support/app_ui_host.dart';

class _RejectFirstWrite extends InMemorySharedPreferencesStore {
  _RejectFirstWrite()
    : super.withData({
        'flutter.${NarrationMode.key}': NarrationMode.direct.name,
      });

  bool reject = true;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    final ok = await super.setValue(valueType, key, value);
    if (reject && key == 'flutter.${NarrationMode.key}') {
      reject = false;
      return false;
    }
    return ok;
  }
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('fqapp/system_tts');
  final picker = find.byKey(const ValueKey('tts-narration-mode'));
  final calls = <String>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return switch (call.method) {
        'engines' => {
          'engines': [
            {'package': 'org.multitts', 'label': 'MultiTTS'},
          ],
          'defaultEngine': 'org.multitts',
        },
        'voices' => <Object?>[],
        _ => null,
      };
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> open(WidgetTester tester, AppThemeStyle style) async {
    final store = AppThemeStyleStore(missingStyle: style);
    addTearDown(store.dispose);
    await tester.pumpWidget(
      AppUiHost(store: store, home: const SystemTtsSettingsPage()),
    );
    await tester.pumpAndSettle();
  }

  NarrationMode selected(WidgetTester tester) =>
      tester.widget<GlassSettingMenu<NarrationMode>>(picker).value;

  Future<void> choose(WidgetTester tester, NarrationMode mode) async {
    await tester.ensureVisible(picker);
    await tester.pumpAndSettle();
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text(mode.label).last);
    await tester.pumpAndSettle();
  }

  for (final style in [AppThemeStyle.classic, AppThemeStyle.archive]) {
    testWidgets('Android $style 朗读模式可切换并持久化，不打断当前播放', (tester) async {
      await open(tester, style);
      expect(selected(tester), NarrationMode.smart);
      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(find.textContaining('下次开始朗读时生效，不影响 HTTP 语音'), findsOneWidget);
      calls.clear();
      for (final mode in [
        NarrationMode.file,
        NarrationMode.direct,
        NarrationMode.smart,
      ]) {
        await choose(tester, mode);
        expect(selected(tester), mode);
        expect(await NarrationMode.load(), mode);
      }
      expect(calls, isEmpty);
    }, variant: TargetPlatformVariant({TargetPlatform.android}));
  }

  testWidgets('写入失败保留已提交的模式，允许重试', (tester) async {
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = _RejectFirstWrite();
    await open(tester, AppThemeStyle.classic);
    expect(selected(tester), NarrationMode.direct);
    await choose(tester, NarrationMode.file);
    expect(find.text('朗读模式保存失败，请重试'), findsOneWidget);
    expect(selected(tester), NarrationMode.direct);
    expect(await NarrationMode.load(), NarrationMode.direct);
    await (await SharedPreferences.getInstance()).reload();
    expect(await NarrationMode.load(), NarrationMode.direct);
    await choose(tester, NarrationMode.file);
    expect(selected(tester), NarrationMode.file);
    expect(await NarrationMode.load(), NarrationMode.file);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets(
    '非 Android 平台保留原来的系统朗读界面',
    (tester) async {
      await open(tester, AppThemeStyle.classic);
      expect(find.byKey(const ValueKey('tts-voice-picker')), findsOneWidget);
      expect(picker, findsNothing);
      expect(find.textContaining('不影响 HTTP 语音'), findsNothing);
    },
    variant: TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.linux}),
  );
}
