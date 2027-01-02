import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/music/music_crypto.dart';
import 'package:fqapp/services/music/netease_crypto.dart';
import 'package:fqapp/services/music/qq_request_codec.dart';

List<int> _hex(String value) => [
  for (var index = 0; index < value.length; index += 2)
    int.parse(value.substring(index, index + 2), radix: 16),
];

void main() {
  test('AES CBC/ECB PKCS7 round-trips UTF-8 and block-aligned data', () {
    final key = utf8.encode('0123456789abcdef');
    final iv = utf8.encode('0102030405060708');
    for (final text in ['', 'hello', '中文测试', 'x' * 16, 'y' * 31]) {
      final data = utf8.encode(text);
      final cbc = MusicCrypto.aesCbcEncrypt(data, key, iv);
      expect(utf8.decode(MusicCrypto.aesCbcDecrypt(cbc, key, iv)), text);
      final ecb = MusicCrypto.aesEcbEncrypt(data, key);
      expect(utf8.decode(MusicCrypto.aesEcbDecrypt(ecb, key)), text);
    }
  });

  test('NetEase weapi encrypts payload and produces a 256-hex RSA block', () {
    final netease = NeteaseCrypto();
    const secret = 'abcdefghijklmnop';
    const data = {'a': 1, '中文': '值'};
    final fields = netease.weapi(data, secret: secret);
    expect(fields['encSecKey'], matches(RegExp(r'^[0-9a-f]{256}$')));
    final second = base64Decode(fields['params']!);
    final first = utf8.decode(
      MusicCrypto.aesCbcDecrypt(
        second,
        utf8.encode(secret),
        utf8.encode('0102030405060708'),
      ),
    );
    final decoded = utf8.decode(
      MusicCrypto.aesCbcDecrypt(
        base64Decode(first),
        utf8.encode('0CoJUm6Qyw8W8jud'),
        utf8.encode('0102030405060708'),
      ),
    );
    expect(jsonDecode(decoded), data);
  });

  test('NetEase eapi binds path, payload and digest', () {
    final netease = NeteaseCrypto();
    const path = '/api/song/enhance/player/url';
    const data = {'ids': '[111]', 'br': 128000};
    final params = netease.eapi(path, data)['params']!;
    expect(params, params.toUpperCase());
    final plain = MusicCrypto.aesEcbDecrypt(
      _hex(params.toLowerCase()),
      utf8.encode('e82ckenh8dichen8'),
    );
    final text = utf8.decode(plain);
    final parts = text.split('-36cd479b6b5-');
    expect(parts, hasLength(3));
    expect(parts[0], path);
    expect(jsonDecode(parts[1]), data);
    final digest = crypto.md5
        .convert(utf8.encode('nobody${path}use${parts[1]}md5forencrypt'))
        .toString();
    expect(parts[2], digest);
  });

  test('NetEase eapi response decodes plain and gzip json', () {
    final netease = NeteaseCrypto();
    final key = utf8.encode('e82ckenh8dichen8');
    final body = utf8.encode(
      jsonEncode({
        'code': 200,
        'data': [1, 2, 3],
      }),
    );
    expect(netease.decodeResponse(MusicCrypto.aesEcbEncrypt(body, key)), {
      'code': 200,
      'data': [1, 2, 3],
    });
    final gzipBody = Uint8List.fromList(gzip.encode(body));
    expect(netease.decodeResponse(MusicCrypto.aesEcbEncrypt(gzipBody, key)), {
      'code': 200,
      'data': [1, 2, 3],
    });
  });

  test('QQ request codec hash33 sign AES and RSA outputs', () {
    final codec = QqRequestCodec();
    expect(codec.hash33('abc'), 108966);
    var expected = 5381;
    for (final code in 'abc'.codeUnits) {
      expected = (expected * 33 + code) & 0x7fffffff;
    }
    expect(codec.hash33('abc', 5381), expected);
    final signed = codec.sign('payload');
    expect(signed, startsWith('zzc'));
    expect(
      RegExp(r'^zzc[0-9a-f]{7}[A-Za-z0-9]+[0-9a-f]{8}$').hasMatch(signed),
      isTrue,
    );
    final rsa = base64Decode(codec.rsaBase64('hello'));
    expect(rsa, hasLength(128));
    final key = '0123456789abcdef';
    final encrypted = base64Decode(codec.aesBase64(key, 'hello'));
    expect(
      utf8.decode(
        MusicCrypto.aesCbcDecrypt(
          encrypted,
          utf8.encode(key),
          utf8.encode(key),
        ),
      ),
      'hello',
    );
    expect(
      codec.md5('a', 'b'),
      crypto.md5.convert(utf8.encode('ab')).toString(),
    );
    expect(codec.randomHex(16), hasLength(16));
    expect(codec.randomHex(15), hasLength(15));
  });
}
