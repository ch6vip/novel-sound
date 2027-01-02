// Listen Time reference (2026-12-30): speech normalization and response MIME handling.
// Copyright (c) 2026 Listen Time contributors. Upstream portions retain
// AGPL-3.0-or-later. See assets/licenses/listen-time/PORTING.md for scope.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart' as io_client;

import 'backend_transport.dart';
import 'legado_http_tts_rule.dart';
import 'legado_tts_script.dart';
import 'legado_charset.dart';
import 'legado_tts_speech_marks.dart';
import 'legado_tts_stream_protocol.dart';

const int _maxAudioBytes = 20 * 1024 * 1024;
const int _maxJsonBytes = 1024 * 1024;

class _StreamingOutput {
  _StreamingOutput(
    this.owner,
    this.cancellation,
    this.onPcm,
    this.onEncoded,
    this.discardProbe,
  );
  final LegadoHttpTtsSynthesizer owner;
  final BackendRequest cancellation;
  final Future<void> Function(int sampleRate, int channels, Uint8List bytes)
  onPcm;
  final Future<void> Function(String, Uint8List)? onEncoded;
  final Future<bool> Function()? discardProbe;
  final _prefix = BytesBuilder();
  bool? _probe;
  bool delivered = false, active = true;

  void checkActive() {
    if (!active || cancellation.isCancelled) {
      throw BackendRequestAborted('朗读请求已取消');
    }
  }

  Future<void> drain(
    LegadoTtsStreamProtocol protocol,
    String contentType,
  ) async {
    final format = protocol.pcmFormat;
    if (format != null) {
      final data = protocol.takePcmChunk();
      if (data.isNotEmpty) {
        await _send(() => onPcm(format.sampleRate, format.channels, data));
      }
    } else if (onEncoded != null) {
      await encoded(contentType, protocol.takeEncodedChunk());
    }
  }

  Future<void> encoded(String type, Uint8List bytes) async {
    if (onEncoded == null || bytes.isEmpty || _probe == false) return;
    // A service may omit its MIME type or return JSON despite an audio type.
    // Hold only a signature here. The bridge verifies framing before playback.
    if (_probe == null) {
      final count = min(4 - _prefix.length, bytes.length);
      _prefix.add(Uint8List.sublistView(bytes, 0, count));
      if (_prefix.length < 4) return;
      final header = _prefix.takeBytes();
      final tag = String.fromCharCodes(header);
      _probe =
          tag.startsWith('ID3') ||
          tag == 'OggS' ||
          header[0] == 0xff && (header[1] & 0xe0) == 0xe0;
      if (!_probe!) return;
      if (count < 4) {
        bytes =
            (BytesBuilder(copy: false)
                  ..add(header)
                  ..add(Uint8List.sublistView(bytes, count)))
                .takeBytes();
      }
    }
    await _send(() => onEncoded!(type, bytes));
  }

  Future<bool> prepareRetry() async {
    if (!active) return true;
    if (!delivered && _prefix.isEmpty && _probe == null) return true;
    active = false;
    if (!delivered) return true;
    // Only the owner can atomically decide whether these bytes have already
    // reached a player. Never replay published audio or a PCM callback.
    if (_probe != true || discardProbe == null) return false;
    return discardProbe!();
  }

  Future<void> _send(Future<void> Function() send) async {
    checkActive();
    final aborted = Completer<void>();
    void abort() {
      if (!aborted.isCompleted) aborted.complete();
    }

    if (!cancellation.register(abort)) checkActive();
    try {
      // The consumer may have accepted audio even if its future later fails.
      delivered = true;
      await Future.any<void>([
        Future<void>.sync(send),
        aborted.future.then<void>((_) => checkActive()),
      ]);
      checkActive();
    } finally {
      cancellation.unregister(abort);
    }
  }
}

class LegadoHttpTtsException implements Exception {
  const LegadoHttpTtsException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// A recoverable transport failure, with no response, URL or credentials.
class LegadoTtsScriptNetworkException implements Exception {
  const LegadoTtsScriptNetworkException();
}

@immutable
class LegadoHttpTtsAudio {
  const LegadoHttpTtsAudio({
    required this.bytes,
    required this.contentType,
    this.speechMarks,
  });

  final Uint8List bytes;
  final String contentType;
  final LegadoTtsSpeechMarks? speechMarks;

  String? get extension {
    final mime = contentType.toLowerCase().split(';').first.trim();
    const extensions = {
      'audio/mpeg': 'mp3',
      'audio/mp3': 'mp3',
      'audio/wav': 'wav',
      'audio/x-wav': 'wav',
      'audio/ogg': 'ogg',
      'audio/opus': 'opus',
      'audio/flac': 'flac',
      'audio/aac': 'aac',
      'audio/aacp': 'aac',
      'audio/mp4': 'm4a',
      'audio/x-m4a': 'm4a',
      'audio/webm': 'webm',
    };
    final known = extensions[mime];
    if (known != null) return known;
    bool ascii(int offset, String expected) =>
        bytes.length >= offset + expected.length &&
        String.fromCharCodes(bytes.skip(offset).take(expected.length)) ==
            expected;
    if (bytes.length >= 7 &&
        bytes[0] == 0xff &&
        (bytes[1] & 0xf6) == 0xf0 &&
        (bytes[2] & 0x3c) != 0x3c) {
      return 'aac';
    }
    if (ascii(0, 'ID3') ||
        bytes.length > 1 && bytes[0] == 0xff && (bytes[1] & 0xe0) == 0xe0) {
      return 'mp3';
    }
    if (ascii(0, 'RIFF') && ascii(8, 'WAVE')) return 'wav';
    if (ascii(0, 'OggS')) return 'ogg';
    if (ascii(0, 'fLaC')) return 'flac';
    if (ascii(4, 'ftyp')) return 'm4a';
    return null;
  }
}

/// Executes the supported Legado URL-rule subset and extracts audio bytes.
///
/// Every network hop is validated, DNS results are pinned to the socket that
/// is actually used, redirects are rejected, and JSON audio links must remain
/// on the rule's origin. This prevents an imported response from turning into
/// a request to an unrelated LAN service.
class LegadoHttpTtsSynthesizer {
  LegadoHttpTtsSynthesizer({this.clientFactory});

  final http.Client Function()? clientFactory;
  static final _streamingZone = Object();

