import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charset/charset.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:zxing2/qrcode.dart';

import '../models/legado_book_source.dart';

part 'legado_import_session.dart';

/// Parsed data only. The manager writes the checked rows after confirmation.
class LegadoSourcePreview {
  const LegadoSourcePreview(this.sources, this.skippedReasons);

  final List<LegadoBookSource> sources;
  final Map<String, int> skippedReasons;

  int get skipped => skippedReasons.values.fold(0, (sum, count) => sum + count);

  List<LegadoBookSource> requireSources() {
    if (sources.isEmpty) {
      throw const FormatException('未解析到有效的 Legado 书源 JSON');
    }
    return sources;
  }
}

/// Import/export helpers for Legado JSON book sources across all four channels:
/// file, clipboard text, remote URL, and QR code (encode payload / decode PNG/JPG).
class LegadoSourceIo {
  LegadoSourceIo._();

  /// Maximum QR code byte payload (Version 40 Low EC ~ 2953 bytes).
  static const int maxQrPayloadBytes = 2400;

  // A collection may reference itself or fan out into nested collections.
  // Limit work across the whole preview, not separately for each link.
  static const maxImportLinks = 48;

  // The old preferences value is already in memory. Decode one local record
  // at a time, with no subscription handling, filtering or duplicate dropping.
  static Stream<dynamic> legacyRecords(String raw) async* {
    Stream<String> chunks() async* {
      for (var i = 0; i < raw.length; i += 65536) {
        yield raw.substring(i, (i + 65536).clamp(0, raw.length));
      }
    }

    await for (final (_, item) in _splitCollection(chunks(), null)) {
      yield jsonDecode(item);
    }
  }

  static const maxImportBytes = 32 * 1024 * 1024;

