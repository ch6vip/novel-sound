import 'dart:convert';

import '../native_secure_key_storage.dart';
import '../secure_key_storage.dart';
import 'music_models.dart';

/// Account material stays in the OS-protected key store and never enters the
/// book-source cookies or shared preferences.
class MusicCredentialStore {
  MusicCredentialStore([SecureKeyStorage? storage])
    : _storage = storage ?? defaultSecureKeyStorage();
  static final instance = MusicCredentialStore();
  final SecureKeyStorage _storage;

  String _key(MusicPlatform platform) => 'read_aloud_music_${platform.name}_v1';

  Future<Map<String, dynamic>?> read(MusicPlatform platform) async {
    try {
      final raw = await _storage.read(_key(platform));
      if (raw == null) return null;
      final value = jsonDecode(raw);
      if (value is! Map) throw const FormatException('音乐账号数据异常');
      return value.cast<String, dynamic>();
    } catch (_) {
      // A damaged entry or reset key store requires a fresh login.
      try {
        await _storage.delete(_key(platform));
      } catch (_) {}
      return null;
    }
  }

  Future<void> write(MusicPlatform platform, Map<String, dynamic> data) =>
      _storage.write(_key(platform), jsonEncode(data));

  Future<void> writeEncoded(MusicPlatform platform, String encoded) =>
      _storage.write(_key(platform), encoded);

  Future<void> clear(MusicPlatform platform) => _storage.delete(_key(platform));
}