  /// Text helpers for approved NG scripts share the synthesis transport's
  /// origin, DNS pinning, cancellation and local-network restrictions.
  Future<Map<String, dynamic>> scriptTextRequest({
    required LegadoHttpTtsRule rule,
    required Map request,
    required BackendRequest cancellation,
    required Future<void> Function() beforeSend,
  }) async {
    if (!rule.scriptAllowed ||
        rule.script.isEmpty ||
        request['url'] is! String) {
      throw const FormatException('朗读脚本请求无效');
    }
    final template = rule.validate();
    final parsed = LegadoHttpTtsRule.parseScriptRequestUrl(
      request['url'] as String,
    );
    if (parsed.url.length > 32768) throw const FormatException('脚本请求地址过长');
    final uri = template.url.resolve(parsed.url);
    _requireSameOrigin(template.url, uri);
    if (!const {'http', 'https'}.contains(uri.scheme)) {
      throw const FormatException('脚本联网只支持 HTTP 和 HTTPS');
    }
    final descriptor = parsed.options;
    final rawBody = request['body'] ?? descriptor['body'];
    if (rawBody != null &&
        rawBody is! String &&
        rawBody is! Map &&
        rawBody is! List) {
      throw const FormatException('脚本请求正文无效');
    }
    final specifiedMethod = request['method'];
    final method =
        (specifiedMethod == null || specifiedMethod == 'AUTO'
                ? descriptor['method'] ?? (rawBody == null ? 'GET' : 'POST')
                : specifiedMethod)
            .toString()
            .toUpperCase();
    if (!const {'GET', 'POST', 'HEAD'}.contains(method) ||
        method == 'HEAD' && rawBody != null) {
      throw const FormatException('脚本联网只支持 GET、POST 和 HEAD');
    }
    Map<String, String> headers(Object? value) {
      if (value is String) value = jsonDecode(value);
      if (value == null) return const {};
      if (value is! Map || value.length > 128) {
        throw const FormatException('脚本请求头无效');
      }
      final result = <String, String>{};
      for (final entry in value.entries) {
        if (entry.key is! String ||
            entry.value is! String ||
            (entry.key as String).length > 256 ||
            (entry.value as String).length > 16384) {
          throw const FormatException('脚本请求头无效');
        }
        result[(entry.key as String).toLowerCase()] = entry.value as String;
      }
      return result;
    }

    final literalHeaders = <String, String>{
      for (final entry in template.headers.entries)
        entry.key.toLowerCase(): rule.expand(entry.value, text: '', rate: 1),
      ...headers(descriptor['headers']),
      ...headers(request['headers']),
    };
    if (descriptor['contentType'] case final String type) {
      literalHeaders['content-type'] = type;
    }
    final configuredCharset = descriptor['charset'];
    if (configuredCharset != null && configuredCharset is! String) {
      throw const FormatException('脚本请求字符编码无效');
    }
    final headerType = literalHeaders['content-type'];
    final headerCharset = headerType == null
        ? null
        : ContentType.parse(headerType).charset;
    final charsetName =
        configuredCharset as String? ?? headerCharset ?? 'UTF-8';
    final charset = HttpTtsRequestTemplate.encodingFor(charsetName);
    if (configuredCharset != null &&
        headerCharset != null &&
        charset.name !=
            HttpTtsRequestTemplate.encodingFor(headerCharset).name) {
      throw const FormatException('charset 与请求 Content-Type 的字符集冲突');
    }
    final body = rawBody == null
        ? null
        : LegadoCharset.encode(
            rawBody is String ? rawBody : jsonEncode(rawBody),
            charset,
          );
    if (body != null) {
      if (body.length > 256 * 1024) throw const FormatException('脚本请求正文过大');
      literalHeaders.putIfAbsent(
        'content-type',
        () => rawBody is String
            ? 'text/plain; charset=$charsetName'
            : 'application/json; charset=$charsetName',
      );
    }
    LegadoHttpTtsRule.validateLiteralHeaders(literalHeaders);
    var timeoutMs = rule.timeoutMs;
    final requestedTimeout = request['timeout'] ?? descriptor['timeout'];
    if (requestedTimeout != null) {
      final seconds = num.tryParse(requestedTimeout.toString());
      if (seconds == null || !seconds.isFinite || seconds <= 0) {
        throw const FormatException('脚本请求超时配置无效');
      }
      timeoutMs = min(timeoutMs, (seconds * 1000).round().clamp(1, 60000));
    }
    await beforeSend();
    await _waitForBudget(rule, cancellation);
    final maximum = request['maxBytes'] ?? 256 * 1024;
    if (maximum is! int || maximum < 1 || maximum > 256 * 1024) {
      throw const FormatException('脚本响应大小上限无效');
    }
    late final _HttpBytes response;
    try {
      response = await _exchange(
        uri: uri,
        method: method,
        headers: literalHeaders,
        body: body,
        cancellation: cancellation,
        allowLocalTarget: rule.allowLocalTarget,
        timeoutMs: timeoutMs,
        maxBytes: maximum,
        decodeStreaming: false,
        allowEmptyResponse: true,
        beforeSend: beforeSend,
      );
    } on SocketException {
      throw const LegadoTtsScriptNetworkException();
    } on TimeoutException {
      throw const LegadoTtsScriptNetworkException();
    } on http.ClientException {
      throw const LegadoTtsScriptNetworkException();
    } on HandshakeException {
      throw const LegadoTtsScriptNetworkException();
    }
    final responseCharset = RegExp(
      r'charset\s*=\s*["\x27]?([^;\s"\x27]+)',
      caseSensitive: false,
    ).firstMatch(response.contentType)?.group(1);
    final encoding = responseCharset == null
        ? utf8
        : LegadoCharset.byName(responseCharset);
    if (encoding == null) throw const FormatException('脚本响应字符编码无效');
    return {
      'url': uri.toString(),
      'code': response.status,
      'body': encoding == utf8
          ? utf8.decode(response.bytes, allowMalformed: true)
          : encoding.decode(response.bytes),
      'headers': response.headers,
    };
  }

  _StreamingOutput? _streamingOutput(BackendRequest? cancellation) {
    final output = Zone.current[_streamingZone];
    return output is _StreamingOutput &&
            identical(output.owner, this) &&
            identical(output.cancellation, cancellation)
        ? output
        : null;
  }

  /// Uses the existing virtual synthesis method, including injected overrides.
  /// PCM16 and compressed bytes are separate so invalid PCM can never be
  /// offered to the encoded input. The native decoder probes the actual bytes.
  Future<LegadoHttpTtsAudio> synthesizeStreaming({
    required LegadoHttpTtsRule rule,
    required String text,
    required double rate,
    required BackendRequest cancellation,
    required Future<void> Function(
      int sampleRate,
      int channels,
      Uint8List bytes,
    )
    onPcm,
    Future<void> Function(String contentType, Uint8List bytes)? onEncoded,
    Future<bool> Function()? discardProbe,
  }) async {
    final output = _StreamingOutput(
      this,
      cancellation,
      onPcm,
      onEncoded,
      discardProbe,
    );
    try {
      return await runZoned(
        () => synthesize(
          rule: rule,
          text: text,
          rate: rate,
          cancellation: cancellation,
        ),
        zoneValues: {_streamingZone: output},
      );
    } finally {
      output.active = false;
    }
  }

  // Audition and playback use different synthesizer instances, but the
  // provider sees a single stream of requests from one rule.
  static final _clock = Stopwatch()..start();
  static final _windows = <String, ({int until, int count, String rate})>{};

