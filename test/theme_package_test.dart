import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_style_tokens.dart';
import 'package:fqapp/pages/theme_editor_page.dart';
import 'package:fqapp/widgets/home/home_design.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';
import 'package:fqapp/widgets/wenku/wenku_ui.dart';
import 'package:fqapp/widgets/reader/settings/reader_panel_style.dart';

void main() {
  setUp(() {
    SharedPreferences.resetStatic();
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(SharedPreferences.resetStatic);

  ThemePackage sample() => const ThemePackage(
    id: 'custom.test',
    name: '松间',
    baseStyle: AppThemeStyle.archive,
    light: ThemeColors(
      accent: Color(0xff356952),
      background: Color(0xffeef3ed),
      card: Color(0xfffafcf8),
      text: Color(0xff20372b),
      muted: Color(0xff526a5b),
    ),
    dark: ThemeColors(
      accent: Color(0xff93c9aa),
      background: Color(0xff14231b),
      card: Color(0xff213329),
      text: Color(0xffe6f0e8),
      muted: Color(0xffa2bbaa),
    ),
    radius: 14,
    extensions: {'background': {}, 'navigation': {}, 'typography': {}},
  );

  test('theme package round-trips tokens and keeps extension slots', () {
    final package = sample();
    final restored = ThemePackage.fromJson(package.toJson());

    expect(restored?.id, package.id);
    expect(restored?.name, package.name);
    expect(restored?.colors(Brightness.light).accent, package.light.accent);
    expect(restored?.radius, 14);
    expect(
      restored?.extensions.keys,
      containsAll(['background', 'navigation', 'typography']),
    );
    expect(package.contrastWarnings, isEmpty);
  });

  test('custom theme add, select, delete and restart persistence', () async {
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    final package = sample();

    expect(await store.savePackage(package), isTrue);
    expect(await store.selectPackage(package.id), isTrue);
    expect(store.selectedPackage?.name, '松间');
    expect(store.value, AppThemeStyle.archive);

    final restored = AppThemeStyleStore();
    addTearDown(restored.dispose);
    await restored.load();
    expect(restored.selectedPackage?.id, package.id);
    expect(
      restored.selectedPackage?.light.background,
      package.light.background,
    );

    expect(await restored.deletePackage(package.id), isTrue);
    expect(restored.selectedPackage, isNull);
    expect(restored.themes, isEmpty);
  });
  test(
    'startup builtin switch preserves saved packages and latest choice',
    () async {
      final package = sample();
      SharedPreferences.setMockInitialValues({
        AppThemeStyleStore.libraryKey: jsonEncode({
          'version': 1,
          'style': 'archive',
          'selectedId': package.id,
          'themes': [package.toJson()],
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      final gate = Completer<SharedPreferences>();
      final store = AppThemeStyleStore(preferences: () => gate.future);
      addTearDown(store.dispose);
      final loading = store.load();
      final switching = store.select(AppThemeStyle.minimal);
      gate.complete(prefs);
      await loading;
      expect(await switching, isTrue);
      final restored = AppThemeStyleStore();
      addTearDown(restored.dispose);
      await restored.load();
      expect(restored.themes.single.id, package.id);
      expect(restored.selectedId, isNull);
      expect(restored.value, AppThemeStyle.minimal);
    },
  );

  test('failed library read preserves disk data and permits retry', () async {
    final package = sample();
    final snapshot = jsonEncode({
      'version': 1,
      'style': 'archive',
      'selectedId': package.id,
      'themes': [package.toJson()],
    });
    SharedPreferences.setMockInitialValues({
      AppThemeStyleStore.libraryKey: snapshot,
    });
    var reads = 0;
    final store = AppThemeStyleStore(
      preferences: () async {
        if (++reads == 1) throw StateError('transient read failure');
        return SharedPreferences.getInstance();
      },
    );
    addTearDown(store.dispose);
    expect(
      await store.savePackage(package.copyWith(name: '修改后'), select: true),
      isFalse,
    );
    expect(store.themes, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(AppThemeStyleStore.libraryKey), snapshot);
    expect(
      await store.savePackage(package.copyWith(name: '修改后'), select: true),
      isTrue,
    );
    expect(store.selectedPackage?.name, '修改后');
  });

  test('failed deletion restores theme and blocks overlapping edits', () async {
    final package = sample();
    final platform = _FailLibraryWrite({
      'flutter.${AppThemeStyleStore.libraryKey}': jsonEncode({
        'version': 1,
        'style': 'archive',
        'selectedId': package.id,
        'themes': [package.toJson()],
      }),
    });
    SharedPreferencesStorePlatform.instance = platform;
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.load();
    final deleting = store.deletePackage(package.id);
    await platform.started.future;
    expect(await store.savePackage(package.copyWith(name: '修改后')), isFalse);
    platform.release.complete();
    expect(await deleting, isFalse);
    expect(store.selectedPackage?.id, package.id);
    expect(store.themes.single.name, package.name);
    expect(await store.deletePackage(package.id), isTrue);
    expect(store.themes, isEmpty);
  });

  testWidgets('reader overlay preserves custom panel radius', (tester) async {
    final package = sample().copyWith(radius: 32);
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.savePackage(package, select: true);
    final theme = AppTheme.createTheme(Brightness.light, package: package);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        builder: (_, child) => AppUiScope(store: store, child: child!),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              child: const Text('打开面板'),
              onPressed: () => showJellySheet<void>(
                context: context,
                builder: (context) {
                  final style = ReaderPanelStyle.of(
                    context,
                    ReaderThemePreset.light,
                  );
                  return SizedBox(
                    height: 100,
                    child: Text('圆角 ${style.tokens.panelRadius}'),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开面板'));
    await tester.pumpAndSettle();
    expect(find.text('圆角 32.0'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets(
    'custom colors reach home and reader themes with inherited layout',
    (tester) async {
      final package = sample();
      final theme = AppTheme.createTheme(Brightness.dark, package: package);
      expect(theme.extension<AppStyleTokens>()!.pageGutter, 24);
      expect(theme.extension<AppStyleTokens>()!.panelRadius, package.radius);
      final reader = ReaderThemePreset.light.theme(theme);
      expect(reader.colorScheme.onSurface, package.dark.text);
      expect(reader.scaffoldBackgroundColor, package.dark.background);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Builder(
            builder: (context) {
              expect(HomePalette.of(context).canvas, package.dark.background);
              expect(HomePalette.accentOf(context), package.dark.accent);
              return const SizedBox();
            },
          ),
        ),
      );
      final eink = AppTheme.createTheme(
        Brightness.dark,
        package: package,
        einkMode: true,
      );
      expect(eink.extension<ThemeColors>(), isNull);
      expect(eink.colorScheme.onSurface, Colors.black);
    },
  );

  testWidgets('editor saves a low contrast theme after warning and pops', (
    tester,
  ) async {
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: const Scaffold(body: Text('主题库')),
      ),
    );
    final package = sample().copyWith(
      light: sample().light.copyWith(text: sample().light.background),
    );
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => ThemeEditorPage(
          store: store,
          baseStyle: package.baseStyle,
          package: package,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('theme-name')), '低对比度');
    await tester.tap(find.byKey(const ValueKey('theme-save')));
    await tester.pumpAndSettle();
    expect(find.text('文字对比度偏低'), findsOneWidget);
    expect(store.themes, isEmpty);
    await tester.tap(find.byKey(const ValueKey('theme-contrast-continue')));
    await tester.pumpAndSettle();
    expect(find.byType(ThemeEditorPage), findsNothing);
    expect(store.selectedPackage!.name, '低对比度');
    expect(tester.takeException(), isNull);
  });
}

class _FailLibraryWrite extends InMemorySharedPreferencesStore {
  _FailLibraryWrite(super.data) : super.withData();
  final started = Completer<void>();
  final release = Completer<void>();
  bool failed = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (!failed) {
      failed = true;
      started.complete();
      await release.future;
      return false;
    }
    return super.setValue(valueType, key, value);
  }
}
