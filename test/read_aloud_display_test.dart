import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/read_aloud_display.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _ControlledPreferences extends InMemorySharedPreferencesStore {
  _ControlledPreferences() : super.empty();
  bool reject = false, throwWrite = false;
  int writes = 0;
  Completer<bool>? nextWrite;
  Completer<void>? started;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    writes++;
    final gate = nextWrite;
    nextWrite = null;
    started?.complete();
    started = null;
    if (gate != null && !await gate.future) return false;
    if (throwWrite) throw StateError('fixture storage error');
    return reject ? false : super.setValue(valueType, key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  ReadAloudDisplay display() {
    final value = ReadAloudDisplay();
    addTearDown(value.dispose);
    return value;
  }

  test(
    'legacy settings migrate together without losing independent values',
    () async {
      SharedPreferences.setMockInitialValues({
        'read_aloud_display_v1_liquid': false,
        'read_aloud_display_v1_reveal': true,
        'read_aloud_display_v1_avatar': 900,
        'read_aloud_display_v1_font': 20,
        'read_aloud_display_v1_transparency': -20,
      });
      final value = display();
      await value.load();
      expect(value.liquid, isFalse);
      expect(value[ReadAloudOption.reveal], isTrue);
      expect(value.scale(DialogueScale.avatar), DialogueScale.avatar.max);
      expect(value.scale(DialogueScale.font), 20);
      expect(value.scale(DialogueScale.transparency), 0);
      await value.set(ReadAloudOption.autoHide, true);
      final prefs = await SharedPreferences.getInstance();
      expect(
        jsonDecode(prefs.getString(ReadAloudDisplay.storageKey)!),
        isA<Map>(),
      );
      await prefs.setBool('read_aloud_display_v1_liquid', true);
      final fresh = display();
      await fresh.load();
      expect(fresh.liquid, isFalse);
      expect(fresh[ReadAloudOption.autoHide], isTrue);
      expect(fresh[ReadAloudOption.reveal], isTrue);
      expect(fresh.scale(DialogueScale.font), 20);
    },
  );

  test('a rejected option never leaks through the preferences cache', () async {
    final platform = _ControlledPreferences()..reject = true;
    SharedPreferencesStorePlatform.instance = platform;
    final value = display();
    await expectLater(
      value.set(ReadAloudOption.autoHide, true),
      throwsStateError,
    );
    expect(value[ReadAloudOption.autoHide], isFalse);
    final fresh = display();
    await fresh.load();
    expect(fresh[ReadAloudOption.autoHide], isFalse);
    platform.reject = false;
    await value.set(ReadAloudOption.autoHide, true);
    final retried = display();
    await retried.load();
    expect(retried[ReadAloudOption.autoHide], isTrue);
  });

  test(
    'storage exceptions preserve the prior option and permit retry',
    () async {
      final platform = _ControlledPreferences();
      SharedPreferencesStorePlatform.instance = platform;
      final value = display();
      await value.set(ReadAloudOption.liquid, false);
      platform.throwWrite = true;
      await expectLater(
        value.set(ReadAloudOption.liquid, true),
        throwsStateError,
      );
      expect(value.liquid, isFalse);
      final fresh = display();
      await fresh.load();
      expect(fresh.liquid, isFalse);
      platform.throwWrite = false;
      await value.set(ReadAloudOption.liquid, true);
      expect(value.liquid, isTrue);
    },
  );

  test('a failed slider save restores its last durable value', () async {
    final platform = _ControlledPreferences();
    SharedPreferencesStorePlatform.instance = platform;
    final value = display();
    value.preview(DialogueScale.font, 19);
    await value.saveScale(DialogueScale.font);
    platform.reject = true;
    value.preview(DialogueScale.font, 23);
    await expectLater(value.saveScale(DialogueScale.font), throwsStateError);
    expect(value.scale(DialogueScale.font), 19);
    final fresh = display();
    await fresh.load();
    expect(fresh.scale(DialogueScale.font), 19);
  });

  test(
    'an older failed save preserves a newer slider preview and write',
    () async {
      final platform = _ControlledPreferences();
      SharedPreferencesStorePlatform.instance = platform;
      final value = display();
      await value.load();
      final gate = platform.nextWrite = Completer<bool>();
      final started = platform.started = Completer<void>();
      value.preview(DialogueScale.font, 20);
      final first = expectLater(
        value.saveScale(DialogueScale.font),
        throwsStateError,
      );
      await started.future;
      value.preview(DialogueScale.font, 22);
      final second = value.saveScale(DialogueScale.font);
      gate.complete(false);
      await first;
      await second;
      expect(value.scale(DialogueScale.font), 22);
      final fresh = display();
      await fresh.load();
      expect(fresh.scale(DialogueScale.font), 22);
    },
  );

  test(
    'a rejected dialogue reset leaves every durable setting intact',
    () async {
      final platform = _ControlledPreferences();
      SharedPreferencesStorePlatform.instance = platform;
      final value = display();
      await value.set(ReadAloudOption.separateSides, false);
      await value.set(ReadAloudOption.reveal, true);
      value.preview(DialogueScale.avatar, 50);
      await value.saveScale(DialogueScale.avatar);
      value.preview(DialogueScale.font, 21);
      await value.saveScale(DialogueScale.font);
      final before = platform.writes;
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(ReadAloudDisplay.storageKey);
      platform.reject = true;
      await expectLater(value.resetDialogue(), throwsStateError);
      expect(platform.writes, before + 1);
      expect(value[ReadAloudOption.separateSides], isFalse);
      expect(value[ReadAloudOption.reveal], isTrue);
      expect(value.scale(DialogueScale.avatar), 50);
      expect(value.scale(DialogueScale.font), 21);
      expect(prefs.getString(ReadAloudDisplay.storageKey), saved);
      final fresh = display();
      await fresh.load();
      expect(fresh[ReadAloudOption.separateSides], isFalse);
      expect(fresh[ReadAloudOption.reveal], isTrue);
      expect(fresh.scale(DialogueScale.avatar), 50);
      expect(fresh.scale(DialogueScale.font), 21);
    },
  );

  test(
    'reset writes once and preserves unrelated presentation options',
    () async {
      final platform = _ControlledPreferences();
      SharedPreferencesStorePlatform.instance = platform;
      final value = display();
      await value.set(ReadAloudOption.liquid, false);
      await value.set(ReadAloudOption.reveal, true);
      value.preview(DialogueScale.font, 23);
      await value.saveScale(DialogueScale.font);
      final before = platform.writes;
      await value.resetDialogue();
      expect(platform.writes, before + 1);
      final fresh = display();
      await fresh.load();
      expect(fresh.liquid, isFalse);
      expect(fresh[ReadAloudOption.reveal], isFalse);
      for (final key in DialogueScale.values) {
        expect(fresh.scale(key), key.initial);
      }
    },
  );

  test(
    'a successful older save does not overwrite a later live preview',
    () async {
      final platform = _ControlledPreferences();
      SharedPreferencesStorePlatform.instance = platform;
      final value = display();
      await value.load();
      final gate = platform.nextWrite = Completer<bool>();
      final started = platform.started = Completer<void>();
      value.preview(DialogueScale.font, 19);
      final saving = value.saveScale(DialogueScale.font);
      await started.future;
      value.preview(DialogueScale.font, 23);
      gate.complete(true);
      await saving;
      expect(value.scale(DialogueScale.font), 23);
      final fresh = display();
      await fresh.load();
      expect(fresh.scale(DialogueScale.font), 19);
      await value.saveScale(DialogueScale.font);
      final finalRead = display();
      await finalRead.load();
      expect(finalRead.scale(DialogueScale.font), 23);
    },
  );

  test(
    'loaded players merge independent changes and stay synchronized',
    () async {
      final first = display(), second = display();
      await Future.wait([first.load(), second.load()]);
      await first.set(ReadAloudOption.liquid, false);
      expect(second.liquid, isFalse);
      await second.set(ReadAloudOption.autoHide, true);
      expect(first[ReadAloudOption.autoHide], isTrue);
      first.preview(DialogueScale.font, 21);
      second.preview(DialogueScale.avatar, 48);
      await Future.wait([
        first.saveScale(DialogueScale.font),
        second.saveScale(DialogueScale.avatar),
      ]);
      final fresh = display();
      await fresh.load();
      expect(fresh.liquid, isFalse);
      expect(fresh[ReadAloudOption.autoHide], isTrue);
      expect(fresh.scale(DialogueScale.font), 21);
      expect(fresh.scale(DialogueScale.avatar), 48);
      expect(first.scale(DialogueScale.avatar), 48);
      expect(second.scale(DialogueScale.font), 21);
    },
  );

  test('players serialize storage and retain a later local preview', () async {
    final platform = _ControlledPreferences();
    SharedPreferencesStorePlatform.instance = platform;
    final first = display(), second = display();
    await Future.wait([first.load(), second.load()]);
    final gate = platform.nextWrite = Completer<bool>();
    final started = platform.started = Completer<void>();
    first.preview(DialogueScale.font, 19);
    final saving = first.saveScale(DialogueScale.font);
    await started.future;
    second.preview(DialogueScale.font, 23);
    final queued = second.set(ReadAloudOption.liquid, false);
    await Future<void>.delayed(Duration.zero);
    expect(platform.writes, 1);
    gate.complete(true);
    await Future.wait([saving, queued]);
    expect(second.scale(DialogueScale.font), 23);
    await second.saveScale(DialogueScale.font);
    final fresh = display();
    await fresh.load();
    expect(fresh.scale(DialogueScale.font), 23);
    expect(fresh.liquid, isFalse);
  });

  test(
    'new players wait for a pending rejected value to be reloaded',
    () async {
      final platform = _ControlledPreferences();
      SharedPreferencesStorePlatform.instance = platform;
      final first = display();
      await first.load();
      final gate = platform.nextWrite = Completer<bool>();
      final started = platform.started = Completer<void>();
      final rejected = expectLater(
        first.set(ReadAloudOption.liquid, false),
        throwsStateError,
      );
      await started.future;
      final second = display();
      var loaded = false;
      final loading = second.load().then((_) => loaded = true);
      await Future<void>.delayed(Duration.zero);
      expect(loaded, isFalse);
      gate.complete(false);
      await rejected;
      await loading;
      expect(second.liquid, isTrue);
    },
  );

  test(
    'a later preview equal to the prior durable value stays visible',
    () async {
      final platform = _ControlledPreferences();
      SharedPreferencesStorePlatform.instance = platform;
      final value = display();
      await value.load();
      final gate = platform.nextWrite = Completer<bool>();
      final started = platform.started = Completer<void>();
      value.preview(DialogueScale.font, 21);
      final saving = value.saveScale(DialogueScale.font);
      await started.future;
      value.preview(DialogueScale.font, DialogueScale.font.initial);
      gate.complete(true);
      await saving;
      expect(value.scale(DialogueScale.font), DialogueScale.font.initial);
      final fresh = display();
      await fresh.load();
      expect(fresh.scale(DialogueScale.font), 21);
      await value.saveScale(DialogueScale.font);
      expect(fresh.scale(DialogueScale.font), DialogueScale.font.initial);
    },
  );
}