  static Future<void> _waitForBudget(
    LegadoHttpTtsRule rule,
    BackendRequest? cancellation,
  ) async {
    final budget = rule.requestBudget;
    if (budget == null) return;
    while (true) {
      if (cancellation?.isCancelled == true) {
        throw BackendRequestAborted('朗读请求已取消');
      }
      final now = _clock.elapsedMilliseconds;
      final window = _windows[rule.id];
      if (window == null ||
          now >= window.until ||
          window.rate != rule.concurrentRate) {
        _windows.removeWhere((_, value) => now >= value.until);
        _windows[rule.id] = (
          until: now + budget.milliseconds,
          count: 1,
          rate: rule.concurrentRate,
        );
        return;
      }
      if (window.count < budget.count) {
        _windows[rule.id] = (
          until: window.until,
          count: window.count + 1,
          rate: window.rate,
        );
        return;
      }
      final wake = Completer<void>();
      void resume() {
        if (!wake.isCompleted) wake.complete();
      }

      final timer = Timer(Duration(milliseconds: window.until - now), resume);
      cancellation?.register(resume);
      try {
        await wake.future;
      } finally {
        timer.cancel();
        cancellation?.unregister(resume);
      }
    }
  }

  /// A subscription is a plain GET. It never inherits a speech rule's private
  /// network exception, authentication headers, templates or audio URL hops.
  Future<List<LegadoHttpTtsRule>> fetchRules(
    String source, {
    BackendRequest? cancellation,
  }) async {
    final uri = LegadoHttpTtsRule.importUri(source);
    try {
      final response = await _exchange(
        uri: uri,
        method: 'GET',
        headers: const {},
        body: null,
        cancellation: cancellation,
        maxBytes: LegadoHttpTtsRule.maxImportBytes,
      );
      if (response.status < 200 || response.status >= 300) {
        throw LegadoHttpTtsException('规则来源请求失败（HTTP ${response.status}）');
      }
      return [
        for (final rule in LegadoHttpTtsRule.importJson(
          utf8.decode(response.bytes),
        ))
          rule.copyWith(importUrl: uri.toString(), allowLocalTarget: false),
      ];
    } on FormatException catch (error) {
      throw LegadoHttpTtsException('来源规则格式错误：${error.message}');
    } on TimeoutException {
      throw const LegadoHttpTtsException('获取来源规则超时');
    } on BackendRequestAborted {
      rethrow;
    } on LegadoHttpTtsException {
      rethrow;
    } catch (error) {
      throw LegadoHttpTtsException('无法获取来源规则（${error.runtimeType}）');
    }
  }

  static String normalizeSpeakText(String text) => text
      .replaceAll(RegExp(r'[\r\n\t]'), ' ')
      .replaceAll(RegExp(r'\s{2,}'), ' ')
      .trim();

  static Future<Map<String, dynamic>> prepareAsync({
    required LegadoHttpTtsRule rule,
    required String text,
    required double rate,
    BackendRequest? cancellation,
  }) async {
    if (rule.script.isEmpty) {
      return prepareRequest(rule: rule, text: text, rate: rate);
    }
    if (text.trim().isEmpty || text.length > 12000) {
      throw const LegadoHttpTtsException('无效的朗读段落');
    }
    return LegadoTtsScript.request(
      rule,
      normalizeSpeakText(text),
      rate,
      cancellation: cancellation,
    );
  }

  /// A durable, fully expanded recipe shared with the native Android executor.
  /// Raw body bytes preserve JSON/form escaping and legacy character encodings.
  static Map<String, dynamic> prepareRequest({
    required LegadoHttpTtsRule rule,
    required String text,
    required double rate,
  }) {
    if (rule.script.isNotEmpty) throw const FormatException('脚本规则需异步生成请求');
    if (text.trim().isEmpty || text.length > 12000) {
      throw const LegadoHttpTtsException('无效的朗读段落');
    }
    text = normalizeSpeakText(text);
    final template = rule.validate();
    final queryEncoding = HttpTtsRequestTemplate.encodingFor(
      template.charset ?? 'utf-8',
    );
    final queryStart = template.urlTemplate.indexOf('?');
    final pathTemplate = queryStart < 0
        ? template.urlTemplate
        : template.urlTemplate.substring(0, queryStart);
    final path = rule.expand(pathTemplate, text: text, rate: rate, inUrl: true);
    final query = queryStart < 0
        ? null
        : LegadoHttpTtsRule.encodeLiteralFields(
            rule.expand(
              template.urlTemplate.substring(queryStart + 1),
              text: text,
              rate: rate,
              inUrl: true,
              encoding: queryEncoding,
            ),
            queryEncoding,
          );
    final url = Uri.parse(query == null ? path : '$path?$query');
    _requireSameOrigin(template.url, url);
    final headers = <String, String>{
      for (final entry in template.headers.entries)
        entry.key.toLowerCase(): rule.expand(
          entry.value,
          text: text,
          rate: rate,
        ),
    };
    if (headers.values.any(
      (value) => value.contains('\r') || value.contains('\n'),
    )) {
      throw const LegadoHttpTtsException('请求头模板不能包含换行符');
    }
    List<int>? body;
    if (template.body case final source?) {
      final contentType = headers['content-type'] ??=
          template.contentType ??
          (source.trimLeft().startsWith(RegExp(r'\{\s*"|\[')) ||
                  source.trim() == '{}'
              ? 'application/json; charset=${template.charset ?? 'utf-8'}'
              : source.contains('=')
              ? 'application/x-www-form-urlencoded; charset=${template.charset ?? 'utf-8'}'
              : 'text/plain; charset=${template.charset ?? 'utf-8'}');
      final headerCharset = ContentType.parse(contentType).charset;
      if (template.charset != null &&
          headerCharset != null &&
          HttpTtsRequestTemplate.encodingFor(template.charset!).name !=
              HttpTtsRequestTemplate.encodingFor(headerCharset).name) {
        throw const FormatException('charset 与请求 Content-Type 的字符集冲突');
      }
      final encoding = HttpTtsRequestTemplate.encodingFor(
        template.charset ?? headerCharset ?? 'utf-8',
      );
      final expanded = rule.expandBody(
        source,
        contentType: contentType,
        encoding: encoding,
        text: text,
        rate: rate,
      );
      body = LegadoCharset.encode(expanded, encoding);
    }

    // A message can be supplied either as a JSON template string or as a
    // structured object. Only the former needs escaping before transmission.
    Object? expandOption(
      Object? value, {
      bool message = false,
    }) => switch (value) {
      String v
          when message &&
              v.contains('{{') &&
              v.trimLeft().startsWith(RegExp(r'\{\s*"|\[')) =>
        rule.expandBody(
          v,
          contentType: 'application/json',
          text: text,
          rate: rate,
        ),
      String v => rule.expand(v, text: text, rate: rate),
      List v => [for (final item in v) expandOption(item, message: message)],
      Map v => {
        for (final entry in v.entries)
          entry.key.toString(): expandOption(
            entry.value,
            message: entry.key == 'openMessages' || entry.key == 'sendMessages',
          ),
      },
      _ => value,
    };
    return {
      for (final option in template.transport.entries)
        option.key: expandOption(option.value),
      'url': url.toString(),
      'method': template.method,
      'headers': headers,
      'body': body == null ? null : base64Encode(body),
      'retry': template.retry,
      'timeoutMs': rule.timeoutMs,
      'allowLocalTarget': rule.allowLocalTarget,
      'responseContentType': template.responseContentType,
    };
  }

