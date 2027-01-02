import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/api.dart';
import 'package:pointycastle/block/aes.dart';
import 'package:pointycastle/block/modes/cbc.dart';
import 'package:pointycastle/block/modes/ecb.dart';

/// Small crypto helpers shared by the NetEase and QQ protocol ports.
/// All primitives come from pointycastle; only key parsing and padding
/// mirrors the platform protocols.
class MusicCrypto {
  const MusicCrypto._();

  static Uint8List _transform(
    Uint8List input,
    List<int> key, {
    required bool encrypt,
    List<int>? iv,
  }) {
    final cipher = iv == null
        ? ECBBlockCipher(AESEngine())
        : CBCBlockCipher(AESEngine());
    final keyParameter = KeyParameter(Uint8List.fromList(key));
    if (iv == null) {
      cipher.init(encrypt, keyParameter);
    } else {
      cipher.init(
        encrypt,
        ParametersWithIV<KeyParameter>(keyParameter, Uint8List.fromList(iv)),
      );
    }
    final output = Uint8List(input.length);
    for (var offset = 0; offset < input.length; offset += 16) {
      cipher.processBlock(input, offset, output, offset);
    }
    return output;
  }

  static Uint8List _pkcs7Pad(List<int> data) {
    final padding = 16 - data.length % 16;
    final padded = Uint8List(data.length + padding);
    padded.setRange(0, data.length, data);
    padded.fillRange(data.length, padded.length, padding);
    return padded;
  }

  static Uint8List _pkcs7Unpad(Uint8List data) {
    if (data.isEmpty || data.length % 16 != 0) {
      throw const FormatException('AES 数据长度异常');
    }
    final padding = data.last;
    if (padding == 0 || padding > 16 || padding > data.length) {
      throw const FormatException('AES 填充异常');
    }
    for (var index = data.length - padding; index < data.length; index++) {
      if (data[index] != padding) {
        throw const FormatException('AES 填充异常');
      }
    }
    return Uint8List.sublistView(data, 0, data.length - padding);
  }

  static Uint8List aesCbcEncrypt(List<int> data, List<int> key, List<int> iv) =>
      _transform(_pkcs7Pad(data), key, encrypt: true, iv: iv);

  static Uint8List aesCbcDecrypt(List<int> data, List<int> key, List<int> iv) =>
      _pkcs7Unpad(
        _transform(Uint8List.fromList(data), key, encrypt: false, iv: iv),
      );

  static Uint8List aesEcbEncrypt(List<int> data, List<int> key) =>
      _transform(_pkcs7Pad(data), key, encrypt: true);

  static Uint8List aesEcbDecrypt(List<int> data, List<int> key) =>
      _pkcs7Unpad(_transform(Uint8List.fromList(data), key, encrypt: false));

  static BigInt bytesToBigInt(List<int> bytes) {
    var value = BigInt.zero;
    for (final byte in bytes) {
      value = (value << 8) | BigInt.from(byte & 0xff);
    }
    return value;
  }

  static Uint8List bigIntToBytes(BigInt value, int length) {
    final output = Uint8List(length);
    var current = value;
    for (var index = length - 1; index >= 0; index--) {
      output[index] = (current & BigInt.from(0xff)).toInt();
      current >>= 8;
    }
    return output;
  }

  static BigInt modPow(BigInt base, BigInt exponent, BigInt modulus) =>
      base.modPow(exponent, modulus);

  static String hex(List<int> bytes, {bool uppercase = false}) {
    final buffer = StringBuffer();
    for (final byte in bytes) {
      buffer.write((byte & 0xff).toRadixString(16).padLeft(2, '0'));
    }
    final value = buffer.toString();
    return uppercase ? value.toUpperCase() : value;
  }
}

class MusicRsaKey {
  const MusicRsaKey(this.modulus, this.exponent);
  final BigInt modulus, exponent;
}

class _DerReader {
  _DerReader(this.bytes);
  final List<int> bytes;
  int offset = 0;

  List<int> read(int expectedTag) {
    if (offset >= bytes.length || bytes[offset++] != expectedTag) {
      throw const FormatException('公钥格式异常');
    }
    if (offset >= bytes.length) throw const FormatException('公钥格式异常');
    var length = bytes[offset++];
    if ((length & 0x80) != 0) {
      final count = length & 0x7f;
      if (count <= 0 || count > 4 || offset + count > bytes.length) {
        throw const FormatException('公钥格式异常');
      }
      length = 0;
      for (var index = 0; index < count; index++) {
        length = (length << 8) | bytes[offset++];
      }
    }
    if (length < 0 || offset + length > bytes.length) {
      throw const FormatException('公钥格式异常');
    }
    final value = bytes.sublist(offset, offset + length);
    offset += length;
    return value;
  }
}

/// Parses an X.509 SubjectPublicKeyInfo base64 RSA public key.
MusicRsaKey parseRsaPublicKey(String base64Key) {
  final der = base64Decode(base64Key.trim());
  final outer = _DerReader(der).read(0x30);
  final reader = _DerReader(outer);
  reader.read(0x30); // AlgorithmIdentifier
  final bitString = reader.read(0x03);
  if (bitString.isEmpty || bitString.first != 0) {
    throw const FormatException('公钥格式异常');
  }
  final keyReader = _DerReader(bitString.sublist(1));
  final sequence = keyReader.read(0x30);
  final parts = _DerReader(sequence);
  final modulus = MusicCrypto.bytesToBigInt(parts.read(0x02));
  final exponent = MusicCrypto.bytesToBigInt(parts.read(0x02));
  return MusicRsaKey(modulus, exponent);
}

/// RSA/ECB/PKCS1Padding encryption, base64 encoded.
String rsaPkcs1EncryptBase64(String value, MusicRsaKey key, {Random? random}) {
  final message = utf8.encode(value);
  final size = (key.modulus.bitLength + 7) ~/ 8;
  if (message.length > size - 11) {
    throw const FormatException('RSA 明文过长');
  }
  final rng = random ?? Random.secure();
  final paddingLength = size - message.length - 3;
  final block = Uint8List(size);
  block[0] = 0;
  block[1] = 2;
  for (var index = 0; index < paddingLength; index++) {
    var byte = 0;
    while (byte == 0) {
      byte = rng.nextInt(256);
    }
    block[2 + index] = byte;
  }
  block[2 + paddingLength] = 0;
  block.setRange(3 + paddingLength, size, message);
  final encrypted = MusicCrypto.modPow(
    MusicCrypto.bytesToBigInt(block),
    key.exponent,
    key.modulus,
  );
  return base64Encode(MusicCrypto.bigIntToBytes(encrypted, size));
}
