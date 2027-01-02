import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;

import 'music_crypto.dart';

/// Ported from QQMusicApi 0.8.2 (GPL-3.0) algorithms/sign.py and
/// utils/qimei.py request algorithms.
class QqRequestCodec {
  QqRequestCodec([Random? random]) : _random = random ?? Random.secure();
  final Random _random;
  static const _part1 = [23, 14, 6, 36, 16, 7, 19];
  static const _part2 = [16, 1, 32, 12, 19, 27, 8, 5];
  static const _scramble = [
    89,
    39,
    179,
    150,
    218,
    82,
    58,
    252,
    177,
    52,
    186,
    123,
    120,
    64,
    242,
    133,
    143,
    161,
    121,
    179,
  ];
  static const _publicKey =
      'MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDEIxgwoutfwoJxcGQeedgP7FG9qaIuS0qzfR8gWkrkTZKM2iWHn2ajQpBRZjMSoSf6+KJGvar2ORhBfpDXyVtZCKpqLQ+FLkpncClKVIrBwv6PHyUvuCb0rIarmgDnzkfQAqVufEtR64iazGDKatvJ9y6B9NMbHddGSAUmRTCrHQIDAQAB';
  late final MusicRsaKey _rsaKey = parseRsaPublicKey(_publicKey);

  String sign(String payload) {
    final digest = crypto.sha1.convert(utf8.encode(payload)).bytes;
    final hexString = MusicCrypto.hex(digest, uppercase: true);
    final mixed = [
      for (var index = 0; index < 20; index++) digest[index] ^ _scramble[index],
    ];
    final middle = base64Encode(mixed).replaceAll(RegExp(r'[/+=\\]'), '');
    final first = _part1.map((index) => hexString[index]).join();
    final last = _part2.map((index) => hexString[index]).join();
    return 'zzc$first$middle$last'.toLowerCase();
  }

  int hash33(String value, [int seed = 0]) {
    var result = seed;
    for (final code in value.codeUnits) {
      result = (result * 33 + code) & 0x7fffffff;
    }
    return result;
  }

  String md5(
    String a, [
    String b = '',
    String c = '',
    String d = '',
    String e = '',
    String f = '',
  ]) {
    final buffer = StringBuffer()
      ..write(a)
      ..write(b)
      ..write(c)
      ..write(d)
      ..write(e)
      ..write(f);
    return md5Digest(utf8.encode(buffer.toString()));
  }

  String md5Digest(List<int> bytes) => crypto.md5.convert(bytes).toString();

  String randomHex(int size) {
    final bytes = randomBytes((size + 1) ~/ 2);
    return MusicCrypto.hex(bytes).substring(0, size);
  }

  List<int> randomBytes(int size) {
    final bytes = List<int>.generate(size, (_) => _random.nextInt(256));
    return bytes;
  }

  int randomInt(int bound) => _random.nextInt(bound);

  String aesBase64(String key, String value, [String? iv]) {
    final encrypted = MusicCrypto.aesCbcEncrypt(
      utf8.encode(value),
      utf8.encode(key),
      utf8.encode(iv ?? key),
    );
    return base64Encode(encrypted);
  }

  String rsaBase64(String value) =>
      rsaPkcs1EncryptBase64(value, _rsaKey, random: _random);
}
