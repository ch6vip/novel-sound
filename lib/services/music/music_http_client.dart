import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'music_models.dart';

class MusicHttpResponse {
  MusicHttpResponse(this.status, this.headers, this.body);
  final int status;
  final Map<String, List<String>> headers;
  final Uint8List body;

  String? header(String name) {
    final values = headers.entries
        .where((entry) => entry.key.toLowerCase() == name.toLowerCase())
        .expand((entry) => entry.value)
        .toList();
    return values.isEmpty ? null : values.last;
  }

  String text() => utf8.decode(body, allowMalformed: true);
  Map<String, dynamic> json() {
    final value = jsonDecode(text());
    if (value is! Map) {
      throw const FormatException('响应格式异常');
    }
    return value.cast<String, dynamic>();
  }
}

class _MusicCookie {
  _MusicCookie({
    required this.name,
    required this.value,
    required this.domain,
    required this.path,
    required this.hostOnly,
    required this.expiresAt,
  });
  final String name, value, domain, path;
  final bool hostOnly;
  final int expiresAt;

  bool get expired => expiresAt <= DateTime.now().millisecondsSinceEpoch;
  bool matches(Uri url) {
    final host = url.host.toLowerCase();
    final domainMatch =
        host == domain || (!hostOnly && host.endsWith('.$domain'));
    if (!domainMatch) return false;
    final requestPath = url.path.isEmpty ? '/' : url.path;
    if (path == '/') return true;
    return requestPath == path || requestPath.startsWith('$path/');
  }

  String toStringHeader() => '$name=$value';

  Map<String, Object> toJson() => {
    'name': name,
    'value': value,
    'domain': domain,
    'path': path,
    'hostOnly': hostOnly,
    'expiresAt': expiresAt,
  };

  static _MusicCookie? fromJson(Object? raw) {
    final map = MusicJson.mapOrNull(raw);
    if (map == null) return null;
    final name = map['name'];
    final value = map['value'];
    final domain = map['domain'];
    final path = map['path'];
    if (name is! String ||
        name.isEmpty ||
        value is! String ||
        domain is! String) {
      return null;
    }
    return _MusicCookie(
      name: name,
      value: value,
      domain: domain.toLowerCase(),
      path: path is String && path.startsWith('/') ? path : '/',
      hostOnly: map['hostOnly'] != false,
      expiresAt: MusicJson.intOr(map['expiresAt'], 0),
    );
  }
}

/// Dedicated HTTP client for music accounts. Requests never enter the
/// book-source cookie jar or the app network log.
class MusicHttpClient {
  MusicHttpClient(
    this.platform,
    this.allowedDomains, {
    this.allowLoopbackHttp = false,
  }) {
    _client.connectionTimeout = const Duration(seconds: 15);
  }

  final MusicPlatform platform;
  final Set<String> allowedDomains;
  final bool allowLoopbackHttp;
  final HttpClient _client = HttpClient()..userAgent = null;
  final List<_MusicCookie> _cookies = [];
  bool _closed = false;
  static const maxBody = 8 * 1024 * 1024;

  bool get closed => _closed;

  Future<MusicHttpResponse> get(
    String url, {
    Map<String, String> headers = const {},
    bool followRedirects = true,
  }) => _request(
    url,
    method: 'GET',
    headers: headers,
    followRedirects: followRedirects,
  );

  Future<MusicHttpResponse> postForm(
    String url,
    Map<String, String> fields, {
    Map<String, String> headers = const {},
    bool followRedirects = true,
  }) => _request(
    url,
    method: 'POST',
    headers: {
      'Content-Type': 'application/x-www-form-urlencoded; charset=utf-8',
      ...headers,
    },
    body: utf8.encode(Uri(queryParameters: fields).query),
    followRedirects: followRedirects,
  );

  Future<MusicHttpResponse> postJson(
    String url,
    Object body, {
    Map<String, String> headers = const {},
    bool followRedirects = true,
  }) => _request(
    url,
    method: 'POST',
    headers: {'Content-Type': 'application/json; charset=utf-8', ...headers},
    body: utf8.encode(jsonEncode(body)),
    followRedirects: followRedirects,
  );

