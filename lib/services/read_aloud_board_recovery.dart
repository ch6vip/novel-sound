import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'native_secure_key_storage.dart';
import 'secure_key_storage.dart';

/// A single opt-in, device-only recovery record. It holds fingerprints and
/// counters, never a provider key, URL, book text or a casting grant.
class ReadAloudBoardRecovery {
  ReadAloudBoardRecovery({SecureKeyStorage? storage, DateTime Function()? now})
    : _storage = storage ?? NativeSecureKeyStorage(),
      _now = now ?? DateTime.now;

  static const _key = 'fqapp_narration_resume_v1';
  static const lifetime = Duration(hours: 24);
  static Future<void> _tail = Future.value();
  final SecureKeyStorage _storage;
  final DateTime Function() _now;

  static String fingerprint(Object value) =>
      sha256.convert(utf8.encode(jsonEncode(value))).toString();

  // Serialize cancellation, reservation and replacement across player objects.
  Future<T> _queue<T>(Future<T> Function() run) {
    final next = _tail.then((_) => run());
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<Map<String, dynamic>?> _load() async {
    final data = await _storage.read(_key);
    if (data == null) return null;
    Object? record;
    try {
      record = jsonDecode(data);
    } on FormatException {
      await _storage.delete(_key);
      return null;
    }
    if (record is! Map<String, dynamic> ||
        record['owner'] is! String ||
        record['scope'] is! String ||
        record['book'] is! String ||
        record['provider'] is! String ||
        record['created'] is! int ||
        record['chapters'] is! Map ||
        record['spent'] is! Map ||
        !(record['chapters'] as Map).values.every(
          (row) =>
              row is List &&
              row.length == 2 &&
              row[0] is String &&
              row[1] is int &&
              (row[1] as int) > 0,
        ) ||
        !(record['spent'] as Map).values.every((n) => n is int && n >= 0)) {
      await _storage.delete(_key);
      return null;
    }
    final elapsed = _now().millisecondsSinceEpoch - (record['created'] as int);
    if (elapsed < 0 || elapsed >= lifetime.inMilliseconds) {
      await _storage.delete(_key);
      return null;
    }
    return record;
  }

  Future<void> enable(
    String owner,
    String scope,
    Map<String, Object> chapters, {
    required String bookId,
    required String providerId,
    String? credentialRef,
  }) => _queue(
    () => _storage.write(
      _key,
      jsonEncode({
        'owner': owner,
        'scope': scope,
        'book': fingerprint(bookId),
        'provider': fingerprint(providerId),
        if (credentialRef != null) 'credential': fingerprint(credentialRef),
        'created': _now().millisecondsSinceEpoch,
        'chapters': chapters,
        'spent': <String, int>{},
      }),
    ),
  );

  Future<Map<String, dynamic>?> read(String owner, String scope) =>
      _queue(() async {
        final data = await _load();
        if (data == null || data['owner'] != owner) return null;
        if (data['scope'] != scope) {
          await _storage.delete(_key);
          return null;
        }
        return data;
      });

  /// Reserve before dispatch. A crash can waste one allowance, never grant
  /// an extra paid request. A stale worker cannot replace a newer session.
  Future<bool> reserve(String owner, String scope, String chapter, int limit) =>
      _queue(() async {
        final data = await _load();
        if (data == null || data['owner'] != owner || data['scope'] != scope) {
          throw StateError('分镜恢复授权已失效');
        }
        final grant = (data['chapters'] as Map)[chapter] as List?;
        if (grant == null || limit <= 0 || limit > 2 * (grant[1] as int)) {
          throw StateError('分镜请求超出授权范围');
        }
        final spent = data['spent'] as Map;
        final current = spent[chapter] as int? ?? 0;
        if (current >= limit) return false;
        spent[chapter] = current + 1;
        await _storage.write(_key, jsonEncode(data));
        return true;
      });

  Future<void> forget(String owner) => _queue(() async {
    final data = await _load();
    if (data?['owner'] == owner) await _storage.delete(_key);
  });

  Future<void> revokeAll({
    String? bookId,
    String? providerId,
    String? credentialRef,
  }) => _queue(() async {
    if (_storage is NativeSecureKeyStorage &&
        defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    try {
      final data = await _load();
      if (data == null ||
          (bookId != null && data['book'] != fingerprint(bookId)) ||
          (credentialRef != null &&
              data['credential'] != fingerprint(credentialRef)) ||
          (providerId != null && data['provider'] != fingerprint(providerId))) {
        return;
      }
      await _storage.delete(_key);
    } on MissingPluginException {
      // A host without the native plugin cannot have granted recovery.
      if (kReleaseMode) rethrow;
    }
  });
}