  static String decodeBytes(Uint8List bytes) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return gbk.decode(bytes);
    }
  }

  static List<LegadoBookSource> parseBytes(Uint8List bytes) =>
      LegadoBookSource.parseJsonText(decodeBytes(bytes));

  static Future<List<LegadoBookSource>> importFromFile(
    String path, {
    http.Client? client,
  }) async {
    final session = LegadoImportSession();
    try {
      final preview = await session.preview(
        '',
        file: File(path).openRead(),
        client: client,
      );
      return await session.resolve(preview.requireSources());
    } finally {
      await session.close();
    }
  }

  static Future<List<LegadoBookSource>> importFromUrl(
    String rawUrl, {
    http.Client? client,
  }) async {
    final target = unwrap(rawUrl.trim());
    if (_remoteUri(target) == null) {
      throw const FormatException('请输入有效的 http/https 书源订阅链接');
    }
    return importFromTextOrUrl(target, client: client);
  }

  static Future<List<LegadoBookSource>> importFromTextOrUrl(
    String rawText, {
    http.Client? client,
  }) async => (await preview(rawText, client: client)).requireSources();

  static String unwrap(String input) {
    input = input.trim();
    if (!RegExp(r'^(legado|yuedu)://', caseSensitive: false).hasMatch(input)) {
      return input;
    }
    final match = RegExp(
      r'^(?:legado|yuedu)://(?:import/booksource|booksource/importonline)/?\?(.*)$',
      caseSensitive: false,
    ).firstMatch(input);
    final query = match?.group(1) ?? '';
    // Catalogues may embed an unescaped URL with its own & and + after src=.
    if (RegExp(r'^src=https?://', caseSensitive: false).hasMatch(query)) {
      return query.substring(4);
    }
    for (final field in query.split('#').first.split('&')) {
      if (field.startsWith('src=') && field.length > 4) {
        return Uri.decodeComponent(field.substring(4)).trim();
      }
    }
    throw const FormatException('无法识别书源链接，请检查 src 参数');
  }

  static Uri? _remoteUri(String value) {
    if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(value)) {
      return null;
    }
    final uri = Uri.tryParse(value);
    return uri != null && uri.host.isNotEmpty ? uri : null;
  }

  // Preserve the byte budget for nested subscriptions without allocating
  // another full UTF-8 buffer just to measure a pasted JSON string.
  static int _importBytes(String text) {
    if (text.length > maxImportBytes) return text.length;
    var bytes = 0;
    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (unit < 0x80) {
        bytes++;
      } else if (unit < 0x800) {
        bytes += 2;
      } else if ((unit & 0xfc00) == 0xd800 &&
          i + 1 < text.length &&
          (text.codeUnitAt(i + 1) & 0xfc00) == 0xdc00) {
        bytes += 4;
        i++;
      } else {
        // Includes lone surrogates, encoded as U+FFFD by Dart.
        bytes += 3;
      }
      if (bytes > maxImportBytes) break;
    }
    return bytes;
  }

  static Future<LegadoSourcePreview> preview(
    String raw, {
    http.Client? client,
    bool Function()? cancelled,
  }) async {
    final session = LegadoImportSession();
    try {
      final result = await session.preview(
        raw,
        client: client,
        cancelled: cancelled,
      );
      return LegadoSourcePreview(
        List.unmodifiable(await session.resolve(result.sources)),
        result.skippedReasons,
      );
    } finally {
      await session.close();
    }
  }

  static Future<LegadoSourcePreview> _preview(
    String raw,
    LegadoImportSession session, {
    Stream<List<int>>? file,
    http.Client? client,
    bool Function()? cancelled,
  }) async {
    final sources = <String, LegadoBookSource>{};
    final reasons = <String, int>{};
    final seen = <Uri>{};
    final pending = Queue<Uri>();
    void skip(String reason) => reasons[reason] = (reasons[reason] ?? 0) + 1;
    void schedule(Uri uri) {
      // Transport fragments belong to the catalogue request only. Never
      // normalize bookSourceUrl, which is an opaque identity in Legado.
      final address = uri.removeFragment();
      if (seen.contains(address)) {
        skip('重复链接');
      } else if (seen.length >= maxImportLinks) {
        skip('超出合集链接上限');
      } else {
        seen.add(address);
        pending.add(uri);
      }
    }

    var remaining = maxImportBytes;
    void charge(int count) {
      remaining -= count;
      if (remaining < 0) throw const FormatException('书源合集超过 32 MB');
    }

    void collect(_Collection parsed) {
      for (final link in parsed.links) {
        final uri = link is String ? _remoteUri(link.trim()) : null;
        if (uri == null) {
          skip('无效链接');
        } else {
          schedule(uri);
        }
      }
      parsed.skipped.forEach(
        (reason, count) => reasons[reason] = (reasons[reason] ?? 0) + count,
      );
      for (final source in parsed.rows) {
        final key = source.bookSourceUrl;
        if (sources.containsKey(key)) {
          skip('地址重复，使用最后一条');
        }
        sources[key] = source;
      }
    }

    Uri? root;
    if (file != null) {
      final parsed = await session._stage(file, charge, localFile: true);
      root = parsed.root;
      if (root != null) schedule(root);
      collect(parsed);
    } else {
      final target = unwrap(raw.trim().replaceFirst(RegExp(r'^\uFEFF'), ''));
      if (target.isEmpty) throw const FormatException('内容为空');
      root = _remoteUri(target);
      if (root != null) {
        schedule(root);
      } else if (target.length >= 256 * 1024) {
        // Stream.transform(utf8.encoder) produces many tiny writes. Encode
        // bounded ranges directly, keeping each surrogate pair together.
        Stream<List<int>> slices() async* {
          for (var start = 0; start < target.length;) {
            var end = (start + 65536).clamp(0, target.length);
            if (end < target.length &&
                (target.codeUnitAt(end - 1) & 0xfc00) == 0xd800) {
              end--;
            }
            yield utf8.encoder.convert(target, start, end);
            start = end;
          }
        }

        collect(await session._stage(slices(), charge));
      } else {
        charge(_importBytes(target));
        final json = jsonDecode(target);
        final parsed = _Collection();
        if (json is Map && json['sourceUrls'] is List) {
          parsed.links = json['sourceUrls'] as List;
        } else {
          for (final item in json is List ? json : [json]) {
            parsed.add(item);
          }
        }
        collect(parsed);
      }
    }

    if (pending.isNotEmpty) {
      final transport = client ?? http.Client();
      try {
        while (pending.isNotEmpty && cancelled?.call() != true) {
          session._check();
          final uri = pending.removeFirst();
          try {
            final request = http.Request('GET', uri.removeFragment());
            request.headers.addAll({
              'User-Agent': uri.fragment == 'requestWithoutUA'
                  ? 'null'
                  : 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/124.0 Mobile Safari/537.36',
              'Accept': 'application/json, text/plain, */*',
            });
            const timeout = Duration(seconds: 20);
            final response = await transport.send(request).timeout(timeout);
            if (response.statusCode < 200 || response.statusCode >= 300) {
              await response.stream.listen(null).cancel();
              throw HttpException('拉取书源失败（HTTP ${response.statusCode}）');
            }
            collect(
              await session._stage(response.stream.timeout(timeout), charge),
            );
          } on Exception catch (error) {
            if (uri == root ||
                remaining < 0 ||
                error is _Cancelled ||
                error is FileSystemException) {
              rethrow;
            }
            skip(error is FormatException ? '链接内容无效' : '链接读取失败');
          }
        }
      } finally {
        if (client == null) transport.close();
      }
    }
    return LegadoSourcePreview(
      List.unmodifiable(sources.values),
      Map.unmodifiable(reasons),
    );
  }

  /// Decode a QR code image (PNG/JPEG/WebP/BMP) using pure-Dart `zxing2` and
  /// parse its payload as either raw Legado JSON or a remote subscription URL.
  static String decodeQrImageBytes(Uint8List imageBytes) {
    final decoded = img.decodeImage(imageBytes);
    if (decoded == null) {
      throw const FormatException('无法解析图片文件');
    }
    // QR generators often write one-bit grayscale PNGs. ZXing expects
    // eight-bit RGB, otherwise both black (0) and white (1) appear black.
    final rgb =
        decoded.format == img.Format.uint8 &&
            decoded.numChannels >= 3 &&
            !decoded.hasPalette
        ? decoded
        : decoded.convert(
            format: img.Format.uint8,
            numChannels: 4,
            noAnimation: true,
          );
    final pixels = Int32List(rgb.width * rgb.height);
    var idx = 0;
    for (final p in rgb) {
      // Render transparent backgrounds on white as they appear in the app.
      final a = p.a.toInt();
      int channel(num c) => 255 - ((255 - c.toInt()) * a ~/ 255);
      pixels[idx++] = (channel(p.r) << 16) | (channel(p.g) << 8) | channel(p.b);
    }
    final source = RGBLuminanceSource(decoded.width, decoded.height, pixels);
    final bitmap = BinaryBitmap(HybridBinarizer(source));
    final reader = QRCodeReader();
    try {
      final result = reader.decode(bitmap);
      var text = result.text;
      final segments = result.resultMetadata[ResultMetadataType.byteSegments];
      if (text.contains('\uFFFD') && segments is List<Int8List>) {
        // zxing2 passes signed bytes to Dart's codecs, which replace negative
        // values with U+FFFD. Repair only the affected byte segments so any
        // interleaved numeric and alphanumeric QR segments stay in place.
        var offset = 0;
        for (final segment in segments) {
          if (!segment.any((byte) => byte < 0)) continue;
          final damaged = utf8.decode(segment, allowMalformed: true);
          final start = text.indexOf(damaged, offset);
          if (start < 0) continue;
          final original = decodeBytes(Uint8List.sublistView(segment));
          text = text.replaceRange(start, start + damaged.length, original);
          offset = start + original.length;
        }
      }
      return text;
    } on ReaderException {
      throw const FormatException('未能识别二维码，请选择清晰、完整的二维码图片');
    }
  }

  /// Import Legado book sources from a local QR code image file.
  static Future<List<LegadoBookSource>> importFromQrImageFile(
    String imagePath, {
    http.Client? client,
  }) async {
    final bytes = await File(imagePath).readAsBytes();
    final payload = decodeQrImageBytes(bytes);
    return importFromTextOrUrl(payload, client: client);
  }

  /// Format book sources as pretty-printed standard Legado JSON array.
  static String exportToJsonString(
    List<LegadoBookSource> sources, {
    bool pretty = true,
  }) {
    final list = sources.map((s) => s.toJson()).toList(growable: false);
    if (pretty) {
      return const JsonEncoder.withIndent('  ').convert(list);
    }
    return jsonEncode(list);
  }

  /// Build a compact QR-safe string for a single [LegadoBookSource]. Throws
  /// [ArgumentError] if the serialized JSON exceeds QR Version 40 capacity.
  static String buildQrPayload(LegadoBookSource source) {
    final compact = jsonEncode(source.toJson());
    if (utf8.encode(compact).length > maxQrPayloadBytes) {
      throw ArgumentError(
        '该书源 JSON 体积（${utf8.encode(compact).length} B）超出二维码单码容量上限，请改用文件或剪贴板导出。',
      );
    }
    return compact;
  }

  /// Export book sources to a local file path.
  static Future<File> exportToFile(
    List<LegadoBookSource> sources,
    String outputPath,
  ) async {
    final file = File(outputPath);
    await file.parent.create(recursive: true);
    return file.writeAsString(exportToJsonString(sources), flush: true);
  }
}