  Future<MusicHttpResponse> _request(
    String url, {
    required String method,
    Map<String, String> headers = const {},
    List<int>? body,
    required bool followRedirects,
  }) async {
    if (_closed) throw const MusicCancelled('音乐登录已结束');
    final initial = Uri.tryParse(url);
    if (initial == null) {
      throw MusicProviderException('${platform.label}请求地址无效');
    }
    Uri uri = initial;
    var requestMethod = method;
    var requestBody = body;
    final requestHeaders = Map<String, String>.of(headers);
    try {
      for (var redirects = 0; ; redirects++) {
        if (_closed) throw const MusicCancelled('音乐登录已结束');
        _checkUrl(uri);
        final mergedHeaders = <String, String>{};
        requestHeaders.forEach((key, value) {
          if (key.toLowerCase() != 'cookie') mergedHeaders[key] = value;
        });
        final explicitCookie = requestHeaders.entries
            .where((entry) => entry.key.toLowerCase() == 'cookie')
            .map((entry) => entry.value)
            .join('; ');
        final cookieHeader = _mergedCookieHeader(uri, explicitCookie);
        if (cookieHeader.isNotEmpty) mergedHeaders['Cookie'] = cookieHeader;
        final request = await _client
            .openUrl(requestMethod, uri)
            .timeout(const Duration(seconds: 15));
        // Every hop goes through the same origin and credential checks.
        request.followRedirects = false;
        request.persistentConnection = true;
        mergedHeaders.forEach(request.headers.set);
        if (requestBody != null) {
          request.contentLength = requestBody.length;
          request.add(requestBody);
        }
        final response = await request.close().timeout(
          const Duration(seconds: 30),
        );
        _receiveCookies(response, uri);
        final builder = BytesBuilder(copy: false);
        await for (final chunk in response.timeout(
          const Duration(seconds: 30),
        )) {
          builder.add(chunk);
          if (builder.length > maxBody) {
            throw const FormatException('body size');
          }
        }
        if (_closed) throw const MusicCancelled('音乐登录已结束');
        final location = response.headers.value(HttpHeaders.locationHeader);
        final redirectable =
            requestMethod == 'GET' ||
            requestMethod == 'HEAD' ||
            requestMethod == 'POST' &&
                response.statusCode == HttpStatus.seeOther;
        if (followRedirects &&
            redirectable &&
            location != null &&
            const {
              HttpStatus.movedPermanently,
              HttpStatus.found,
              HttpStatus.seeOther,
              HttpStatus.temporaryRedirect,
              HttpStatus.permanentRedirect,
            }.contains(response.statusCode)) {
          if (redirects >= 5) {
            throw MusicProviderException('${platform.label}重定向次数过多');
          }
          final next = uri.resolve(location);
          _checkUrl(next);
          if (uri.origin != next.origin) {
            // Rebuild target-scoped jar cookies below. Explicit credentials and
            // custom API headers are never forwarded to a different origin.
            requestHeaders.removeWhere(
              (name, _) => !const {
                'accept',
                'accept-encoding',
                'accept-language',
                'user-agent',
                'referer',
                'origin',
              }.contains(name.toLowerCase()),
            );
          }
          if (response.statusCode == HttpStatus.seeOther &&
              requestMethod == 'POST') {
            requestMethod = 'GET';
            requestBody = null;
            requestHeaders.removeWhere(
              (name, _) => const {
                'content-type',
                'content-length',
                'transfer-encoding',
              }.contains(name.toLowerCase()),
            );
          }
          uri = next;
          continue;
        }
        final headerMap = <String, List<String>>{};
        response.headers.forEach((name, values) {
          headerMap[name.toLowerCase()] = values;
        });
        final result = MusicHttpResponse(
          response.statusCode,
          headerMap,
          builder.takeBytes(),
        );
        if (response.statusCode < 200 || response.statusCode > 399) {
          throw MusicProviderException(
            '${platform.label}请求失败（${response.statusCode}）',
            response.statusCode,
          );
        }
        return result;
      }
    } on MusicProviderException {
      rethrow;
    } on MusicCancelled {
      rethrow;
    } on TimeoutException {
      throw MusicProviderException('${platform.label}网络请求超时，请稍后重试');
    } catch (_) {
      throw MusicProviderException('${platform.label}网络请求失败，请稍后重试');
    }
  }

  void _checkUrl(Uri url) {
    final host = url.host.toLowerCase();
    final domainAllowed = allowedDomains.any(
      (domain) => host == domain || host.endsWith('.$domain'),
    );
    if (!domainAllowed || url.userInfo.isNotEmpty) {
      throw MusicProviderException('${platform.label}请求地址无效');
    }
    if (url.scheme == 'https' && url.port == 443) return;
    if (allowLoopbackHttp &&
        url.scheme == 'http' &&
        (host == '127.0.0.1' || host == 'localhost')) {
      return;
    }
    throw MusicProviderException('${platform.label}请求地址无效');
  }

