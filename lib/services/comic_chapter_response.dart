/// Cores can wrap an upstream rejection in HTTP 500. Older bridges can
/// return business codes directly inside a 200 envelope. Only inspect known
/// response wrappers, never arbitrary chapter data or signed URL text.
class ComicRejection {
  const ComicRejection(this.code, {this.explicit = false});

  final int? code;
  final bool explicit;

  /// A generic gateway code may still be a local transport failure.
  bool get definitive => explicit || const {110, 401, 403, 429}.contains(code);

  // Older Rust cores wrap chapter HTTP failures in the error field of a
  // local 500 response. Match the complete error only: device registration
  // failures can also contain HTTP status text and must remain retryable.
  static final _legacyAuthFailure = RegExp(
    r'^(?:(?:device request failed after [1-9][0-9]* retries: )?device failed: )?HTTP (401|403)$',
  );

  static ComicRejection? fromEnvelope(Object? value) {
    var node = value;
    int? code;
    int? rejectionCode;
    var explicit = false;
    for (var depth = 0; depth < 8 && node is Map; depth++) {
      for (final envelope in [node, node['BaseResp'], node['base_resp']]) {
        if (envelope is! Map) continue;
        for (final key in ['code', 'Code', 'StatusCode', 'status_code']) {
          final raw = envelope[key];
          final number = raw is int
              ? raw
              : raw is String
              ? int.tryParse(raw.trim())
              : null;
          if (number == null || number == 0 || number == 200) continue;
          if (number == 110) return const ComicRejection(110);
          // A gateway's outer 500 must not hide a nested permission or
          // rate-limit decision and trigger another request on a new route.
          if (const {401, 403, 429}.contains(number)) rejectionCode ??= number;
          code ??= number;
        }
      }
      final error = node['error'];
      if (error is String && node['success'] != true) {
        if (error == 'HTTP 429') {
          rejectionCode ??= 429;
        } else {
          final match = _legacyAuthFailure.firstMatch(error);
          if (match != null) rejectionCode ??= int.parse(match[1]!);
        }
      }
      for (final message in [node['error'], node['message']]) {
        const prefix = 'manga chapter: upstream rejected request';
        if (message is! String || !message.startsWith(prefix)) continue;
        for (final known in const [110, 401, 403, 429]) {
          if (!message.startsWith('$prefix (code=$known)')) continue;
          if (known == 110) return const ComicRejection(110);
          rejectionCode ??= known;
          break;
        }
        explicit = true;
      }
      node = node['data'];
    }
    if (rejectionCode != null) return ComicRejection(rejectionCode);
    return explicit || code != null
        ? ComicRejection(code, explicit: explicit)
        : null;
  }
}