  Future<LegadoHttpTtsAudio> synthesize({
    required LegadoHttpTtsRule rule,
    required String text,
    required double rate,
    BackendRequest? cancellation,
  }) async {
    if (text.trim().isEmpty) {
      throw const LegadoHttpTtsException('没有可朗读的正文');
    }
    if (text.length > 12000) {
      throw const LegadoHttpTtsException('朗读段落超过 12000 个字符');
    }
    text = normalizeSpeakText(text);
    if (cancellation?.isCancelled == true) {
      throw BackendRequestAborted('朗读请求已取消');
    }

    try {
      final prepared = await prepareAsync(
        rule: rule,
        text: text,
        rate: rate,
        cancellation: cancellation,
      );
      final template = rule.validate();
      final url = Uri.parse(prepared['url'] as String);
      final headers = (prepared['headers'] as Map).cast<String, String>();
      final body = prepared['body'] == null
          ? null
          : base64Decode(prepared['body'] as String);

      final response = await _exchangeWithRetry(
        rule: rule,
        retry: prepared['retry'] as int,
        allowLocalTarget: rule.allowLocalTarget,
        timeoutMs: prepared['timeoutMs'] as int,
        uri: url,
        method: prepared['method'] as String,
        headers: headers,
        body: body,
        cancellation: cancellation,
        streamText: text,
        streamOptions: prepared,
      );
      if (response.status < 200 || response.status >= 300) {
        throw LegadoHttpTtsException(_statusMessage(response.status));
      }
      final mediaType = _mediaType(response.contentType);
      if (mediaType.startsWith('audio/') || _looksLikeAudio(response.bytes)) {
        return _checkResponseType(
          LegadoHttpTtsAudio(
            bytes: response.bytes,
            contentType: mediaType,
            speechMarks: response.speechMarks,
          ),
          template.responseContentType,
        );
      }

      final audio = await _parseJsonAudio(
        options: prepared,
        rule: rule,
        ruleUri: url,
        bytes: response.bytes,
        contentType: mediaType,
        text: text,
        cancellation: cancellation,
      );
      if (audio != null) {
        return _checkResponseType(audio, template.responseContentType);
      }

      final payload = _tryJson(response.bytes);
      final message = _safeMessage(
        _findText(payload, const [
          'message',
          'msg',
          'error_description',
          'error',
        ]),
      );
      throw LegadoHttpTtsException(
        message == null || message.isEmpty
            ? '服务响应中没有可识别的音频数据'
            : '语音服务错误：$message',
      );
    } on LegadoHttpTtsException {
      rethrow;
    } on BackendRequestAborted {
      rethrow;
    } on TimeoutException {
      throw const LegadoHttpTtsException('在线朗读请求超时，请检查网络或延长规则超时');
    } on FormatException catch (error) {
      throw LegadoHttpTtsException('朗读规则或服务响应格式错误：${error.message}');
    } on SocketException catch (error) {
      throw LegadoHttpTtsException(
        error.osError?.errorCode == 11001 || error.osError?.errorCode == 11002
            ? '无法解析朗读服务地址，请检查规则 URL'
            : '无法连接朗读服务，请检查网络、地址和本地网络权限',
        cause: error,
      );
    } on TlsException catch (error) {
      throw LegadoHttpTtsException('朗读服务 TLS 连接失败：${error.message}');
    } catch (error) {
      if (cancellation?.isCancelled == true) {
        throw BackendRequestAborted('朗读请求已取消');
      }
      throw LegadoHttpTtsException(
        '在线朗读请求失败：${error.runtimeType}',
        cause: error,
      );
    }
  }

  LegadoHttpTtsAudio _checkResponseType(
    LegadoHttpTtsAudio audio,
    String? expected,
  ) {
    _requireResponseType(audio.contentType, expected);
    return audio;
  }

  void _requireResponseType(String contentType, String? expected) {
    final actual = _mediaType(contentType);
    if (expected != null &&
        expected.isNotEmpty &&
        actual.isNotEmpty &&
        actual.toLowerCase() != expected.toLowerCase() &&
        !RegExp(expected, caseSensitive: false).hasMatch(actual)) {
      throw const LegadoHttpTtsException('服务返回的音频类型与规则 contentType 不匹配');
    }
  }

  Future<_HttpBytes> _exchangeWithRetry({
    required LegadoHttpTtsRule rule,
    required int retry,
    required bool allowLocalTarget,
    required int timeoutMs,
    required Uri uri,
    required String method,
    required Map<String, String> headers,
    required List<int>? body,
    required BackendRequest? cancellation,
    String streamText = '',
    Map<String, dynamic> streamOptions = const {},
  }) async {
    final output = _streamingOutput(cancellation);
    for (var attempt = 0; ; attempt++) {
      try {
        await _waitForBudget(rule, cancellation);
        Future<_HttpBytes> exchange() => _exchange(
          allowLocalTarget: allowLocalTarget,
          timeoutMs: timeoutMs,
          uri: uri,
          method: method,
          headers: headers,
          body: body,
          cancellation: cancellation,
          streamText: streamText,
          streamOptions: streamOptions,
        );
        // A timed-out reader can still complete asynchronously. Keep retries
        // independent of any partial probe owned by the previous response.
        if (output == null || output.active) return await exchange();
        return await runZoned(exchange, zoneValues: {_streamingZone: null});
      } catch (error) {
        // Match the upstream transport retry option, not HTTP status retries.
        // Policy errors, TLS failures, malformed responses and cancellation
        // must never be retried. Each attempt revalidates the network target.
        if (cancellation?.isCancelled == true) {
          throw BackendRequestAborted('朗读请求已取消');
        }
        if (attempt >= retry ||
            error is BackendRequestAborted ||
            error is! SocketException &&
                error is! TimeoutException &&
                error is! http.ClientException) {
          rethrow;
        }
        if (output != null && !await output.prepareRetry()) rethrow;
        final delay = Future<void>.delayed(
          Duration(milliseconds: 250 * (attempt + 1)),
        );
        if (cancellation == null) {
          await delay;
        } else {
          await Future.any([delay, cancellation.whenCancelled]);
          if (cancellation.isCancelled) throw BackendRequestAborted('朗读请求已取消');
        }
      }
    }
  }

