import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/read_aloud_board_recovery.dart';
import 'package:fqapp/services/secure_key_storage.dart';

class _Device extends InMemorySecureKeyStorage {
  bool fail = false;
  String? corrupt;
  @override
  Future<String?> read(String key) async => corrupt ?? await super.read(key);
  @override
  Future<void> write(String key, String value) async {
    if (fail) throw StateError('storage unavailable');
    await super.write(key, value);
  }
}

void main() {
  late DateTime now;
  late _Device storage;
  late ReadAloudBoardRecovery recovery;
  Future<void> enable(String owner) => recovery.enable(
    owner,
    'scope',
    {
      'c': ['signature', 1],
    },
    bookId: 'book',
    providerId: 'provider',
  );
  Future<bool> reserve() => recovery.reserve('a', 'scope', 'c', 2);
  setUp(() async {
    now = DateTime.utc(2026);
    storage = _Device();
    recovery = ReadAloudBoardRecovery(storage: storage, now: () => now);
    await enable('a');
  });
  for (final shift in [
    const Duration(hours: 24),
    const Duration(milliseconds: -1),
  ]) {
    test('elapsed $shift invalidates and removes the grant', () async {
      now = now.add(shift);
      await expectLater(reserve(), throwsStateError);
      now = DateTime.utc(2026);
      expect(await recovery.read('a', 'scope'), isNull);
    });
  }
  test(
    'a late cancellation or reservation cannot overwrite another owner',
    () async {
      await enable('b');
      await recovery.forget('a');
      await expectLater(reserve(), throwsStateError);
      expect(await recovery.read('b', 'scope'), isNotNull);
      expect(await recovery.read('b', 'changed'), isNull);
      expect(await recovery.read('b', 'scope'), isNull);
    },
  );
  test('concurrent reservations share the persisted cap', () async {
    await expectLater(
      recovery.reserve('a', 'scope', 'other', 2),
      throwsStateError,
    );
    await expectLater(recovery.reserve('a', 'scope', 'c', 4), throwsStateError);
    expect(await Future.wait([reserve(), reserve(), reserve()]), [
      true,
      true,
      false,
    ]);
    final reopened = ReadAloudBoardRecovery(storage: storage, now: () => now);
    expect(await reopened.reserve('a', 'scope', 'c', 2), isFalse);
  });
  test(
    'a failed write denies dispatch without poisoning subsequent operations',
    () async {
      storage.fail = true;
      await expectLater(reserve(), throwsStateError);
      storage.fail = false;
      expect(await reserve(), isTrue);
      await recovery.revokeAll();
      await expectLater(reserve(), throwsStateError);
    },
  );
  for (final data in ['{', '{"spent":{"c":-1}}', '[]']) {
    test('unreadable grant is discarded ($data)', () async {
      storage.corrupt = data;
      expect(await recovery.read('a', 'scope'), isNull);
      storage.corrupt = null;
      expect(await recovery.read('a', 'scope'), isNull);
    });
  }
}
