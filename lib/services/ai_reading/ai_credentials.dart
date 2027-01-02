import 'package:flutter/foundation.dart';

import '../native_secure_key_storage.dart';
import '../read_aloud_board_recovery.dart';
import '../secure_key_provider.dart';

/// API keys live only in platform secure storage. The settings box stores a
/// random `credentialRef`; backups and logs never contain this value.
class AiCredentialStore extends ChangeNotifier {
  AiCredentialStore({SecureKeyStorage? storage})
    : _storage = storage ?? defaultSecureKeyStorage();

  static final instance = AiCredentialStore();
  static const _prefix = 'fqapp_ai_credential_';

  final SecureKeyStorage _storage;
  final _revisions = <String, int>{};
  int revision(String? ref) => _revisions[ref] ?? 0;

  String _key(String ref) => '$_prefix$ref';

  Future<String?> read(String? ref) async {
    if (ref == null || ref.isEmpty) return null;
    try {
      final value = await _storage.read(_key(ref));
      return value == null || value.trim().isEmpty ? null : value;
    } catch (_) {
      return null;
    }
  }

  // Editing a provider can replace its key without changing the reference.
  // Retire the previous approval before a new account could be charged.
  Future<void> _changing(String ref) async {
    if (identical(this, instance)) {
      await ReadAloudBoardRecovery().revokeAll(credentialRef: ref);
    }
    _revisions[ref] = revision(ref) + 1;
    notifyListeners();
  }

  Future<void> write(String ref, String key) async {
    await _changing(ref);
    await _storage.write(_key(ref), key.trim());
  }

  Future<void> delete(String ref) async {
    await _changing(ref);
    await _storage.delete(_key(ref));
  }

  Future<bool> has(String? ref) async => await read(ref) != null;
}