  Future<_HttpBytes> _exchange({
    bool allowLocalTarget = false,
    int timeoutMs = 15000,
    int? maxBytes,
    required Uri uri,
    required String method,
    required Map<String, String> headers,
    required List<int>? body,
    required BackendRequest? cancellation,
    String streamText = '',
    Map<String, dynamic> streamOptions = const {},
    bool decodeStreaming = true,
    bool allowEmptyResponse = false,
    Future<void> Function()? beforeSend,
  }) async {
    if (uri.scheme == 'ws' || uri.scheme == 'wss') {
      return _exchangeWebSocket(
        uri: uri,
        headers: headers,
        allowLocalTarget: allowLocalTarget,
        timeoutMs: timeoutMs,
        cancellation: cancellation,
        text: streamText,
        options: streamOptions,
      );
    }
    if (cancellation?.isCancelled == true) {
      throw BackendRequestAborted('朗读请求已取消');
    }
    final timeout = Duration(milliseconds: timeoutMs);
    final addresses = await _validatedAddresses(
      uri,
      allowLocalTarget,
    ).timeout(timeout);
    if (beforeSend != null) await beforeSend();
    if (cancellation?.isCancelled == true) {
      throw BackendRequestAborted('朗读请求已取消');
    }
    final abort = Completer<void>();
    void abortNow() {
      if (!abort.isCompleted) abort.complete();
    }

    if (cancellation != null && !cancellation.register(abortNow)) {
      throw BackendRequestAborted('朗读请求已取消');
    }

    final client =
        clientFactory?.call() ?? _pinnedClient(addresses.first, timeoutMs);
    final request = http.AbortableRequest(
      method,
      uri,
      abortTrigger: abort.future,
    )..followRedirects = false;
    request.headers.addAll(headers);
    if (body != null) request.bodyBytes = body;

    try {
      final stream = await client.send(request).timeout(timeout);
      if (stream.isRedirect ||
          (stream.statusCode >= 300 && stream.statusCode < 400)) {
        throw const LegadoHttpTtsException('朗读服务返回了重定向；为保护本地网络，已拒绝跳转目标');
      }
      if (decodeStreaming &&
          stream.statusCode >= 200 &&
          stream.statusCode < 300 &&
          (_mediaType(stream.headers['content-type'] ?? '') ==
                  'text/event-stream' ||
              streamOptions['stream'] is Map)) {
        return await _readSse(
          stream,
          streamText,
          streamOptions,
          cancellation,
        ).timeout(timeout);
      }
      final limit = _isJsonType(stream.headers['content-type'] ?? '')
          ? _maxJsonBytes
          : _maxAudioBytes;
      final type = _mediaType(stream.headers['content-type'] ?? '');
      final output = _streamingOutput(cancellation);
      // Only the synthesis response is eligible. Never send subscription,
      // JSON envelope, error or redirect bodies to the audio bridge.
      final early =
          streamText.isNotEmpty &&
          output?.onEncoded != null &&
          stream.statusCode >= 200 &&
          stream.statusCode < 300 &&
          const {
            '',
            'application/octet-stream',
            'audio/mpeg',
            'audio/mp3',
            'audio/aac',
            'audio/aacp',
            'audio/ogg',
            'application/ogg',
            'audio/opus',
          }.contains(type);
      if (early) {
        _requireResponseType(
          type,
          streamOptions['responseContentType'] as String?,
        );
      }
      final bytes = await _readBounded(
        stream,
        maxBytes ?? limit,
        output: early ? output : null,
        type: type,
        allowEmpty: allowEmptyResponse,
      ).timeout(timeout);
      if (cancellation?.isCancelled == true) {
        throw BackendRequestAborted('朗读请求已取消');
      }
      return _HttpBytes(
        status: stream.statusCode,
        contentType: stream.headers['content-type'] ?? '',
        bytes: bytes,
        headers: stream.headers,
      );
    } on TimeoutException {
      abortNow();
      if (cancellation?.isCancelled == true) {
        throw BackendRequestAborted('朗读请求已取消');
      }
      rethrow;
    } catch (_) {
      abortNow();
      if (cancellation?.isCancelled == true) {
        throw BackendRequestAborted('朗读请求已取消');
      }
      rethrow;
    } finally {
      cancellation?.unregister(abortNow);
      if (clientFactory == null) client.close();
    }
  }

  http.Client _pinnedClient(InternetAddress address, int timeoutMs) {
    return io_client.IOClient(_pinnedIoClient(address, timeoutMs));
  }

  HttpClient _pinnedIoClient(InternetAddress address, int timeoutMs) {
    final client = HttpClient()
      ..connectionTimeout = Duration(milliseconds: timeoutMs)
      ..findProxy = (_) => 'DIRECT';
    client.connectionFactory = (uri, proxyHost, proxyPort) {
      if (proxyHost != null) {
        return Future<ConnectionTask<Socket>>.error(
          const LegadoHttpTtsException('代理连接不能绕过 URL 安全检查'),
        );
      }
      return Socket.startConnect(address, uri.port);
    };
    return client;
  }

  static Map<String, dynamic> _streamConfig(Object? value) {
    if (value == null) return const {};
    if (value is! Map) throw const FormatException('无效的流式朗读配置');
    return value.cast<String, dynamic>();
  }

  static String _streamAudioType(
    Map<String, dynamic> options,
    Map<String, dynamic> config,
  ) => config['pcm'] != null
      ? 'audio/wav'
      : options['audioContentType'] as String? ?? 'application/octet-stream';

  Future<_HttpBytes> _readSse(
    http.StreamedResponse response,
    String text,
    Map<String, dynamic> options,
    BackendRequest? cancellation,
  ) async {
    final config = _streamConfig(options['stream']);
    final contentType = _streamAudioType(options, config);
    _requireResponseType(
      contentType,
      options['responseContentType'] as String?,
    );
    final output = _streamingOutput(cancellation);
    final protocol = LegadoTtsStreamProtocol(
      text: text,
      config: config,
      capturePcm: output != null,
      captureEncoded: output?.onEncoded != null,
    );
    final prefix = config['dataPrefix'] as String? ?? 'data:';
    final done = config['doneData'] as String? ?? '[DONE]';
    if (prefix.isEmpty || prefix.length > 256) {
      throw const FormatException('无效的 SSE dataPrefix');
    }
    final lines = <String>[];
    var eventBytes = 0;
    Future<void> consume() async {
      if (lines.isEmpty) return;
      final data = lines.join('\n');
      lines.clear();
      eventBytes = 0;
      if (data.trim() == done) {
        protocol.finished = true;
        return;
      }
      protocol.text(data);
      await output?.drain(protocol, contentType);
    }

    Stream<List<int>> bounded() async* {
      var total = 0;
      await for (final chunk in response.stream) {
        total += chunk.length;
        if (total > 40 * 1024 * 1024) {
          throw const FormatException('SSE 响应超过大小限制');
        }
        yield chunk;
      }
    }

    await for (final line
        in utf8.decoder.bind(bounded()).transform(const LineSplitter())) {
      if (line.length > LegadoTtsStreamProtocol.maxMessageBytes) {
        throw const FormatException('SSE 消息超过大小限制');
      }
      if (line.isEmpty) {
        await consume();
        if (protocol.finished) break;
      } else if (line.startsWith(prefix)) {
        var data = line.substring(prefix.length);
        if (data.startsWith(' ')) data = data.substring(1);
        eventBytes += utf8.encode(data).length;
        if (eventBytes > LegadoTtsStreamProtocol.maxMessageBytes) {
          throw const FormatException('SSE 消息超过大小限制');
        }
        lines.add(data);
      }
    }
    if (!protocol.finished) await consume();
    if (!protocol.finished && config['finishOnEof'] == false) {
      throw const FormatException('SSE 连接在完成事件前关闭');
    }
    return _HttpBytes(
      status: response.statusCode,
      contentType: contentType,
      bytes: protocol.finishAudio(),
      speechMarks: protocol.marks.complete(),
    );
  }

