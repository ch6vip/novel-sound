import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Offset, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/read_aloud_character_art.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late ReadAloudCharacterArtStore store;

  Uint8List picture({int width = 40, int height = 80}) {
    final image = img.Image(width: width, height: height);
    img.fill(image, color: img.ColorRgb8(90, 140, 190));
    return Uint8List.fromList(img.encodePng(image));
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('read-aloud-art-');
    store = ReadAloudCharacterArtStore(
      'book/a',
      directory: () async => directory,
    );
    await store.load();
  });
  tearDown(() async {
    store.dispose();
    await directory.delete(recursive: true);
  });

  test(
    'book and role art persist independently with silhouette settings',
    () async {
      final draft = store.draft();
      await draft.setImage('甲', picture(), avatar: true);
      await draft.setImage('甲', picture(width: 60), avatar: false);
      draft.set(
        '甲',
        draft['甲'].copyWith(
          gender: CharacterArtGender.female,
          role: CharacterArtRole.lead,
        ),
      );
      draft.set(
        '乙',
        const ReadAloudCharacterArt(
          gender: CharacterArtGender.male,
          role: CharacterArtRole.support,
        ),
      );
      draft.setStyle(CharacterSilhouetteStyle.ancient);
      await draft.commit();
      final avatar = store['甲'].avatarPath!,
          portrait = store['甲'].portraitPath!;
      expect(avatar, isNot(portrait));
      expect(await File(avatar).exists(), isTrue);
      expect(await File(portrait).exists(), isTrue);
      expect(
        p.basename(p.dirname(p.dirname(avatar))),
        'read-aloud-character-art',
      );

      final reloaded = ReadAloudCharacterArtStore(
        'book/a',
        directory: () async => directory,
      );
      await reloaded.load();
      expect(reloaded['甲'].avatarPath, avatar);
      expect(reloaded['甲'].portraitPath, portrait);
      expect(reloaded['甲'].gender, CharacterArtGender.female);
      expect(reloaded['乙'].role, CharacterArtRole.support);
      expect(reloaded.lead, '甲');
      expect(reloaded.style, CharacterSilhouetteStyle.ancient);
      final other = ReadAloudCharacterArtStore(
        'book/b',
        directory: () async => directory,
      );
      await other.load();
      expect(other['甲'].avatarPath, isNull);
      expect(other.lead, isNull);
      reloaded.dispose();
      other.dispose();
    },
  );

  test(
    'cancel removes staged files and keeps saved images and metadata',
    () async {
      final original = store.draft();
      await original.setImage('甲', picture(), avatar: true);
      await original.commit();
      final saved = store['甲'].avatarPath!;
      final prefs = await SharedPreferences.getInstance();
      final previous = prefs.getString(store.preferenceKey);
      final pending = store.draft();
      await pending.setImage('甲', picture(width: 50), avatar: true);
      final staged = pending['甲'].avatarPath!;
      pending.setStyle(CharacterSilhouetteStyle.fantasy);
      expect(store['甲'].avatarPath, saved);
      expect(await File(saved).exists(), isTrue);
      await pending.discard();
      expect(await File(staged).exists(), isFalse);
      expect(await File(saved).exists(), isTrue);
      expect(prefs.getString(store.preferenceKey), previous);
      expect(store.style, CharacterSilhouetteStyle.auto);
    },
  );

  test('only successful replacement removes old images', () async {
    final original = store.draft();
    await original.setImage('甲', picture(), avatar: true);
    await original.commit();
    final old = store['甲'].avatarPath!;
    final pending = store.draft();
    await pending.setImage('甲', picture(width: 60), avatar: true);
    final replacement = pending['甲'].avatarPath!;
    final prefs = await SharedPreferences.getInstance();
    final previous = prefs.getString(store.preferenceKey);
    await expectLater(
      pending.commit(apply: () async => throw StateError('engine changed')),
      throwsStateError,
    );
    expect(store['甲'].avatarPath, old);
    expect(prefs.getString(store.preferenceKey), previous);
    expect(await File(old).exists(), isTrue);
    expect(await File(replacement).exists(), isTrue);
    await pending.commit();
    expect(store['甲'].avatarPath, replacement);
    expect(await File(old).exists(), isFalse);
    expect(await File(replacement).exists(), isTrue);
  });

  test('stale drafts cannot overwrite a committed change', () async {
    final first = store.draft(), second = store.draft();
    first.setStyle(CharacterSilhouetteStyle.modern);
    await first.commit();
    second.setStyle(CharacterSilhouetteStyle.fantasy);
    await expectLater(second.commit(), throwsStateError);
    expect(store.style, CharacterSilhouetteStyle.modern);
  });

  test('a pending application locks edits and concurrent saves', () async {
    final draft = store.draft(), other = store.draft();
    final entered = Completer<void>(), release = Completer<void>();
    final saving = draft.commit(
      apply: () async {
        entered.complete();
        await release.future;
      },
    );
    await entered.future;
    expect(
      () => draft.setStyle(CharacterSilhouetteStyle.ancient),
      throwsStateError,
    );
    expect(
      () => draft.set('甲', const ReadAloudCharacterArt()),
      throwsStateError,
    );
    await expectLater(other.commit(), throwsStateError);
    release.complete();
    await saving;
  });

  test('loading drops image paths outside the book image directory', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      store.preferenceKey,
      jsonEncode({
        'version': 1,
        'style': 'modern',
        'roles': {
          '甲': {
            'avatar': p.join(directory.path, 'private.png'),
            'portrait': '../outside.png',
            'gender': 'female',
            'role': 'lead',
          },
        },
      }),
    );
    final reloaded = ReadAloudCharacterArtStore(
      'book/a',
      directory: () async => directory,
    );
    await reloaded.load();
    expect(reloaded['甲'].avatarPath, isNull);
    expect(reloaded['甲'].portraitPath, isNull);
    expect(reloaded['甲'].gender, CharacterArtGender.female);
    expect(reloaded.style, CharacterSilhouetteStyle.modern);
    reloaded.dispose();
  });

  test(
    'invalid or oversized images leave the original draft unchanged',
    () async {
      final draft = store.draft();
      await expectLater(
        draft.setImage('甲', Uint8List.fromList([1, 2, 3]), avatar: true),
        throwsFormatException,
      );
      await expectLater(
        prepareCharacterImage(
          Uint8List(ReadAloudCharacterArtStore.maxImageBytes + 1),
        ),
        throwsFormatException,
      );
      expect(draft['甲'].avatarPath, isNull);
      expect(await directory.list().isEmpty, isTrue);
    },
  );

  test(
    'image normalization retains full dimensions and removes image metadata',
    () async {
      final input = img.Image(width: 2200, height: 22);
      input.textData = {'Comment': 'private image metadata'};
      final bytes = await prepareCharacterImage(
        Uint8List.fromList(img.encodePng(input)),
      );
      final decoded = img.decodePng(bytes)!;
      expect((decoded.width, decoded.height), (2200, 22));
      expect(decoded.textData?['Comment'], isNull);
    },
  );

  test('3K and 4K originals survive album commit and reload', () async {
    final draft = store.draft();
    for (final width in [3072, 4096]) {
      await draft.addPortrait(
        '甲',
        picture(width: width, height: 32),
        title: '$width',
      );
    }
    await draft.commit();
    draft.dispose();
    final reloaded = ReadAloudCharacterArtStore(
      'book/a',
      directory: () async => directory,
    );
    await reloaded.load();
    final widths = <int>[];
    for (final image in reloaded['甲'].portraits) {
      final decoded = img.decodePng(await File(image.path).readAsBytes())!;
      widths.add(decoded.width);
      expect(decoded.height, 32);
    }
    expect(widths, [3072, 4096]);
    reloaded.dispose();
  });

  test(
    'upload references are bounded without replacing the saved original',
    () async {
      final original = picture(width: 4096, height: 128);
      final normalized = img.decodePng(await prepareCharacterImage(original))!;
      final referenceBytes = await prepareCharacterReference(original);
      final reference = img.decodePng(referenceBytes)!;
      expect((normalized.width, normalized.height), (4096, 128));
      expect((reference.width, reference.height), (2048, 64));
      expect(referenceBytes.length, lessThanOrEqualTo(8 * 1024 * 1024));
    },
  );

  test(
    'image normalization bakes camera orientation before clearing metadata',
    () async {
      final input = img.Image(width: 40, height: 80);
      input.exif.imageIfd.orientation = 6;
      final prepared = await prepareCharacterImage(
        Uint8List.fromList(img.encodeJpg(input)),
      );
      final decoded = img.decodePng(prepared)!;
      expect((decoded.width, decoded.height), (80, 40));
      expect(decoded.exif.imageIfd.hasOrientation, isFalse);
    },
  );

  test('portrait crop starts around the head and stays inside the image', () {
    const image = Size(1000, 2000);
    final initial = CharacterAvatarCrop.initial(image);
    expect(initial.zoom, greaterThan(1));
    expect(initial.bounds(image).center.dy, lessThan(image.height / 2));
    final moved = initial.transform(
      image,
      300,
      Offset.zero,
      const Offset(100000, -100000),
      1000,
    );
    expect(moved.zoom, 10);
    final bounds = moved.bounds(image);
    expect(bounds.left, greaterThanOrEqualTo(0));
    expect(bounds.top, greaterThanOrEqualTo(0));
    expect(bounds.right, lessThanOrEqualTo(image.width));
    expect(bounds.bottom, lessThanOrEqualTo(image.height));
    expect(
      moved.transform(image, 300, Offset.zero, Offset.zero, .00001).zoom,
      1,
    );
  });

  test('avatar crop creates a square 512 pixel PNG', () async {
    final bytes = await cropCharacterAvatar(
      picture(),
      CharacterAvatarCrop.initial(const Size(40, 80)),
    );
    final decoded = img.decodePng(bytes)!;
    expect((decoded.width, decoded.height), (512, 512));
  });

  test('automatic silhouette style uses clear cues and handles ambiguity', () {
    expect(
      detectCharacterSilhouetteStyle('皇宫朝堂的江湖'),
      CharacterSilhouetteStyle.ancient,
    );
    expect(
      detectCharacterSilhouetteStyle('手机响起，他走进地铁。'),
      CharacterSilhouetteStyle.modern,
    );
    expect(
      detectCharacterSilhouetteStyle('魔法师催动魔力。'),
      CharacterSilhouetteStyle.fantasy,
    );
    expect(
      detectCharacterSilhouetteStyle('皇宫江湖手机地铁'),
      CharacterSilhouetteStyle.generic,
    );
    expect(
      detectCharacterSilhouetteStyle('普通故事'),
      CharacterSilhouetteStyle.generic,
    );
  });

  test('silhouette categories use NG precedence and explicit ambiguity', () {
    expect(
      detectCharacterSilhouetteStyle(
        '',
        title: '皇宫江湖',
        userCategories: 'Modern / 都市',
        sourceCategories: '玄幻',
      ),
      CharacterSilhouetteStyle.modern,
    );
    expect(
      detectCharacterSilhouetteStyle(
        '',
        title: '皇宫江湖',
        userCategories: '都市、历史',
        sourceCategories: '玄幻',
      ),
      CharacterSilhouetteStyle.generic,
    );
    expect(
      detectCharacterSilhouetteStyle(
        '',
        title: '手机地铁',
        userCategories: '未分类',
        sourceCategories: 'xianxia',
      ),
      CharacterSilhouetteStyle.fantasy,
    );
    expect(
      detectCharacterSilhouetteStyle(
        '',
        title: '皇宫江湖',
        sourceCategories: '都市、玄幻',
      ),
      CharacterSilhouetteStyle.generic,
    );
    expect(
      detectCharacterSilhouetteStyle('手机地铁', title: '普通书名'),
      CharacterSilhouetteStyle.generic,
    );
    expect(
      detectCharacterSilhouetteStyle('', title: '普通书名', intro: '手机响起，他走进地铁。'),
      CharacterSilhouetteStyle.modern,
    );
  });

  test(
    'album separates descriptions and full prompts and preserves cover',
    () async {
      final draft = store.draft();
      await draft.addPortrait(
        '甲',
        picture(),
        title: '日常',
        description: '白衣',
        prompt: '完整提示词${List.filled(5000, '山水').join()}',
      );
      final cover = draft['甲'].portraitPath;
      await draft.addPortrait('甲', picture(), title: '雨夜', description: '青衣');
      expect(draft['甲'].portraitPath, cover);
      final first = draft['甲'].portraits.first;
      draft.updatePortrait(
        '甲',
        first.id,
        title: '日常',
        prompt: first.prompt,
        description: '白色长衫',
      );
      await draft.commit();
      final reloaded = ReadAloudCharacterArtStore(
        'book/a',
        directory: () async => directory,
      );
      await reloaded.load();
      expect(reloaded['甲'].portraitPath, cover);
      expect(reloaded['甲'].portraits.first.description, '白色长衫');
      expect(reloaded['甲'].portraits.first.prompt, first.prompt);
      reloaded.dispose();
    },
  );

  test('album reorders and removes a cover using its next neighbour', () async {
    final draft = store.draft();
    for (final title in ['一', '二', '三']) {
      await draft.addPortrait('甲', picture(), title: title);
    }
    final images = draft['甲'].portraits;
    draft.selectPortrait('甲', images[1].id);
    draft.removePortrait('甲', images[1].id);
    expect(draft['甲'].portraitPath, images[2].path);
    draft.movePortrait('甲', images[2].id, -1);
    expect(draft['甲'].portraits.map((image) => image.title), ['三', '一']);
    expect(draft['甲'].portraitPath, images[2].path);
    await draft.discard();
    draft.dispose();
  });

  test(
    'portrait replacement preserves identity order title and cover after reload',
    () async {
      final original = store.draft();
      for (final title in ['一', '二', '三']) {
        await original.addPortrait(
          '甲',
          picture(),
          title: title,
          description: '旧图造型',
          prompt: '旧图生成提示词',
        );
      }
      final before = original['甲'].portraits;
      original.selectPortrait('甲', before[1].id);
      await original.commit();
      final pending = store.draft();
      await pending.replacePortrait('甲', before[1].id, picture(width: 65));
      final replacement = pending['甲'].portraits[1];
      expect(
        pending['甲'].portraits.map((image) => image.id),
        before.map((image) => image.id),
      );
      expect(pending['甲'].portraits.map((image) => image.title), [
        '一',
        '二',
        '三',
      ]);
      expect(replacement.path, isNot(before[1].path));
      expect(replacement.description, isEmpty);
      expect(replacement.prompt, isEmpty);
      expect(pending['甲'].portraitPath, replacement.path);
      expect(store['甲'].portraitPath, before[1].path);
      expect(await File(before[1].path).exists(), isTrue);
      await pending.commit();
      expect(await File(before[1].path).exists(), isFalse);
      expect(await File(before[0].path).exists(), isTrue);
      expect(await File(before[2].path).exists(), isTrue);
      final reloaded = ReadAloudCharacterArtStore(
        'book/a',
        directory: () async => directory,
      );
      await reloaded.load();
      expect(reloaded['甲'].portraits[1].id, before[1].id);
      expect(reloaded['甲'].portraits[1].title, '二');
      expect(reloaded['甲'].portraitPath, replacement.path);
      expect(
        img.decodePng(await File(replacement.path).readAsBytes())!.width,
        65,
      );
      reloaded.dispose();
      original.dispose();
      pending.dispose();
    },
  );

  test(
    'discarding a portrait replacement preserves the original files',
    () async {
      final original = store.draft();
      await original.addPortrait('甲', picture(), title: '封面');
      await original.addPortrait(
        '甲',
        picture(),
        title: '日常',
        description: '原造型',
      );
      await original.commit();
      final before = store['甲'];
      final old = before.portraits[1];
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(store.preferenceKey);
      final pending = store.draft();
      await pending.replacePortrait('甲', old.id, picture(width: 65));
      final staged = pending['甲'].portraits[1].path;
      expect(pending['甲'].portraitPath, before.portraitPath);
      expect(await File(old.path).exists(), isTrue);
      expect(await File(staged).exists(), isTrue);
      await pending.discard();
      expect(await File(staged).exists(), isFalse);
      expect(await File(old.path).exists(), isTrue);
      expect(store['甲'].portraits[1].description, '原造型');
      expect(prefs.getString(store.preferenceKey), saved);
      original.dispose();
      pending.dispose();
    },
  );

  test(
    'failed replacement application can be retried without losing either image',
    () async {
      final original = store.draft();
      await original.addPortrait('甲', picture(), title: '封面');
      await original.commit();
      final before = store['甲'].portraits.single;
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(store.preferenceKey);
      final pending = store.draft();
      await pending.replacePortrait('甲', before.id, picture(width: 65));
      final staged = pending['甲'].portraitPath!;
      await expectLater(
        pending.commit(apply: () async => throw StateError('engine changed')),
        throwsStateError,
      );
      expect(store['甲'].portraitPath, before.path);
      expect(prefs.getString(store.preferenceKey), saved);
      expect(await File(before.path).exists(), isTrue);
      expect(await File(staged).exists(), isTrue);
      await pending.commit();
      expect(store['甲'].portraits.single.id, before.id);
      expect(store['甲'].portraitPath, staged);
      expect(await File(before.path).exists(), isFalse);
      original.dispose();
      pending.dispose();
    },
  );

  test(
    'cancelled and invalid replacements leave the original album unchanged',
    () async {
      final original = store.draft();
      await original.addPortrait('甲', picture(), title: '日常');
      original.set('甲', original['甲'].copyWith(clearCover: true));
      await original.commit();
      final before = store['甲'].portraits.single;
      final pending = store.draft();
      await expectLater(
        pending.replacePortrait('甲', before.id, Uint8List.fromList([1, 2, 3])),
        throwsFormatException,
      );
      await pending.replacePortrait(
        '甲',
        before.id,
        picture(width: 65),
        shouldKeep: () => false,
      );
      expect(pending['甲'].portraits.single.path, before.path);
      expect(pending['甲'].portraitPath, isNull);
      expect(directory.listSync(recursive: true).whereType<File>().length, 1);
      var checks = 0;
      await pending.replacePortrait(
        '甲',
        before.id,
        picture(width: 65),
        shouldKeep: () => ++checks == 1,
      );
      expect(checks, 2);
      expect(pending['甲'].portraits.single.path, before.path);
      expect(directory.listSync(recursive: true).whereType<File>().length, 1);
      await pending.replacePortrait('甲', before.id, picture(width: 65));
      expect(pending['甲'].portraitPath, isNull);
      await pending.discard();
      expect(await File(before.path).exists(), isTrue);
      original.dispose();
      pending.dispose();
    },
  );

  test('clearing a cover retains the album after reloading', () async {
    final draft = store.draft();
    await draft.addPortrait('甲', picture(), title: '一');
    draft.set('甲', draft['甲'].copyWith(clearCover: true));
    await draft.addPortrait('甲', picture(), title: '二');
    expect(draft['甲'].portraitPath, isNull);
    await draft.commit();
    final reloaded = ReadAloudCharacterArtStore(
      'book/a',
      directory: () async => directory,
    );
    await reloaded.load();
    expect(reloaded['甲'].portraitPath, isNull);
    expect(reloaded['甲'].portraits.length, 2);
    reloaded.dispose();
  });

  test(
    'portrait album keeps titles prompts and cover after reloading',
    () async {
      final draft = store.draft();
      await draft.addPortrait('甲', picture(), title: '日常', prompt: '青衣，山水背景');
      await draft.addPortrait(
        '甲',
        picture(width: 60),
        title: '战斗',
        prompt: '持剑，夜色',
      );
      final first = draft['甲'].portraits.first;
      draft.selectPortrait('甲', first.id);
      draft.updatePortrait('甲', first.id, title: '青衣日常', prompt: '淡青长衫，山水背景');
      draft.set('甲', draft['甲'].copyWith(imagePrompt: '人物统一外貌'));
      await draft.commit();
      final reloaded = ReadAloudCharacterArtStore(
        'book/a',
        directory: () async => directory,
      );
      await reloaded.load();
      expect(reloaded['甲'].portraits.length, 2);
      expect(reloaded['甲'].portraitPath, first.path);
      expect(reloaded['甲'].portraits.first.title, '青衣日常');
      expect(reloaded['甲'].portraits.first.prompt, '淡青长衫，山水背景');
      expect(reloaded['甲'].imagePrompt, '人物统一外貌');
      reloaded.dispose();
    },
  );

  test(
    'album removal selects remaining cover and deletes only after commit',
    () async {
      final draft = store.draft();
      await draft.addPortrait('甲', picture(), title: '一');
      await draft.addPortrait('甲', picture(), title: '二');
      await draft.commit();
      final first = store['甲'].portraits.first,
          last = store['甲'].portraits.last;
      final pending = store.draft();
      pending.removePortrait('甲', last.id);
      expect(pending['甲'].portraitPath, first.path);
      expect(await File(last.path).exists(), isTrue);
      await pending.commit();
      expect(await File(last.path).exists(), isFalse);
      expect(await File(first.path).exists(), isTrue);
      final empty = store.draft();
      empty.removePortrait('甲', first.id);
      await empty.commit();
      expect(store['甲'].portraitPath, isNull);
      expect(store['甲'].portraits, isEmpty);
    },
  );

  test(
    'alias merge preserves destination avatar and both portrait albums',
    () async {
      final draft = store.draft();
      await draft.setImage('林雨', picture(), avatar: true);
      await draft.addPortrait('林雨', picture(), title: '本名立绘');
      await draft.setImage('小雨', picture(), avatar: true);
      await draft.addPortrait('小雨', picture(), title: '别名立绘');
      final avatar = draft['林雨'].avatarPath, cover = draft['林雨'].portraitPath;
      draft.mergeAliases('林雨', ['小雨']);
      expect(draft['林雨'].avatarPath, avatar);
      expect(draft['林雨'].portraitPath, cover);
      expect(draft['林雨'].portraits.map((image) => image.title), [
        '本名立绘',
        '别名立绘',
      ]);
      expect(draft['小雨'].portraits, isEmpty);
      await draft.commit();
      expect(store['林雨'].portraits.length, 2);
      for (final image in store['林雨'].portraits) {
        expect(await File(image.path).exists(), isTrue);
      }
    },
  );

  test(
    'cancelled generated images never enter the album or filesystem',
    () async {
      final draft = store.draft();
      await draft.addPortrait('甲', picture(), shouldKeep: () => false);
      expect(draft['甲'].portraits, isEmpty);
      expect(await directory.list().isEmpty, isTrue);
    },
  );
  test('failed application preserves malformed preference types', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(store.preferenceKey, 42);
    final pending = store.draft();
    pending.setStyle(CharacterSilhouetteStyle.fantasy);
    await expectLater(
      pending.commit(apply: () async => throw StateError('engine changed')),
      throwsStateError,
    );
    expect(prefs.get(store.preferenceKey), 42);
    expect(store.style, CharacterSilhouetteStyle.auto);
  });
}
