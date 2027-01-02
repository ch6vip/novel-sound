import 'dart:convert';
import 'dart:typed_data';

import 'package:fqapp/services/music/music_http_client.dart';
import 'package:fqapp/services/music/music_models.dart';

class FakeMusicRequest {
  FakeMusicRequest({
    required this.method,
    required this.url,
    this.headers = const {},
    this.fields,
    this.body,
  });
  final String method, url;
  final Map<String, String> headers;
  final Map<String, String>? fields;
  final Object? body;
}

typedef FakeMusicHandler =
    Future<MusicHttpResponse> Function(FakeMusicRequest request);

MusicHttpResponse fakeJson(
  Object body, {
  int status = 200,
  Map<String, List<String>> headers = const {},
}) => MusicHttpResponse(
  status,
  headers,
  Uint8List.fromList(utf8.encode(jsonEncode(body))),
);

MusicHttpResponse fakeBytes(
  List<int> bytes, {
  int status = 200,
  Map<String, List<String>> headers = const {},
}) => MusicHttpResponse(status, headers, Uint8List.fromList(bytes));

/// In-memory transport used by provider tests. It keeps the same cookie
/// snapshot/restore contract as the real HTTP client and routes requests by
/// their original platform URL.
class FakeMusicHttpClient extends MusicHttpClient {
  FakeMusicHttpClient({required MusicPlatform platform, required this.handler})
    : super(platform, const {
        '163.com',
        '126.net',
        '127.net',
        '163yun.com',
        'qq.com',
        'tencentmusic.com',
        'open.weixin.qq.com',
        'lp.open.weixin.qq.com',
      });

  final FakeMusicHandler handler;
  final List<Map<String, Object>> _cookies = [];
  bool _fakeClosed = false;

  @override
  bool get closed => _fakeClosed;

  Future<MusicHttpResponse> _dispatch(
    String method,
    String url, {
    Map<String, String> headers = const {},
    Map<String, String>? fields,
    Object? body,
  }) async {
    if (_fakeClosed) throw const MusicCancelled('音乐登录已结束');
    final uri = Uri.parse(url);
    final response = await handler(
      FakeMusicRequest(
        method: method,
        url: url,
        headers: _mergedHeaders(uri, headers),
        fields: fields,
        body: body,
      ),
    );
    for (final raw in response.headers['set-cookie'] ?? const <String>[]) {
      _storeCookie(raw, uri);
    }
    return response;
  }

  Map<String, String> _mergedHeaders(Uri uri, Map<String, String> headers) {
    final merged = <String, String>{};
    headers.forEach((key, value) {
      if (key.toLowerCase() != 'cookie') merged[key] = value;
    });
    final cookies = <String, String>{};
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final cookie in _cookies) {
      if ((cookie['expiresAt'] as int) <= now) continue;
      final domain = cookie['domain'] as String;
      final hostOnly = cookie['hostOnly'] != false;
      final host = uri.host;
      if (hostOnly) {
        if (host != domain) continue;
      } else if (host != domain && !host.endsWith('.$domain')) {
        continue;
      }
      cookies[cookie['name'] as String] = cookie['value'] as String;
    }
    final explicit = headers.entries
        .where((entry) => entry.key.toLowerCase() == 'cookie')
        .map((entry) => entry.value)
        .join('; ');
    for (final item in explicit.split(';')) {
      final split = item.indexOf('=');
      if (split <= 0) continue;
      cookies[item.substring(0, split).trim()] = item
          .substring(split + 1)
          .trim();
    }
    if (cookies.isNotEmpty) {
      merged['Cookie'] = cookies.entries
          .map((entry) => '${entry.key}=${entry.value}')
          .join('; ');
    }
    return merged;
  }

  void _storeCookie(String raw, Uri requestUri) {
    final parts = raw.split(';').map((part) => part.trim()).toList();
    if (parts.isEmpty) return;
    final pair = parts.first;
    final split = pair.indexOf('=');
    if (split <= 0) return;
    final name = pair.substring(0, split).trim();
    final value = pair.substring(split + 1).trim();
    var domain = requestUri.host;
    var hostOnly = true;
    var path = '/';
    var expiresAt = 253402300799999;
    for (final attribute in parts.skip(1)) {
      final index = attribute.indexOf('=');
      final key = (index < 0 ? attribute : attribute.substring(0, index))
          .trim()
          .toLowerCase();
      final attr = index < 0 ? '' : attribute.substring(index + 1).trim();
      if (key == 'domain' && attr.isNotEmpty) {
        domain = attr.replaceFirst(RegExp(r'^\.'), '').toLowerCase();
        hostOnly = false;
      } else if (key == 'path' && attr.startsWith('/')) {
        path = attr;
      } else if (key == 'max-age') {
        final seconds = int.tryParse(attr);
        if (seconds != null) {
          expiresAt = DateTime.now().millisecondsSinceEpoch + seconds * 1000;
        }
      }
    }
    _cookies.removeWhere(
      (cookie) =>
          cookie['name'] == name &&
          cookie['domain'] == domain &&
          cookie['path'] == path,
    );
    _cookies.add({
      'name': name,
      'value': value,
      'domain': domain,
      'path': path,
      'hostOnly': hostOnly,
      'expiresAt': expiresAt,
    });
  }

  @override
  Future<MusicHttpResponse> get(
    String url, {
    Map<String, String> headers = const {},
    bool followRedirects = true,
  }) => _dispatch('GET', url, headers: headers);

  @override
  Future<MusicHttpResponse> postForm(
    String url,
    Map<String, String> fields, {
    Map<String, String> headers = const {},
    bool followRedirects = true,
  }) => _dispatch('POST', url, headers: headers, fields: fields);

  @override
  Future<MusicHttpResponse> postJson(
    String url,
    Object body, {
    Map<String, String> headers = const {},
    bool followRedirects = true,
  }) => _dispatch('POST', url, headers: headers, body: body);

  @override
  String cookie(String name, {String? host}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final cookie in _cookies.reversed) {
      if (cookie['name'] != name) continue;
      if ((cookie['expiresAt'] as int) <= now) continue;
      if (host != null) {
        final domain = cookie['domain'] as String;
        final target = host.toLowerCase();
        if (target != domain && !target.endsWith('.$domain')) continue;
      }
      return cookie['value'] as String;
    }
    return '';
  }

  @override
  void clearCookies() => _cookies.clear();

  @override
  List<Map<String, Object>> snapshotCookies() {
    final now = DateTime.now().millisecondsSinceEpoch;
    return [
      for (final cookie in _cookies)
        if ((cookie['expiresAt'] as int) > now) Map<String, Object>.of(cookie),
    ];
  }

  @override
  void restoreCookies(Object? saved) {
    _cookies.clear();
    for (final item in MusicJson.list(saved)) {
      final map = MusicJson.mapOrNull(item);
      if (map == null) continue;
      final name = map['name'];
      final value = map['value'];
      final domain = map['domain'];
      if (name is! String || value is! String || domain is! String) continue;
      _cookies.add({
        'name': name,
        'value': value,
        'domain': domain,
        'path': map['path'] is String ? map['path'] as String : '/',
        'hostOnly': map['hostOnly'] != false,
        'expiresAt': map['expiresAt'] is int
            ? map['expiresAt'] as int
            : 253402300799999,
      });
    }
  }

  @override
  void close() {
    _fakeClosed = true;
    _cookies.clear();
  }
}