  Future<_HttpBytes> _exchangeWebSocket({
    required Uri uri,
    required Map<String, String> headers,
    required bool allowLocalTarget,
    required int timeoutMs,
    required BackendRequest? cancellation,
    required String text,
    required Map<String, dynamic> options,
  }) async {
    if (uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        !const ['ws', 'wss'].contains(uri.scheme)) {
      throw const LegadoHttpTtsException('无效的 WebSocket 朗读地址');
    }
    final config = _streamConfig(options['websocket']);
    final contentType = _streamAudioType(options, config);
    _requireResponseType(
      contentType,
      options['responseContentType'] as String?,
    );
    final output = _streamingOutput(cancellation);
    final protocol = LegadoTtsStreamProtocol(
      text: text,
      config: config,
      capturePcm: output != null,
      captureEncoded: output?.onEncoded != null,
    );
    final timeout = Duration(milliseconds: timeoutMs);
    final clock = Stopwatch()..start();
    int phaseSeconds(String key, int fallback) {
      final value = config[key];
      return value is num && value > 0 ? value.toInt().clamp(1, 300) : fallback;
    }

    final connectTimeout = Duration(
      milliseconds: min(timeoutMs, phaseSeconds('connectTimeout', 15) * 1000),
    );
    final httpUri = uri.replace(
      scheme: uri.scheme == 'wss' ? 'https' : 'http',
      port: uri.hasPort
          ? uri.port
          : uri.scheme == 'wss'
          ? 443
          : 80,
    );
    HttpClient? client;
    Socket? rawSocket;
    WebSocket? socket;
    StreamIterator<dynamic>? events;
    final aborted = Completer<Never>();
    var terminated = false;
    void abort() {
      // An upgraded connection belongs to the WebSocket sink. The cancellation
      // race below will close it through the same path as a protocol failure.
      if (socket == null) client?.close(force: true);
      if (!aborted.isCompleted) {
        aborted.completeError(BackendRequestAborted('朗读请求已取消'));
      }
    }

    // Attach the race immediately so cancellation never leaves an unhandled error.
    Future<_HttpBytes> run() async {
      final addresses = await _validatedAddresses(
        httpUri,
        allowLocalTarget,
      ).timeout(connectTimeout);
      if (terminated || cancellation?.isCancelled == true) {
        throw BackendRequestAborted('朗读请求已取消');
      }
      client = _pinnedIoClient(addresses.first, connectTimeout.inMilliseconds);
      final request = await client!
          .openUrl('GET', httpUri)
          .timeout(connectTimeout);
      request.followRedirects = false;
      for (final header in headers.entries) {
        final key = header.key.toLowerCase();
        if (const [
              'host',
              'connection',
              'upgrade',
              'content-length',
              'transfer-encoding',
            ].contains(key) ||
            key.startsWith('sec-websocket-')) {
          throw const LegadoHttpTtsException('WebSocket 请求头不能覆盖握手字段');
        }
        request.headers.set(header.key, header.value);
      }
      final random = Random.secure();
      final key = base64Encode(
        List<int>.generate(16, (_) => random.nextInt(256)),
      );
      request.headers.set('Connection', 'Upgrade');
      request.headers.set('Upgrade', 'websocket');
      request.headers.set('Sec-WebSocket-Version', '13');
      request.headers.set('Sec-WebSocket-Key', key);
      final response = await request.close().timeout(connectTimeout);
      final expected = base64Encode(
        sha1
            .convert(
              utf8.encode(
                '$key'
                '258EAFA5-E914-47DA-95CA-C5AB0DC85B11',
              ),
            )
            .bytes,
      );
      if (response.statusCode != 101 ||
          response.headers.value('sec-websocket-accept') != expected ||
          response.headers.value('upgrade')?.toLowerCase() != 'websocket' ||
          !(response.headers.value('connection') ?? '')
              .toLowerCase()
              .split(',')
              .map((v) => v.trim())
              .contains('upgrade') ||
          response.headers.value('sec-websocket-extensions') != null ||
          response.headers.value('sec-websocket-protocol') != null) {
        throw const LegadoHttpTtsException('WebSocket 握手失败或返回了不受支持的升级响应');
      }
      rawSocket = await response.detachSocket();
      if (terminated || cancellation?.isCancelled == true) {
        rawSocket!.destroy();
        throw BackendRequestAborted('朗读请求已取消');
      }
      socket = WebSocket.fromUpgradedSocket(
        rawSocket!,
        serverSide: false,
        compression: CompressionOptions.compressionOff,
        maxPayloadLength: _maxAudioBytes,
      );
      events = StreamIterator<dynamic>(socket!);
      void send(List<String> messages) {
        for (final message in messages) {
          if (utf8.encode(message).length >
              LegadoTtsStreamProtocol.maxMessageBytes) {
            throw const FormatException('WebSocket 请求消息过大');
          }
          socket!.add(message);
        }
      }

      send(protocol.openMessages);
      final opened = clock.elapsedMilliseconds;
      var lastAudio = opened;
      var receivedAudio = false;
      var wireBytes = 0;
      while (!protocol.finished) {
        final phase = receivedAudio
            ? phaseSeconds('idleTimeout', 15)
            : phaseSeconds('firstAudioTimeout', 15);
        final remaining = min(
          timeoutMs - clock.elapsedMilliseconds,
          phase * 1000 - (clock.elapsedMilliseconds - lastAudio),
        );
        if (remaining <= 0) throw TimeoutException('WebSocket 朗读等待超时');
        if (!await events!.moveNext().timeout(
          Duration(milliseconds: remaining),
        )) {
          if (config['finishOnClose'] == true &&
              protocol.audioBytes > 0 &&
              socket!.closeCode == 1000) {
            break;
          }
          throw const LegadoHttpTtsException('WebSocket 连接在完成事件前关闭');
        }
        final before = protocol.audioBytes;
        final event = events!.current;
        wireBytes += event is String
            ? utf8.encode(event).length
            : event is List<int>
            ? event.length
            : 0;
        if (wireBytes > 40 * 1024 * 1024) {
          throw const FormatException('WebSocket 响应超过大小限制');
        }
        if (event is String) {
          send(protocol.text(event));
        } else if (event is List<int>) {
          protocol.binary(event);
        }
        await output?.drain(protocol, contentType);
        if (protocol.audioBytes > before) {
          receivedAudio = true;
          lastAudio = clock.elapsedMilliseconds;
        }
      }
      final grace = config['finishGrace'] is num
          ? (config['finishGrace'] as num).toInt().clamp(0, 2000)
          : 0;
      final deadline = min(timeoutMs, clock.elapsedMilliseconds + grace);
      while (grace > 0 && clock.elapsedMilliseconds < deadline) {
        final remains = deadline - clock.elapsedMilliseconds;
        bool available;
        try {
          available = await events!.moveNext().timeout(
            Duration(milliseconds: remains),
          );
        } on TimeoutException {
          break;
        }
        if (!available) break;
        final event = events!.current;
        wireBytes += event is String
            ? utf8.encode(event).length
            : event is List<int>
            ? event.length
            : 0;
        if (wireBytes > 40 * 1024 * 1024) {
          throw const FormatException('WebSocket 响应超过大小限制');
        }
        if (event is String) {
          protocol.text(event);
        } else if (event is List<int>) {
          protocol.binary(event);
        }
        await output?.drain(protocol, contentType);
      }
      return _HttpBytes(
        status: 200,
        contentType: contentType,
        bytes: protocol.finishAudio(),
        speechMarks: protocol.marks.complete(),
      );
    }

    try {
      final work = Future<_HttpBytes>.sync(run);
      final result = Future.any<_HttpBytes>([work, aborted.future]);
      if (cancellation != null && !cancellation.register(abort)) abort();
      return await result.timeout(timeout);
    } finally {
      terminated = true;
      cancellation?.unregister(abort);
      try {
        // close() writes the frame asynchronously. Destroying the raw socket
        // first can cancel the transformer while it is still emitting bytes.
        final ws = socket;
        if (ws != null) {
          try {
            await ws
                .close(WebSocketStatus.normalClosure)
                .timeout(const Duration(seconds: 1));
          } on TimeoutException {
            // A stalled peer must not block cancellation or the next sentence.
          } on IOException {
            // The peer already disconnected. Preserve the synthesis result.
          }
        }
      } finally {
        try {
          await events?.cancel();
        } finally {
          rawSocket?.destroy();
          client?.close(force: true);
        }
      }
    }
  }

