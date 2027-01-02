import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'music_crypto.dart';

/// Protocol port of NeteaseCloudMusicApiEnhanced 4.41.1 weapi/eapi.
class NeteaseCrypto {
  NeteaseCrypto({Random? random, this.fixedSecret})
    : _random = random ?? Random.secure();
  final Random _random;
  final String? fixedSecret;
  static final _iv = utf8.encode('0102030405060708');
  static final _presetKey = utf8.encode('0CoJUm6Qyw8W8jud');
  static final _eapiKey = utf8.encode('e82ckenh8dichen8');
  static const _publicKey =
      'MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDgtQn2JZ34ZC28NWYpAUd98iZ37BUrX/aKzmFbt7clFSs6sXqHauqKWqdtLkF2KexO40H1YTX8z2lSgBBOAxLsvaklV8k4cBFK9snQXE9/DDaFt6Rr7iVZMldczhC0JNgTz+SHXT6CBHuX3e9SdB1Ua44oncaTWz7OBGLbCiK45wIDAQAB';
  static const _base62 =
      'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
  late final MusicRsaKey _rsaKey = parseRsaPublicKey(_publicKey);

  Map<String, String> weapi(Object data, {String? secret}) {
    final key = secret ?? fixedSecret ?? _secret();
    if (key.length != 16) {
      throw ArgumentError('weapi secret must be 16 bytes');
    }
    final json = utf8.encode(data is String ? data : jsonEncode(data));
    final first = base64Encode(
      MusicCrypto.aesCbcEncrypt(json, _presetKey, _iv),
    );
    final second = base64Encode(
      MusicCrypto.aesCbcEncrypt(utf8.encode(first), utf8.encode(key), _iv),
    );
    var reversed = BigInt.zero;
    for (final byte in utf8.encode(key).reversed) {
      reversed = (reversed << 8) | BigInt.from(byte);
    }
    final rsa = MusicCrypto.modPow(
      reversed,
      _rsaKey.exponent,
      _rsaKey.modulus,
    ).toRadixString(16).padLeft(256, '0');
    return {'params': second, 'encSecKey': rsa};
  }

  Map<String, String> eapi(String path, Object data) {
    final json = data is String ? data : jsonEncode(data);
    final digest = md5
        .convert(utf8.encode('nobody${path}use${json}md5forencrypt'))
        .toString();
    final text = '$path-36cd479b6b5-$json-36cd479b6b5-$digest';
    final encrypted = MusicCrypto.aesEcbEncrypt(utf8.encode(text), _eapiKey);
    return {'params': MusicCrypto.hex(encrypted, uppercase: true)};
  }

  Map<String, dynamic> decodeResponse(List<int> body) {
    final decrypted = MusicCrypto.aesEcbDecrypt(body, _eapiKey);
    final plain =
        decrypted.length >= 2 && decrypted[0] == 0x1f && decrypted[1] == 0x8b
        ? gzip.decode(decrypted)
        : decrypted;
    final value = jsonDecode(utf8.decode(plain));
    if (value is! Map) throw const FormatException('响应格式异常');
    return value.cast<String, dynamic>();
  }

  Uint8List bytes(int size) {
    final output = Uint8List(size);
    for (var index = 0; index < size; index++) {
      output[index] = _random.nextInt(256);
    }
    return output;
  }

  String _secret() {
    final buffer = StringBuffer();
    for (var index = 0; index < 16; index++) {
      buffer.write(_base62[_random.nextInt(_base62.length)]);
    }
    return buffer.toString();
  }
}
