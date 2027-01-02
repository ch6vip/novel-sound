import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/volume_paging_settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/volume_paging_preferences.dart';

import 'support/app_ui_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    VolumePagingPreferences.current.value = const VolumePagingPreferences();
  });

  tearDown(() {
    einkModeNotifier.value = false;
  });

  test('defaults leave interception off and preserve media volume', () async {
    final prefs = await SharedPreferences.getInstance();
    VolumePagingPreferences.load(prefs);
    final value = VolumePagingPreferences.current.value;
    expect(value.enabled, isFalse);
    expect(value.reverse, isFalse);
    expect(value.longPress, isFalse);
    expect(value.preferMedia, isTrue);
    expect(value.fraction, .85);
    expect(value.previousKeys, [92]);
    expect(value.nextKeys, [93]);
  });

  test(
    'saves and reloads every option independently of reader settings',
    () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('reader_volume_key_turn', true);
      final value = const VolumePagingPreferences().copyWith(
        enabled: true,
        reverse: true,
        longPress: true,
        preferMedia: false,
        fraction: .7,
        previousKeys: [19, 19],
        nextKeys: [],
      );
      expect(await value.save(prefs), isTrue);
      VolumePagingPreferences.current.value = const VolumePagingPreferences();
      VolumePagingPreferences.load(prefs);
      final restored = VolumePagingPreferences.current.value;
      expect(restored.enabled, isTrue);
      expect(restored.reverse, isTrue);
      expect(restored.longPress, isTrue);
      expect(restored.preferMedia, isFalse);
      expect(restored.fraction, .7);
      expect(restored.previousKeys, [19]);
      expect(restored.nextKeys, isEmpty);
      expect(prefs.getBool('reader_volume_key_turn'), isTrue);
    },
  );

  test(
    'rejects invalid, reserved, conflicting keys and invalid fractions',
    () async {
      final prefs = await SharedPreferences.getInstance();
      for (final value in [
        const VolumePagingPreferences(previousKeys: [-1]),
        const VolumePagingPreferences(previousKeys: [339]),
        const VolumePagingPreferences(previousKeys: [24]),
        const VolumePagingPreferences(previousKeys: [25]),
        const VolumePagingPreferences(previousKeys: [4]),
        const VolumePagingPreferences(previousKeys: [93]),
        const VolumePagingPreferences(fraction: 0),
        const VolumePagingPreferences(fraction: double.nan),
      ]) {
        expect(value.validationError, isNotNull);
        expect(await value.save(prefs), isFalse);
      }
      expect(prefs.containsKey(VolumePagingPreferences.storageKey), isFalse);
      expect(VolumePagingPreferences.current.value.enabled, isFalse);
    },
  );

  test('corrupt storage safely disables interception', () async {
    final prefs = await SharedPreferences.getInstance();
    for (final raw in [
      '{',
      jsonEncode({
        'enabled': true,
        'previousKeys': [24],
      }),
      jsonEncode({
        'enabled': true,
        'previousKeys': ['92'],
      }),
      jsonEncode({'enabled': true, 'fraction': 10}),
    ]) {
      await prefs.setString(VolumePagingPreferences.storageKey, raw);
      VolumePagingPreferences.load(prefs);
      expect(VolumePagingPreferences.current.value.enabled, isFalse);
    }
  });

  testWidgets(
    'toggle persists list paging and leaves reader preference intact',
    (tester) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('reader_volume_key_turn', true);
      final store = AppThemeStyleStore();
      await tester.pumpWidget(
        AppUiHost(store: store, home: const VolumePagingSettingsPage()),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('音量键翻屏'));
      await tester.pumpAndSettle();
      expect(VolumePagingPreferences.current.value.enabled, isTrue);
      expect(prefs.getBool('reader_volume_key_turn'), isTrue);
      expect(prefs.getString(VolumePagingPreferences.storageKey), isNotNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      store.dispose();
    },
  );

  testWidgets('key editor rejects conflicts and supports clearing extra keys', (
    tester,
  ) async {
    final store = AppThemeStyleStore();
    await tester.pumpWidget(
      AppUiHost(store: store, home: const VolumePagingSettingsPage()),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('自定义上一屏按键'));
    await tester.tap(find.text('自定义上一屏按键'));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('volume-paging-key-input'));
    await tester.enterText(field, '93');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('上一屏和下一屏不能使用相同键码'), findsOneWidget);
    await tester.enterText(field, '');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(VolumePagingPreferences.current.value.previousKeys, isEmpty);
    expect(VolumePagingPreferences.current.value.nextKeys, [93]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    store.dispose();
  });

  for (final eink in [false, true]) {
    testWidgets(
      'settings render on narrow dark large-text screen with eink $eink',
      (tester) async {
        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        einkModeNotifier.value = eink;
        final store = AppThemeStyleStore();
        await tester.pumpWidget(
          AppUiHost(
            store: store,
            brightness: Brightness.dark,
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 740),
                textScaler: TextScaler.linear(1.6),
              ),
              child: const VolumePagingSettingsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('音量键翻屏'), findsOneWidget);
        await tester.scrollUntilVisible(find.text('阅读器音量键翻页'), 300);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        store.dispose();
      },
    );
  }
}