  Future<LegadoHttpTtsAudio?> _parseJsonAudio({
    required Map<String, dynamic> options,
    required LegadoHttpTtsRule rule,
    required Uri ruleUri,
    required Uint8List bytes,
    required String contentType,
    required String text,
    required BackendRequest? cancellation,
  }) async {
    if (!_isJsonType(contentType) &&
        (bytes.isEmpty || (bytes.first != 0x7b && bytes.first != 0x5b))) {
      return null;
    }
    final decoded = _tryJson(bytes);
    if (decoded == null) return null;
    final path = options['audioExtract']?.toString().trim() ?? '';
    final encoding = options['audioEncoding']?.toString().toLowerCase() ?? '';
    Object? target = path.isEmpty
        ? decoded
        : LegadoTtsStreamProtocol.atPath(decoded, path);
    if (target == null) throw const FormatException('指定的音频字段不存在');
    if (encoding == 'url' && target is String) target = {'url': target};
    if (const {'text', 'utf8', 'utf-8'}.contains(encoding) &&
        target is String) {
      target = utf8.encode(target);
    }
    if (!const {
      '',
      'url',
      'base64',
      'text',
      'utf8',
      'utf-8',
    }.contains(encoding)) {
      throw const FormatException('不支持的音频字段编码');
    }
    final audio =
        (encoding == 'url' ? null : _findInlineAudio(target)) ??
        await _downloadJsonAudioUrl(
          rule: rule,
          ruleUri: ruleUri,
          decoded: target,
          cancellation: cancellation,
        );
    if (audio == null) return null;
    return LegadoHttpTtsAudio(
      bytes: audio.bytes,
      contentType: audio.contentType == 'application/octet-stream'
          ? (options['audioContentType'] ?? audio.contentType).toString()
          : audio.contentType,
      speechMarks: LegadoTtsSpeechMarks.fromResponse(text, decoded),
    );
  }

  Future<LegadoHttpTtsAudio?> _downloadJsonAudioUrl({
    required LegadoHttpTtsRule rule,
    required Uri ruleUri,
    required Object? decoded,
    required BackendRequest? cancellation,
  }) async {
    final rawUrl = _findText(decoded, const [
      'audioUrl',
      'audio_url',
      'audioURL',
      'url',
      'src',
    ]);
    if (rawUrl == null || rawUrl.trim().isEmpty) return null;
    final audioUri = ruleUri.resolve(rawUrl.trim());
    _requireSameOrigin(ruleUri, audioUri);
    final audioResponse = await _exchange(
      allowLocalTarget: rule.allowLocalTarget,
      timeoutMs: rule.timeoutMs,
      uri: audioUri,
      method: 'GET',
      headers: const {},
      body: null,
      cancellation: cancellation,
    );
    if (audioResponse.status < 200 || audioResponse.status >= 300) {
      throw LegadoHttpTtsException('语音文件请求失败（HTTP ${audioResponse.status}）');
    }
    final type = _mediaType(audioResponse.contentType);
    if (!type.startsWith('audio/') && !_looksLikeAudio(audioResponse.bytes)) {
      throw const LegadoHttpTtsException('服务返回的音频地址不是可识别的音频文件');
    }
    return LegadoHttpTtsAudio(bytes: audioResponse.bytes, contentType: type);
  }

  static Future<Uint8List> _readBounded(
    http.StreamedResponse response,
    int limit, {
    _StreamingOutput? output,
    String type = '',
    bool allowEmpty = false,
  }) async {
    final builder = BytesBuilder(copy: false);
    var size = 0;
    await for (final chunk in response.stream) {
      size += chunk.length;
      if (size > limit) {
        throw const LegadoHttpTtsException('朗读服务响应超过允许的大小限制');
      }
      builder.add(chunk);
      // A single complete response is already ready for the file decoder.
      if (output != null &&
          !(size == chunk.length && size == response.contentLength)) {
        await output.encoded(type, Uint8List.fromList(chunk));
      }
    }
    if (size == 0 && !allowEmpty) {
      throw const LegadoHttpTtsException('朗读服务返回了空响应');
    }
    return builder.takeBytes();
  }

  static Future<List<InternetAddress>> _validatedAddresses(
    Uri uri,
    bool allowLocal,
  ) async {
    final host = uri.host
        .toLowerCase()
        .replaceAll(RegExp(r'\.$'), '')
        .replaceFirst(RegExp(r'^\['), '')
        .replaceFirst(RegExp(r'\]$'), '');
    if (host.isEmpty || _metadataHosts.contains(host)) {
      throw const LegadoHttpTtsException('规则地址指向了禁止访问的元数据服务');
    }
    final literal = InternetAddress.tryParse(host);
    final addresses = literal == null
        ? await InternetAddress.lookup(host)
        : [literal];
    if (addresses.isEmpty) {
      throw const LegadoHttpTtsException('朗读服务域名没有解析到 IP 地址');
    }
    for (final rawAddress in addresses) {
      final address = _normalizeAddress(rawAddress);
      if (_isMetadataAddress(address) || _isReservedAddress(address)) {
        throw const LegadoHttpTtsException('规则地址解析到了禁止访问的特殊网络地址');
      }
      if (_isLocalAddress(address) && !allowLocal) {
        throw const LegadoHttpTtsException('规则地址属于本机或内网；请在规则中明确允许本地网络目标后重试');
      }
    }
    return addresses;
  }

  static InternetAddress _normalizeAddress(InternetAddress address) {
    final bytes = address.rawAddress;
    if (bytes.length == 16 &&
        bytes.take(10).every((value) => value == 0) &&
        bytes[10] == 0xff &&
        bytes[11] == 0xff) {
      return InternetAddress.fromRawAddress(
        bytes.sublist(12),
        type: InternetAddressType.IPv4,
      );
    }
    return address;
  }

