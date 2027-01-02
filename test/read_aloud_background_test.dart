import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/read_aloud_background.dart';
import 'package:image/image.dart' as image;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late ReadAloudBackgroundStore store;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp(
      'read-aloud-effects-test-',
    );
    store = ReadAloudBackgroundStore(directory: () async => directory);
  });

  tearDown(() async {
    store.dispose();
    await directory.delete(recursive: true);
  });

  List<int> package({String target = 'player', String? extraPath}) {
    final manifest = {
      'format': 'reading-ng-listening-effect',
      'version': 2,
      'darkBackgroundAsset': 'assets/night.png',
      'lightBackgroundAsset': 'assets/day.png',
      'theme': {
        'id': 'sample.effect',
        'name': '夜海',
        'effect': {
          'apiVersion': 1,
          'entryClass': 'sample.effect.Plugin',
          'targets': [target],
          'preview': 'assets/preview.png',
        },
        'publication': {'versionName': '1.0', 'author': 'test'},
      },
    };
    final encoded = utf8.encode(jsonEncode(manifest));
    final png = image.encodePng(image.Image(width: 2, height: 2));
    final zip = Archive()
      ..addFile(ArchiveFile('manifest.json', encoded.length, encoded));
    for (final name in [
      'assets/night.png',
      'assets/day.png',
      'assets/preview.png',
    ]) {
      zip.addFile(ArchiveFile(name, png.length, png));
    }
    // Deliberately arbitrary bytes. Inspection and static fallback never load
    // this entry, instantiate a class or contact a rendering service.
    zip.addFile(ArchiveFile('classes.dex', 4, [1, 2, 3, 4]));
    if (extraPath != null) zip.addFile(ArchiveFile(extraPath, 1, [0]));
    return ZipEncoder().encode(zip);
  }

  test('invalid settings normalize to known types and bounded values', () {
    final value = ReadAloudBackgroundSettings.fromJson({
      'kind': 'unknown',
      'effect': 'unknown',
      'fireStyle': 'unknown',
      'flameIntensity': 900,
      'fluidIntensity': -10,
      'catsIntensity': -5,
      'sakuraIntensity': 120,
      'rainNightIntensity': double.nan,
      'customColor': 0x11ffffff,
    });
    expect(value.kind, ReadAloudBackgroundKind.softLight);
    expect(value.effect, ReadAloudMotionEffect.flame);
    expect(value.flameIntensity, 100);
    expect(value.fluidIntensity, 0);
    expect(value.catsIntensity, 0);
    expect(value.sakuraIntensity, 100);
    expect(value.rainNightIntensity, 100);
    expect(value.customColor, 0xffffffff);
  });

  test('legacy settings default each new scene intensity to one hundred', () {
    final value = ReadAloudBackgroundSettings.fromJson({
      'effect': 'fluid',
      'fluidIntensity': 62,
    });
    expect(value.catsIntensity, 100);
    expect(value.sakuraIntensity, 100);
    expect(value.rainNightIntensity, 100);
    expect(value.intensity, 62);
    expect(
      ReadAloudBackgroundSettings.fromJson(value.toJson()).toJson(),
      value.toJson(),
    );
  });

  test('effects keep their own intensity across switches', () {
    var value = const ReadAloudBackgroundSettings().copyWith(intensity: 25);
    value = value.copyWith(effect: ReadAloudMotionEffect.fluid, intensity: 70);
    expect(value.intensity, 70);
    value = value.copyWith(
      effect: ReadAloudMotionEffect.package,
      packageId: 'one',
      intensity: 34,
    );
    expect(value.intensity, 34);
    value = value.copyWith(effect: ReadAloudMotionEffect.flame);
    expect(value.intensity, 25);
    value = value.copyWith(effect: ReadAloudMotionEffect.fluid);
    expect(value.intensity, 70);
    for (final (effect, intensity) in [
      (ReadAloudMotionEffect.cats, 19),
      (ReadAloudMotionEffect.sakura, 51),
      (ReadAloudMotionEffect.rainNight, 83),
    ]) {
      value = value.copyWith(effect: effect, intensity: intensity);
    }
    for (final (effect, intensity) in [
      (ReadAloudMotionEffect.flame, 25),
      (ReadAloudMotionEffect.fluid, 70),
      (ReadAloudMotionEffect.cats, 19),
      (ReadAloudMotionEffect.sakura, 51),
      (ReadAloudMotionEffect.rainNight, 83),
    ]) {
      value = value.copyWith(effect: effect);
      expect(value.intensity, intensity, reason: effect.name);
    }
  });

  for (final effect in ReadAloudMotionEffect.values.where((e) => e.isScene)) {
    test(
      '${effect.name} persists color and intensity without saving preview',
      () async {
        final next = const ReadAloudBackgroundSettings().copyWith(
          kind: ReadAloudBackgroundKind.motion,
          effect: effect,
          intensity: 63,
          colorMode: ReadAloudColorMode.custom,
          customColor: 0xffa245c6,
        );
        await store.update(next);
        store.preview(next.copyWith(intensity: 8, customColor: 0xff12a365));
        expect(store.value.intensity, 8);
        final fresh = ReadAloudBackgroundStore(
          directory: () async => directory,
        );
        addTearDown(fresh.dispose);
        await fresh.load();
        expect(fresh.value.toJson(), next.toJson());
        store.discardPreview();
        expect(store.value.toJson(), next.toJson());
      },
    );
  }

  test(
    'persisted choices survive a fresh store, preview can be discarded',
    () async {
      final next = const ReadAloudBackgroundSettings().copyWith(
        kind: ReadAloudBackgroundKind.motion,
        effect: ReadAloudMotionEffect.fluid,
        fluidStyle: ReadAloudFluidStyle.water,
        intensity: 62,
        colorMode: ReadAloudColorMode.custom,
        customColor: 0xff123456,
      );
      await store.update(next);
      store.preview(next.copyWith(intensity: 17));
      expect(store.value.intensity, 17);
      store.discardPreview();
      expect(store.value.intensity, 62);
      final fresh = ReadAloudBackgroundStore(directory: () async => directory);
      addTearDown(fresh.dispose);
      await fresh.load();
      expect(fresh.value.toJson(), next.toJson());
    },
  );

  test('NG package import saves bytes without activating its code', () async {
    final bytes = package();
    final imported = await store.importPackage(Uint8List.fromList(bytes));
    expect(await File(imported.archivePath).readAsBytes(), bytes);
    expect(await File(imported.previewPath).exists(), isTrue);
    expect(store.packages.single.id, 'sample.effect');
    expect(store.value.kind, ReadAloudBackgroundKind.softLight);
    expect(ReadAloudEffectPackage.runtimeStatus, contains('尚未启用'));
  });

  test('wrong targets and traversal are rejected without installing', () async {
    await expectLater(
      store.importPackage(Uint8List.fromList(package(target: 'app'))),
      throwsFormatException,
    );
    await expectLater(
      store.importPackage(Uint8List.fromList(package(extraPath: '../escape'))),
      throwsFormatException,
    );
    expect(store.packages, isEmpty);
    expect(await directory.list().toList(), isEmpty);
  });

  test('removing selected package restores a safe static background', () async {
    final imported = await store.importPackage(Uint8List.fromList(package()));
    await store.update(
      store.value.copyWith(
        kind: ReadAloudBackgroundKind.motion,
        effect: ReadAloudMotionEffect.package,
        packageId: imported.id,
      ),
    );
    await store.removePackage(imported.id);
    expect(store.value.kind, ReadAloudBackgroundKind.softLight);
    expect(store.value.packageId, isNull);
    expect(await File(imported.archivePath).exists(), isFalse);
    expect(store.packages, isEmpty);
  });
}
