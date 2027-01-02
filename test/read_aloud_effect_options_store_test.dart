import 'dart:io';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/audio_read_aloud_art.dart';
import 'package:fqapp/pages/audio_read_aloud_background.dart';
import 'package:fqapp/services/read_aloud_background.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/read_aloud_effect_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late ReadAloudBackgroundStore store;
  late List<({String hash, bool approved})> approvals;
  bool failApproval = false, failRevocation = false, failPreferences = false;
  bool available = true;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('effect-options-store-');
    approvals = [];
    failApproval = failRevocation = failPreferences = false;
    available = true;
    store = ReadAloudBackgroundStore(
      directory: () async => directory,
      preferences: () async {
        if (failPreferences) throw StateError('fixture storage failure');
        return SharedPreferences.getInstance();
      },
      runtimeAvailable: () async => available,
      runtimeApproval: (package, approved) async {
        approvals.add((hash: package.sha256, approved: approved));
        if (approved && failApproval || !approved && failRevocation) {
          throw StateError('fixture native approval failure');
        }
      },
    );
  });

  tearDown(() async {
    store.dispose();
    await directory.delete(recursive: true);
  });

  test(
    'theme palette seeds survive parameter edits and a fresh store',
    () async {
      final package = await store.importPackage(
        readAloudEffectFixture(
          playerPalette: 'theme',
          colors: {'lightSeed': 0x22123456, 'darkSeed': -0x00a98766},
        ),
      );
      expect(package.playerPalette, 'theme');
      expect(package.lightSeed, 0xff123456);
      expect(package.darkSeed, 0xff56789a);
      await store.update(
        store.value.copyWith(
          kind: ReadAloudBackgroundKind.motion,
          effect: ReadAloudMotionEffect.package,
          packageId: package.id,
        ),
      );
      store.previewPackageValues(package, {...package.values, 'speed': '.5'});
      expect(store.selectedPackage!.lightSeed, 0xff123456);
      await store.savePackageValues(package, {
        ...package.values,
        'speed': '1.5',
      });
      final fresh = ReadAloudBackgroundStore(directory: () async => directory);
      addTearDown(fresh.dispose);
      await fresh.load();
      expect(fresh.playerSeed(dark: false), 0xff123456);
      expect(fresh.playerSeed(dark: true), 0xff56789a);
      expect(fresh.selectedPackage!.values['speed'], '1.5');
      expect(fresh.selectedPackage!.runApproved, isFalse);
      expect(approvals, isEmpty);
    },
  );

  test(
    'theme palette follows selection and leaves cover defaults intact',
    () async {
      final package = await store.importPackage(
        readAloudEffectFixture(
          playerPalette: 'theme',
          colors: {'lightSeed': 0xff123456, 'darkSeed': 0xff56789a},
        ),
      );
      final selected = store.value.copyWith(
        kind: ReadAloudBackgroundKind.motion,
        effect: ReadAloudMotionEffect.package,
        packageId: package.id,
        intensity: 0,
      );
      await store.update(selected);
      expect(store.playerSeed(dark: true), 0xff56789a);
      expect(store.playerSeed(dark: true, eink: true), isNull);
      store.preview(selected.copyWith(kind: ReadAloudBackgroundKind.softLight));
      expect(store.playerSeed(dark: true), isNull);
      store.preview(selected.copyWith(effect: ReadAloudMotionEffect.fluid));
      expect(store.playerSeed(dark: true), isNull);
      store.preview(selected.copyWith(packageId: 'missing.effect'));
      expect(store.playerSeed(dark: true), isNull);
      store.discardPreview();
      expect(store.playerSeed(dark: false), 0xff123456);
      final legacy = package.toJson()
        ..remove('playerPalette')
        ..remove('colors');
      expect(ReadAloudEffectPackage.fromJson(legacy).playerPalette, 'cover');
      expect(
        ReadAloudEffectPackage.fromJson(legacy).playerSeed(dark: true),
        isNull,
      );
      final cover = await store.importPackage(
        readAloudEffectFixture(
          revision: 2,
          playerPalette: 'cover',
          colors: {'lightSeed': 0xff112233, 'darkSeed': 0xff445566},
        ),
      );
      expect(cover.lightSeed, 0xff112233);
      expect(store.playerSeed(dark: true), isNull);
    },
  );

  test(
    'replacement and deletion invalidate the selected theme palette',
    () async {
      final original = await store.importPackage(
        readAloudEffectFixture(
          playerPalette: 'theme',
          colors: {'lightSeed': 0xff123456, 'darkSeed': 0xff56789a},
        ),
      );
      await store.update(
        store.value.copyWith(
          kind: ReadAloudBackgroundKind.motion,
          effect: ReadAloudMotionEffect.package,
          packageId: original.id,
        ),
      );
      await store.importPackage(
        readAloudEffectFixture(
          revision: 2,
          playerPalette: 'theme',
          colors: {'lightSeed': 0xffabcdef, 'darkSeed': 0xff987654},
        ),
      );
      expect(store.playerSeed(dark: false), 0xffabcdef);
      expect(store.playerSeed(dark: true), 0xff987654);
      await store.removePackage(original.id);
      expect(store.playerSeed(dark: true), isNull);
      expect(store.value.kind, ReadAloudBackgroundKind.softLight);
    },
  );

  test(
    'reimport upgrades legacy palette metadata without losing exact consent',
    () async {
      final bytes = readAloudEffectFixture(
        playerPalette: 'theme',
        colors: {'lightSeed': 0xff123456, 'darkSeed': 0xff56789a},
      );
      final package = await store.importPackage(bytes);
      await store.savePackageValues(package, {
        ...package.values,
        'speed': '.5',
      });
      await store.setPackageRunApproved(package, approved: true);
      final preferences = await SharedPreferences.getInstance();
      final saved =
          jsonDecode(
                preferences.getString(ReadAloudBackgroundStore.preferenceKey)!,
              )
              as Map;
      final legacy = (saved['packages'] as List).single as Map;
      legacy.remove('playerPalette');
      legacy.remove('colors');
      await preferences.setString(
        ReadAloudBackgroundStore.preferenceKey,
        jsonEncode(saved),
      );
      final fresh = ReadAloudBackgroundStore(
        directory: () async => directory,
        runtimeApproval: (_, _) async =>
            fail('same archive must keep its approval'),
      );
      addTearDown(fresh.dispose);
      await fresh.load();
      expect(fresh.packages.single.playerPalette, 'cover');
      final upgraded = await fresh.importPackage(bytes);
      expect(upgraded.playerPalette, 'theme');
      expect(upgraded.lightSeed, 0xff123456);
      expect(upgraded.darkSeed, 0xff56789a);
      expect(upgraded.values['speed'], '.5');
      expect(upgraded.runApproved, isTrue);
    },
  );

  final invalidPalettes = <({Object? mode, Object? colors})>[
    (mode: 'unknown', colors: null),
    (mode: 1, colors: null),
    (mode: 'theme', colors: null),
    (mode: 'theme', colors: {'lightSeed': 0xff123456}),
    (mode: 'theme', colors: {'lightSeed': '#123456', 'darkSeed': 0xff123456}),
    (mode: 'theme', colors: {'lightSeed': 1.5, 'darkSeed': 0xff123456}),
    (mode: 'theme', colors: {'lightSeed': 0x100000000, 'darkSeed': 0xff123456}),
  ];
  for (final (index, palette) in invalidPalettes.indexed) {
    test(
      'invalid theme palette $index is rejected before installation',
      () async {
        await expectLater(
          store.importPackage(
            readAloudEffectFixture(
              playerPalette: palette.mode,
              colors: palette.colors,
            ),
          ),
          throwsFormatException,
        );
        expect(store.packages, isEmpty);
        expect(await directory.list().toList(), isEmpty);
        expect(approvals, isEmpty);
      },
    );
  }

  testWidgets(
    'backdrop republishes palette for brightness, preview and removal',
    (tester) async {
      late ReadAloudEffectPackage package;
      await tester.runAsync(() async {
        package = await store.importPackage(
          readAloudEffectFixture(
            playerPalette: 'theme',
            colors: {'lightSeed': 0xff123456, 'darkSeed': 0xff56789a},
          ),
        );
        await store.update(
          store.value.copyWith(
            kind: ReadAloudBackgroundKind.motion,
            effect: ReadAloudMotionEffect.package,
            packageId: package.id,
          ),
        );
      });
      final color = ValueNotifier(ReadAloudCoverTheme.fallback);
      final drawerColor = ValueNotifier(const Color(0xff33aa66));
      Future<void> mount(
        Brightness brightness, {
        bool eink = false,
        bool publish = true,
        ReadAloudBackgroundStore? backgroundStore,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            themeAnimationDuration: Duration.zero,
            home: ReadAloudCoverTheme(
              color: color,
              drawerColor: drawerColor,
              child: SizedBox(
                width: 100,
                height: 100,
                child: ReadAloudBackdrop(
                  store: backgroundStore ?? store,
                  eink: eink,
                  oled: false,
                  publishCoverColor: publish,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
      }

      await mount(Brightness.light);
      expect(color.value, const Color(0xff123456));
      final coverDrawerColor = drawerColor.value;
      await mount(Brightness.dark);
      expect(color.value, const Color(0xff56789a));
      expect(drawerColor.value, coverDrawerColor);
      store.preview(
        store.value.copyWith(kind: ReadAloudBackgroundKind.softLight),
      );
      store.discardPreview();
      await tester.pump();
      expect(color.value, const Color(0xff56789a));
      const previewSentinel = Color(0xff33aa66);
      drawerColor.value = previewSentinel;
      await mount(Brightness.light, publish: false);
      expect(color.value, const Color(0xff56789a));
      expect(drawerColor.value, previewSentinel);
      await mount(Brightness.light, eink: true);
      expect(color.value, ReadAloudCoverTheme.fallback);
      await mount(Brightness.light);
      expect(color.value, const Color(0xff123456));
      final second = ReadAloudBackgroundStore(directory: () async => directory);
      await tester.runAsync(second.load);
      second.preview(
        second.value.copyWith(kind: ReadAloudBackgroundKind.softLight),
      );
      await mount(Brightness.light, backgroundStore: second);
      expect(color.value, ReadAloudCoverTheme.fallback);
      store.preview(
        store.value.copyWith(kind: ReadAloudBackgroundKind.softLight),
      );
      store.discardPreview();
      await tester.pump();
      expect(color.value, ReadAloudCoverTheme.fallback);
      await mount(Brightness.light);
      second.dispose();
      expect(color.value, const Color(0xff123456));
      await tester.runAsync(() => store.removePackage(package.id));
      await tester.pump();
      expect(color.value, ReadAloudCoverTheme.fallback);
      await tester.pumpWidget(const SizedBox.shrink());
      color.dispose();
      drawerColor.dispose();
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'import provides complete validated defaults and never accepts ZIP consent',
    () async {
      final package = await store.importPackage(
        readAloudEffectFixture(
          values: {'speed': '1.5', 'tint': 'invalid', 'unlisted': 'ignored'},
        ),
      );
      expect(package.values, {
        'speed': '1.5',
        'shape': 'smoke',
        'sparkle': 'false',
        'tint': '#FF123456',
      });
      expect(package.parameters.map((parameter) => parameter.type), [
        'range',
        'choice',
        'boolean',
        'color',
      ]);
      expect(package.defaultValues['speed'], '1');
      expect(package.runApproved, isFalse);
      expect(approvals, isEmpty);
    },
  );

  test(
    'schema range snapping and value acceptance follow NG supported types',
    () {
      final range = ReadAloudEffectParameter.fromJson(
        effectParameterSchema.first,
      );
      expect(range.snap(.87), '0.75');
      expect(range.snap(999), '2');
      expect(range.snap(double.nan), '1');
      expect(range.accepts('NaN'), isFalse);
      expect(range.accepts('2.1'), isFalse);
      final boolean = ReadAloudEffectParameter.fromJson(
        effectParameterSchema[2],
      );
      expect(boolean.accepts('TRUE'), isFalse);
      expect(boolean.accepts('false'), isTrue);
      final color = ReadAloudEffectParameter.fromJson(effectParameterSchema[3]);
      expect(color.accepts('#123456'), isTrue);
      expect(color.accepts('#AA123456'), isTrue);
      expect(color.accepts('red'), isFalse);
    },
  );

  for (final malformed in <Object>[
    [
      {'key': 'code', 'label': '代码', 'type': 'script', 'defaultValue': 'x'},
    ],
    [effectParameterSchema.first, effectParameterSchema.first],
    [
      {
        'key': 'speed',
        'label': '速度',
        'type': 'range',
        'defaultValue': '1',
        'min': 2,
        'max': 0,
      },
    ],
    [
      {
        'key': 'choice',
        'label': '选项',
        'type': 'choice',
        'defaultValue': 'a',
        'options': [
          {'value': 'a', 'label': '甲'},
          {'value': 'a', 'label': '乙'},
        ],
      },
    ],
    {'wrong': 'schema'},
  ]) {
    test(
      'malformed schema is rejected before installing ${malformed.toString()}',
      () async {
        await expectLater(
          store.importPackage(readAloudEffectFixture(schema: malformed)),
          throwsFormatException,
        );
        expect(store.packages, isEmpty);
        expect(await directory.list().toList(), isEmpty);
        expect(approvals, isEmpty);
      },
    );
  }

  test(
    'parameter preview reaches selected package without saving or granting execution',
    () async {
      final package = await store.importPackage(readAloudEffectFixture());
      await store.update(
        store.value.copyWith(
          effect: ReadAloudMotionEffect.package,
          packageId: package.id,
        ),
      );
      store.previewPackageValues(package, {
        ...package.values,
        'speed': '1.75',
        'shape': 'wave',
      });
      expect(store.selectedPackage!.values['speed'], '1.75');
      expect(store.selectedPackage!.values['shape'], 'wave');
      expect(store.selectedPackage!.runApproved, isFalse);
      final fresh = ReadAloudBackgroundStore(directory: () async => directory);
      addTearDown(fresh.dispose);
      await fresh.load();
      expect(fresh.packages.single.values['speed'], '1');
      store.discardPackagePreview(package);
      expect(store.selectedPackage!.values['speed'], '1');
      expect(approvals, isEmpty);
    },
  );

  test(
    'saving parameters and independent intensity survives a fresh store',
    () async {
      final package = await store.importPackage(readAloudEffectFixture());
      await store.update(
        store.value.copyWith(
          kind: ReadAloudBackgroundKind.motion,
          effect: ReadAloudMotionEffect.package,
          packageId: package.id,
        ),
      );
      final values = {
        ...package.values,
        'speed': '1.25',
        'shape': 'wave',
        'sparkle': 'true',
        'tint': '#AA987654',
      };
      store.previewPackageValues(package, values);
      await store.savePackageValues(package, values, intensity: 37);
      expect(store.value.intensity, 37);
      expect(store.value.flameIntensity, 40);
      final fresh = ReadAloudBackgroundStore(directory: () async => directory);
      addTearDown(fresh.dispose);
      await fresh.load();
      expect(fresh.selectedPackage!.values, values);
      expect(fresh.value.intensity, 37);
      expect(fresh.packages.single.runApproved, isFalse);
      await expectLater(
        store.savePackageValues(package, {'shape': 'missing'}),
        throwsFormatException,
      );
      await expectLater(
        store.savePackageValues(package, {'extra': 'value'}),
        throwsFormatException,
      );
      expect(store.packages.single.values, values);
      expect(approvals, isEmpty);
    },
  );

  test(
    'approval verifies archive and persists only the confirmed digest',
    () async {
      final package = await store.importPackage(readAloudEffectFixture());
      await store.setPackageRunApproved(package, approved: true);
      expect(store.packages.single.runApproved, isTrue);
      expect(approvals, [(hash: package.sha256, approved: true)]);
      final fresh = ReadAloudBackgroundStore(directory: () async => directory);
      addTearDown(fresh.dispose);
      await fresh.load();
      expect(fresh.packages.single.runApproved, isTrue);
      await store.setPackageRunApproved(package, approved: false);
      expect(store.packages.single.runApproved, isFalse);
      await File(package.archivePath).writeAsBytes([9, 8, 7]);
      final before = approvals.length;
      await expectLater(
        store.setPackageRunApproved(package, approved: true),
        throwsStateError,
      );
      expect(approvals, hasLength(before));
      expect(store.packages.single.runApproved, isFalse);
    },
  );

  test(
    'unsupported device and native failure retain static defaults',
    () async {
      final package = await store.importPackage(readAloudEffectFixture());
      available = false;
      await expectLater(
        store.setPackageRunApproved(package, approved: true),
        throwsStateError,
      );
      expect(approvals, isEmpty);
      available = true;
      failApproval = true;
      await expectLater(
        store.setPackageRunApproved(package, approved: true),
        throwsStateError,
      );
      expect(approvals, [
        (hash: package.sha256, approved: true),
        (hash: package.sha256, approved: false),
      ]);
      expect(store.packages.single.runApproved, isFalse);
    },
  );

  test('local persistence failure rolls back the native approval', () async {
    final package = await store.importPackage(readAloudEffectFixture());
    failPreferences = true;
    await expectLater(
      store.setPackageRunApproved(package, approved: true),
      throwsStateError,
    );
    expect(approvals, [
      (hash: package.sha256, approved: true),
      (hash: package.sha256, approved: false),
    ]);
    expect(store.packages.single.runApproved, isFalse);
    failPreferences = false;
    final fresh = ReadAloudBackgroundStore(directory: () async => directory);
    addTearDown(fresh.dispose);
    await fresh.load();
    expect(fresh.packages.single.runApproved, isFalse);
  });

  test(
    'revocation failure still stops local rendering and persists false',
    () async {
      final package = await store.importPackage(readAloudEffectFixture());
      await store.setPackageRunApproved(package, approved: true);
      failRevocation = true;
      await expectLater(
        store.setPackageRunApproved(package, approved: false),
        throwsStateError,
      );
      expect(store.packages.single.runApproved, isFalse);
      final fresh = ReadAloudBackgroundStore(directory: () async => directory);
      addTearDown(fresh.dispose);
      await fresh.load();
      expect(fresh.packages.single.runApproved, isFalse);
    },
  );

  test('replacement revokes old consent and rejects all stale edits', () async {
    final old = await store.importPackage(readAloudEffectFixture());
    await store.setPackageRunApproved(old, approved: true);
    final replacement = await store.importPackage(
      readAloudEffectFixture(revision: 2),
    );
    expect(replacement.sha256, isNot(old.sha256));
    expect(replacement.runApproved, isFalse);
    expect(store.packages.single.runApproved, isFalse);
    expect(approvals.last, (hash: old.sha256, approved: false));
    await expectLater(
      store.setPackageRunApproved(old, approved: true),
      throwsStateError,
    );
    await expectLater(
      store.savePackageValues(old, old.values),
      throwsStateError,
    );
    expect(() => store.previewPackageValues(old, old.values), throwsStateError);
    expect(
      approvals.where(
        (entry) => entry.hash == replacement.sha256 && entry.approved,
      ),
      isEmpty,
    );
  });

  test(
    'identical ZIP import preserves consent and saved parameter values',
    () async {
      final bytes = readAloudEffectFixture();
      final package = await store.importPackage(bytes);
      await store.savePackageValues(package, {
        ...package.values,
        'speed': '.5',
      });
      await store.setPackageRunApproved(package, approved: true);
      final before = approvals.length;
      final same = await store.importPackage(bytes);
      expect(same.runApproved, isTrue);
      expect(same.values['speed'], '.5');
      expect(approvals, hasLength(before));
    },
  );

  test(
    'deleting a package revokes its exact archive and removes previews',
    () async {
      final package = await store.importPackage(readAloudEffectFixture());
      await store.setPackageRunApproved(package, approved: true);
      store.previewPackageValues(package, {...package.values, 'speed': '.5'});
      await store.removePackage(package.id);
      expect(approvals.last, (hash: package.sha256, approved: false));
      expect(store.packages, isEmpty);
      expect(await File(package.archivePath).exists(), isFalse);
    },
  );

  test(
    'default bridge sends the exact path, digest and explicit native approval',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('fqapp/read_aloud_effect');
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final bridged = ReadAloudBackgroundStore(
        directory: () async => directory,
      );
      addTearDown(bridged.dispose);
      final package = await bridged.importPackage(readAloudEffectFixture());
      await bridged.setPackageRunApproved(package, approved: true);
      expect(calls.first.method, 'available');
      expect(calls.last.method, 'setApproved');
      expect(calls.last.arguments, {
        'archivePath': package.archivePath,
        'sha256': package.sha256,
        'approved': true,
      });
      await bridged.setPackageRunApproved(package, approved: false);
      expect((calls.last.arguments as Map)['approved'], isFalse);
    },
  );
}
