import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fqapp/pages/read_aloud_effect_options.dart';
import 'package:fqapp/services/read_aloud_background.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/read_aloud_effect_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late ReadAloudBackgroundStore store;
  late List<({String hash, bool approved})> approvals;
  bool available = true, failApproval = false;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('effect-options-widget-');
    approvals = [];
    available = true;
    failApproval = false;
    store = ReadAloudBackgroundStore(
      directory: () async => directory,
      runtimeAvailable: () async => available,
      runtimeApproval: (package, approved) async {
        approvals.add((hash: package.sha256, approved: approved));
        if (approved && failApproval) {
          throw StateError('fixture native failure');
        }
      },
    );
  });

  tearDown(() async {
    store.dispose();
    await directory.delete(recursive: true);
  });

  Future<void> mount(
    WidgetTester tester, {
    bool eink = false,
    double scale = 1,
    Map<String, String> values = const {},
  }) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      final package = await store.importPackage(
        readAloudEffectFixture(values: values),
      );
      await store.update(
        store.value.copyWith(
          kind: ReadAloudBackgroundKind.motion,
          effect: ReadAloudMotionEffect.package,
          packageId: package.id,
        ),
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: eink ? ThemeData.light() : ThemeData.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: AnimatedBuilder(
              animation: store,
              builder: (_, _) => ReadAloudEffectOptions(
                store: store,
                package: store.packages.single,
                eink: eink,
              ),
            ),
          ),
        ),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await flush(tester);
    });
    await flush(tester);
  }

  Future<void> press(WidgetTester tester, String key) async {
    final finder = find.byKey(ValueKey(key));
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await flush(tester);
    if (key == 'read-aloud-effect-approve-confirm') {
      // Hashing the imported ZIP actually reads a file. Widget fake time
      // cannot advance its stream or the platform filesystem callbacks.
      for (var i = 0; i < 100; i++) {
        final control = tester.widget<SwitchListTile>(
          find.byKey(const ValueKey('read-aloud-effect-run-approved')),
        );
        if (control.onChanged != null) break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
    }
  }

  void changeRange(WidgetTester tester, double value) {
    tester
        .widget<Slider>(
          find.byKey(const ValueKey('read-aloud-effect-range-speed')),
        )
        .onChanged!(value);
  }

  testWidgets(
    'schema controls publish real parameter snapshots and save without executing code',
    (tester) async {
      await mount(tester);
      changeRange(tester, .87);
      await flush(tester);
      tester
          .widget<DropdownButton<String>>(
            find.byKey(const ValueKey('read-aloud-effect-choice-shape')),
          )
          .onChanged!('wave');
      await flush(tester);
      await press(tester, 'read-aloud-effect-boolean-sparkle');
      await tester.ensureVisible(
        find.byKey(const ValueKey('read-aloud-effect-color-tint')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('read-aloud-effect-color-tint')),
        '#ABCDEF',
      );
      await flush(tester);
      tester
          .widget<Slider>(
            find.byKey(const ValueKey('read-aloud-effect-intensity')),
          )
          .onChanged!(38);
      await flush(tester);
      expect(store.selectedPackage!.values, {
        'speed': '0.75',
        'shape': 'wave',
        'sparkle': 'true',
        'tint': '#ABCDEF',
      });
      expect(store.value.intensity, 38);
      expect(store.selectedPackage!.runApproved, isFalse);
      await press(tester, 'read-aloud-effect-save');
      final fresh = ReadAloudBackgroundStore(directory: () async => directory);
      addTearDown(fresh.dispose);
      await fresh.load();
      expect(fresh.selectedPackage!.values, store.selectedPackage!.values);
      expect(fresh.value.intensity, 38);
      expect(approvals, isEmpty);
    },
  );

  testWidgets(
    'restore and defaults change the effective values and keep explicit saving',
    (tester) async {
      await mount(tester, values: {'speed': '1.5'});
      changeRange(tester, .5);
      await flush(tester);
      expect(store.selectedPackage!.values['speed'], '0.5');
      await press(tester, 'read-aloud-effect-restore');
      expect(store.selectedPackage!.values['speed'], '1.5');
      changeRange(tester, .25);
      await flush(tester);
      await press(tester, 'read-aloud-effect-reset');
      expect(
        store.selectedPackage!.values,
        store.selectedPackage!.defaultValues,
      );
      await press(tester, 'read-aloud-effect-save');
      expect(store.packages.single.values['speed'], '1');
      expect(approvals, isEmpty);
    },
  );

  testWidgets('invalid color stays out of the snapshot and blocks saving', (
    tester,
  ) async {
    await mount(tester);
    await tester.ensureVisible(
      find.byKey(const ValueKey('read-aloud-effect-color-tint')),
    );
    await tester.enterText(
      find.byKey(const ValueKey('read-aloud-effect-color-tint')),
      'invalid',
    );
    await flush(tester);
    expect(find.text('请输入 #RRGGBB 或 #AARRGGBB 颜色'), findsOneWidget);
    expect(store.selectedPackage!.values['tint'], '#FF123456');
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('read-aloud-effect-save')),
          )
          .onPressed,
      isNull,
    );
    await tester.enterText(
      find.byKey(const ValueKey('read-aloud-effect-color-tint')),
      '#FFAA2200',
    );
    await flush(tester);
    expect(store.selectedPackage!.values['tint'], '#FFAA2200');
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('read-aloud-effect-save')),
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets(
    'approval remains off after cancel and native receives only confirmed digest',
    (tester) async {
      await mount(tester);
      final hash = store.packages.single.sha256;
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('read-aloud-effect-run-approved')),
            )
            .value,
        isFalse,
      );
      await press(tester, 'read-aloud-effect-run-approved');
      expect(find.text('允许运行这个特效包'), findsOneWidget);
      expect(find.text(hash), findsOneWidget);
      await tester.tap(find.text('保持静态'));
      await flush(tester);
      expect(approvals, isEmpty);
      expect(store.packages.single.runApproved, isFalse);
      await press(tester, 'read-aloud-effect-run-approved');
      await press(tester, 'read-aloud-effect-approve-confirm');
      expect(store.packages.single.runApproved, isTrue);
      expect(approvals, [(hash: hash, approved: true)]);
      await press(tester, 'read-aloud-effect-run-approved');
      expect(store.packages.single.runApproved, isFalse);
      expect(approvals.last, (hash: hash, approved: false));
    },
  );

  testWidgets(
    'native approval failure keeps static state with a visible error',
    (tester) async {
      failApproval = true;
      await mount(tester);
      await press(tester, 'read-aloud-effect-run-approved');
      await press(tester, 'read-aloud-effect-approve-confirm');
      expect(store.packages.single.runApproved, isFalse);
      expect(find.text('未能启用特效运行，继续使用静态备用图。'), findsOneWidget);
      expect(approvals.map((entry) => entry.approved), [true, false]);
    },
  );

  testWidgets(
    'unsupported runtime keeps the run switch disabled while parameters remain editable',
    (tester) async {
      available = false;
      await mount(tester);
      final switchTile = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('read-aloud-effect-run-approved')),
      );
      expect(switchTile.onChanged, isNull);
      expect(switchTile.value, isFalse);
      changeRange(tester, 1.25);
      await flush(tester);
      expect(store.selectedPackage!.values['speed'], '1.25');
      expect(approvals, isEmpty);
    },
  );

  testWidgets(
    'eink large text remains static and all controls fit a narrow screen',
    (tester) async {
      await mount(tester, eink: true, scale: 2);
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('read-aloud-effect-run-approved')),
            )
            .onChanged,
        isNull,
      );
      expect(find.text('墨水屏只使用静态备用图。'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(
        find.byKey(const ValueKey('read-aloud-effect-save')),
      );
      await flush(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('closing discards parameter and intensity previews', (
    tester,
  ) async {
    await mount(tester, values: {'speed': '1.5'});
    changeRange(tester, .25);
    tester
        .widget<Slider>(
          find.byKey(const ValueKey('read-aloud-effect-intensity')),
        )
        .onChanged!(18);
    await flush(tester);
    expect(store.value.intensity, 18);
    await tester.pumpWidget(const SizedBox.shrink());
    await flush(tester);
    expect(store.selectedPackage!.values['speed'], '1.5');
    expect(store.value.intensity, 100);
    expect(approvals, isEmpty);
  });

  testWidgets(
    'switching stores with a dirty draft defers notifications and preserves the new preview',
    (tester) async {
      late ReadAloudBackgroundStore second;
      final selected = ValueNotifier(false);
      await tester.runAsync(() async {
        second = ReadAloudBackgroundStore(
          directory: () async => directory,
          runtimeAvailable: () async => false,
          runtimeApproval: (_, _) async {},
        );
        await store.importPackage(readAloudEffectFixture());
        await second.importPackage(
          readAloudEffectFixture(id: 'test.other', values: {'speed': '1.5'}),
        );
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: AnimatedBuilder(
                animation: Listenable.merge([store, second, selected]),
                builder: (_, _) {
                  final active = selected.value ? second : store;
                  final id = selected.value ? 'test.other' : 'test.effect';
                  return ReadAloudEffectOptions(
                    store: active,
                    package: active.packages.firstWhere(
                      (package) => package.id == id,
                    ),
                    eink: false,
                  );
                },
              ),
            ),
          ),
        ),
      );
      await flush(tester);
      changeRange(tester, .25);
      await flush(tester);
      expect(store.packages.single.values['speed'], '0.25');
      selected.value = true;
      await flush(tester);
      expect(tester.takeException(), isNull);
      expect(store.packages.single.values['speed'], '1');
      expect(
        second.packages.firstWhere((p) => p.id == 'test.other').values['speed'],
        '1.5',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await flush(tester);
      second.dispose();
      selected.dispose();
    },
  );

  testWidgets(
    'replacement during confirmation cannot authorize its new digest',
    (tester) async {
      await mount(tester);
      final previous = store.packages.single.sha256;
      await press(tester, 'read-aloud-effect-run-approved');
      await tester.runAsync(
        () => store.importPackage(readAloudEffectFixture(revision: 2)),
      );
      await flush(tester);
      expect(store.packages.single.sha256, isNot(previous));
      await press(tester, 'read-aloud-effect-approve-confirm');
      expect(store.packages.single.runApproved, isFalse);
      expect(approvals.where((entry) => entry.approved), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}

Future<void> flush(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  await tester.pump();
}