  void _receiveCookies(HttpClientResponse response, Uri requestUri) {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final raw in response.headers['set-cookie'] ?? const <String>[]) {
      final cookie = _parseCookie(raw, requestUri, now);
      if (cookie == null) continue;
      _cookies.removeWhere(
        (item) =>
            item.name == cookie.name &&
            item.domain == cookie.domain &&
            item.path == cookie.path,
      );
      if (!cookie.expired) _cookies.add(cookie);
    }
  }

  _MusicCookie? _parseCookie(String raw, Uri requestUri, int now) {
    final parts = raw.split(';').map((part) => part.trim()).toList();
    if (parts.isEmpty) return null;
    final pair = parts.first;
    final split = pair.indexOf('=');
    if (split <= 0) return null;
    final name = pair.substring(0, split).trim();
    final value = pair.substring(split + 1).trim();
    if (name.isEmpty) return null;
    var domain = requestUri.host.toLowerCase();
    var hostOnly = true;
    final requestPath = requestUri.path;
    final lastSlash = requestPath.lastIndexOf('/');
    var path = lastSlash > 0 ? requestPath.substring(0, lastSlash) : '/';
    var expiresAt = 253402300799999;
    for (final attribute in parts.skip(1)) {
      final index = attribute.indexOf('=');
      final key = (index < 0 ? attribute : attribute.substring(0, index))
          .trim()
          .toLowerCase();
      final attrValue = index < 0 ? '' : attribute.substring(index + 1).trim();
      if (key == 'domain' && attrValue.isNotEmpty) {
        domain = attrValue.replaceFirst(RegExp(r'^\.'), '').toLowerCase();
        hostOnly = false;
      } else if (key == 'path' && attrValue.startsWith('/')) {
        path = attrValue;
      } else if (key == 'max-age') {
        final seconds = int.tryParse(attrValue);
        if (seconds != null) expiresAt = now + seconds * 1000;
      } else if (key == 'expires') {
        try {
          expiresAt = HttpDate.parse(attrValue).millisecondsSinceEpoch;
        } catch (_) {
          // Keep the default session lifetime for malformed dates.
        }
      }
    }
    if (!hostOnly) {
      final host = requestUri.host.toLowerCase();
      if (host != domain && !host.endsWith('.$domain')) return null;
      // Reject public suffixes or superdomains outside this platform's scope.
      if (!allowedDomains.any(
        (allowed) => domain == allowed || domain.endsWith('.$allowed'),
      )) {
        return null;
      }
    }
    return _MusicCookie(
      name: name,
      value: value,
      domain: domain,
      path: path,
      hostOnly: hostOnly,
      expiresAt: expiresAt,
    );
  }

  String _mergedCookieHeader(Uri url, String explicit) {
    final merged = <String, String>{};
    final now = DateTime.now().millisecondsSinceEpoch;
    _cookies.removeWhere((cookie) => cookie.expiresAt <= now);
    for (final cookie in _cookies) {
      if (cookie.matches(url)) merged[cookie.name] = cookie.value;
    }
    for (final item in explicit.split(';')) {
      final split = item.indexOf('=');
      if (split <= 0) continue;
      merged[item.substring(0, split).trim()] = item
          .substring(split + 1)
          .trim();
    }
    return merged.entries
        .map((entry) => '${entry.key}=${entry.value}')
        .join('; ');
  }

  String cookie(String name, {String? host}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final cookie in _cookies.reversed) {
      if (cookie.name != name || cookie.expiresAt <= now) continue;
      if (host == null) return cookie.value;
      final target = host.toLowerCase();
      if (target == cookie.domain || target.endsWith('.${cookie.domain}')) {
        return cookie.value;
      }
    }
    return '';
  }

  void clearCookies() => _cookies.clear();

  List<Map<String, Object>> snapshotCookies() {
    final now = DateTime.now().millisecondsSinceEpoch;
    return [
      for (final cookie in _cookies)
        if (cookie.expiresAt > now) cookie.toJson(),
    ];
  }

  void restoreCookies(Object? saved) {
    if (_closed) return;
    _cookies.clear();
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final item in MusicJson.list(saved)) {
      final cookie = _MusicCookie.fromJson(item);
      if (cookie == null || cookie.expired || cookie.expiresAt <= now) continue;
      final host = cookie.domain;
      final validHost = allowedDomains.any(
        (domain) => host == domain || host.endsWith('.$domain'),
      );
      if (!validHost) continue;
      _cookies.add(cookie);
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _cookies.clear();
    _client.close(force: true);
  }
}