  static bool _isLocalAddress(InternetAddress address) {
    if (address.isLoopback || address.isLinkLocal) return true;
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      final a = bytes[0], b = bytes[1];
      return a == 10 ||
          a == 127 ||
          a == 192 && b == 168 ||
          a == 172 && b >= 16 && b <= 31 ||
          a == 169 && b == 254 ||
          a == 100 && b >= 64 && b <= 127;
    }
    if (bytes.length == 16) {
      return bytes[0] & 0xfe == 0xfc;
    }
    return false;
  }

  static bool _isReservedAddress(InternetAddress address) {
    if (address == InternetAddress.anyIPv4 ||
        address == InternetAddress.anyIPv6 ||
        address.isMulticast) {
      return true;
    }
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      final a = bytes[0], b = bytes[1], c = bytes[2];
      return a == 0 ||
          a >= 224 ||
          a == 192 && b == 0 && c == 0 ||
          a == 192 && b == 0 && c == 2 ||
          a == 198 && (b == 18 || b == 19 || b == 51 && c == 100) ||
          a == 203 && b == 0 && c == 113;
    }
    return false;
  }

  static bool _isMetadataAddress(InternetAddress address) {
    final bytes = address.rawAddress;
    bool same(List<int> expected) =>
        bytes.length == expected.length &&
        List.generate(
          bytes.length,
          (i) => bytes[i] == expected[i],
        ).every((v) => v);
    return same(const [169, 254, 169, 254]) ||
        same(const [100, 100, 100, 200]) ||
        same(const [
          0xfd,
          0,
          0x0e,
          0xc2,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          2,
          0x54,
        ]);
  }

  @visibleForTesting
  static Future<void> validateNetworkTargetForTest(
    String value, {
    bool allowLocal = false,
  }) async {
    await _validatedAddresses(Uri.parse(value), allowLocal);
  }

  static void _requireSameOrigin(Uri source, Uri destination) {
    if (destination.scheme != source.scheme ||
        destination.host.toLowerCase() != source.host.toLowerCase() ||
        destination.port != source.port ||
        destination.userInfo.isNotEmpty ||
        destination.hasFragment ||
        !const {
          'http',
          'https',
          'ws',
          'wss',
        }.contains(destination.scheme.toLowerCase())) {
      throw const LegadoHttpTtsException('音频地址必须与朗读规则使用同一服务器');
    }
  }

  static bool _looksLikeAudio(Uint8List bytes) {
    if (bytes.length < 4) return false;
    bool ascii(int i, String value) =>
        bytes.length >= i + value.length &&
        List<int>.generate(
          value.length,
          (index) => bytes[i + index],
        ).every((byte) => byte >= 0) &&
        String.fromCharCodes(bytes.sublist(i, i + value.length)) == value;
    if (ascii(0, 'ID3') ||
        ascii(0, 'RIFF') && ascii(8, 'WAVE') ||
        ascii(0, 'OggS') ||
        ascii(0, 'fLaC') ||
        ascii(4, 'ftyp')) {
      return true;
    }
    return bytes[0] == 0xff && (bytes[1] & 0xe0) == 0xe0;
  }

  static Object? _tryJson(Uint8List bytes) {
    if (bytes.length > _maxJsonBytes) return null;
    try {
      return jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return null;
    }
  }

  static LegadoHttpTtsAudio? _findInlineAudio(Object? value, [int depth = 0]) {
    if (depth > 6) return null;
    if (value is String) {
      final dataMatch = RegExp(
        r'^data:(audio/[a-zA-Z0-9.+-]+);base64,([A-Za-z0-9+/=\r\n]+)$',
      ).firstMatch(value.trim());
      final rawBase64 = dataMatch?.group(2) ?? value.trim();
      if (rawBase64.length > _maxAudioBytes * 2) return null;
      try {
        final bytes = base64.decode(rawBase64.replaceAll(RegExp(r'\s'), ''));
        if (bytes.length > _maxAudioBytes || !_looksLikeAudio(bytes)) {
          return null;
        }
        return LegadoHttpTtsAudio(
          bytes: Uint8List.fromList(bytes),
          contentType: dataMatch?.group(1) ?? 'application/octet-stream',
        );
      } on FormatException {
        return null;
      }
    }
    if (value is List) {
      if (value.isNotEmpty &&
          value.length <= _maxAudioBytes &&
          value.every(
            (element) => element is int && element >= 0 && element <= 255,
          )) {
        final bytes = Uint8List.fromList(value.cast<int>());
        if (_looksLikeAudio(bytes)) {
          return LegadoHttpTtsAudio(
            bytes: bytes,
            contentType: 'application/octet-stream',
          );
        }
      }
      for (final item in value) {
        final found = _findInlineAudio(item, depth + 1);
        if (found != null) return found;
      }
    }
    if (value is Map) {
      for (final key in const [
        'audioBase64',
        'audio_base64',
        'base64',
        'audio',
        'data',
      ]) {
        final found = _findInlineAudio(value[key], depth + 1);
        if (found != null) return found;
      }
      for (final item in value.values) {
        final found = _findInlineAudio(item, depth + 1);
        if (found != null) return found;
      }
    }
    return null;
  }

  static String? _findText(Object? value, List<String> keys, [int depth = 0]) {
    if (depth > 6 || value is! Map) return null;
    for (final key in keys) {
      final item = value[key];
      if (item is String && item.trim().isNotEmpty) return item.trim();
    }
    for (final key in const ['data', 'result', 'payload']) {
      final nested = _findText(value[key], keys, depth + 1);
      if (nested != null) return nested;
    }
    return null;
  }

  static String? _safeMessage(String? value) {
    if (value == null) return null;
    final safe = value
        .replaceAll(RegExp(r'https?://\S+', caseSensitive: false), '<地址>')
        .replaceAll(
          RegExp(
            r'(token|secret|password|authorization|cookie)\s*[:=]\s*\S+',
            caseSensitive: false,
          ),
          r'$1=<已隐藏>',
        )
        .trim();
    return safe.substring(0, safe.length.clamp(0, 240));
  }

  static String _statusMessage(int status) => switch (status) {
    401 || 403 => '朗读服务拒绝访问（HTTP $status），请检查令牌或认证配置',
    404 => '朗读规则地址不存在（HTTP 404）',
    429 => '朗读服务请求过于频繁（HTTP 429），请稍后重试',
    >= 500 => '朗读服务暂时不可用（HTTP $status）',
    _ => '朗读服务请求失败（HTTP $status）',
  };

  static bool _isJsonType(String value) => value.toLowerCase().contains('json');

  static String _mediaType(String value) =>
      value.split(';').first.trim().toLowerCase();
}

const _metadataHosts = {
  'metadata',
  'metadata.google.internal',
  'metadata.google',
  'instance-data',
};

class _HttpBytes {
  const _HttpBytes({
    required this.status,
    required this.contentType,
    required this.bytes,
    this.speechMarks,
    this.headers = const {},
  });

  final int status;
  final String contentType;
  final Uint8List bytes;
  final LegadoTtsSpeechMarks? speechMarks;
  final Map<String, String> headers;
}
