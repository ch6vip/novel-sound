import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:js_interpreter/js_interpreter.dart';
import 'package:pointycastle/export.dart' as pc;

import '../models/legado_book_source.dart';
import 'legado_http_client.dart';
import 'legado_source_store.dart';

/// Callback wired by [LegadoRuleEngine] so JS rules can call `java.getString`,
/// `java.getStringList`, and `java.getElements` against the active document.
typedef LegadoRuleQueryString =
    String Function(String rule, String content, String baseUrl, bool isUrl);
typedef LegadoRuleQueryList =
    List<String> Function(
      String rule,
      String content,
      String baseUrl,
      bool isUrl,
    );

/// Mutable execution context shared across chained rules & JS invocations
/// during a single search / explore / bookInfo / toc / content flow.
class LegadoJsContext {
  LegadoJsContext({
    required this.source,
    required this.baseUrl,
    this.result = '',
    this.key = '',
    this.page = 1,
    this.content = '',
    Map<String, String>? variables,
    Map<String, dynamic>? book,
    Map<String, dynamic>? chapter,
  }) : variables = variables ?? <String, String>{},
       book = book ?? <String, dynamic>{},
       chapter = chapter ?? <String, dynamic>{};

  final LegadoBookSource source;
  String baseUrl;
  dynamic result;
  String key;
  int page;
  String content;
  final Map<String, String> variables;
  final Map<String, dynamic> book;
  final Map<String, dynamic> chapter;
  final List<String> logs = <String>[];
}

/// Full-capability Legado JavaScript execution engine built on pure-Dart
/// `js_interpreter` (ES6+), implementing Legado's `java.*`, `cookie.*`,
/// `cache.*`, `source.*`, `book.*`, and `chapter.*` host APIs with no sandbox
/// restrictions.
class LegadoJsEngine {
  LegadoJsEngine({
    required LegadoHttpClient httpClient,
    LegadoSourceStore? store,
    LegadoRuleQueryString? queryString,
    LegadoRuleQueryList? queryList,
  }) : _http = httpClient,
       _store = store ?? LegadoSourceStore.instance {
    _queryString = queryString;
    _queryList = queryList;
  }

  final LegadoHttpClient _http;
  final LegadoSourceStore _store;
  LegadoRuleQueryString? _queryString;
  LegadoRuleQueryList? _queryList;

  static final Map<String, ({String value, int? expiresAtMs})> _memCache = {};

  void attachRuleCallbacks({
    required LegadoRuleQueryString queryString,
    required LegadoRuleQueryList queryList,
  }) {
    _queryString = queryString;
    _queryList = queryList;
  }

  /// Lift Legado's synchronous network calls (`java.ajax`, `java.ajaxAll`,
  /// `java.connect`, `java.get`, `java.post`, `java.head`, `java.webView`) into
  /// `await __legadoAsync...` inside an async IIFE so community JS rules run
  /// identically without requiring authors to add `await`.
  static String liftAsyncHostCalls(String code) {
    final hasNetCall = RegExp(
      r'\bjava\.(ajax|ajaxAll|connect|get|post|head|webView)\s*\(',
    ).hasMatch(code);
    if (!hasNetCall) return code;

    var rewritten = code;
    // Do not double-await calls already preceded by `await`.
    rewritten = rewritten.replaceAllMapped(
      RegExp(
        r'(?<!await\s)\bjava\.(ajax|ajaxAll|connect|post|head|webView)\s*\(',
      ),
      (m) => 'await java.${m.group(1)}(',
    );
    // `java.get(url, headers)` (2 args) or `java.get("http...")` is network;
    // `java.get("varKey")` (1 non-URL arg) is variable lookup — keep sync!
    rewritten = rewritten.replaceAllMapped(
      RegExp(r'(?<!await\s)\bjava\.get\s*\(([^()]+)\)'),
      (m) {
        final args = m.group(1) ?? '';
        final looksNetwork =
            args.contains(',') ||
            args.contains('http://') ||
            args.contains('https://');
        if (looksNetwork) {
          return 'await java.__httpGet($args)';
        }
        return m.group(0)!;
      },
    );
    // Promote any declared helper function whose body now contains `await`.
    rewritten = rewritten.replaceAllMapped(
      RegExp(r'(?<!async\s)\bfunction\s+([a-zA-Z_$][\w$]*)\s*\(([^)]*)\)\s*\{'),
      (m) => 'async function ${m.group(1)}(${m.group(2)}) {',
    );
    return rewritten;
  }

  /// Wrap arbitrary Legado JS snippet (which commonly ends with a bare
  /// expression like `JSON.stringify(obj)` or `result.replace(...)` without an
  /// explicit `return`) so the final expression value is returned cleanly.
  static String _wrapForAsyncReturn(String script) {
    final trimmed = script.trim();
    if (trimmed.isEmpty) return '(async () => "")()';
    // Split statements conservatively; if the script already contains a top-level
    // `return `, wrap directly in async IIFE.
    if (RegExp(r'(^|[;\n])\s*return\b').hasMatch(trimmed)) {
      return '(async () => {\n$trimmed\n})()';
    }
    // Check last non-empty line to return its expression value when appropriate.
    final lines = trimmed
        .split('\n')
        .map((l) => l.trimRight())
        .where((l) => l.trim().isNotEmpty && !l.trimLeft().startsWith('//'))
        .toList();
    if (lines.isEmpty) return '(async () => "")()';
    final last = lines.last.trim();
    final isControl =
        last.startsWith('var ') ||
        last.startsWith('let ') ||
        last.startsWith('const ') ||
        last.startsWith('if ') ||
        last.startsWith('if(') ||
        last.startsWith('for ') ||
        last.startsWith('for(') ||
        last.startsWith('while ') ||
        last.startsWith('while(') ||
        last.startsWith('function ') ||
        last.startsWith('async function ') ||
        last.startsWith('try') ||
        last.endsWith('}');
    if (isControl) {
      return '(async () => {\n$trimmed\n})()';
    }
    final expr = last.endsWith(';')
        ? last.substring(0, last.length - 1).trimRight()
        : last;
    final prefix = lines.length > 1
        ? '${lines.sublist(0, lines.length - 1).join('\n')}\n'
        : '';
    return '(async () => {\n${prefix}return ($expr);\n})()';
  }

  /// Execute a Legado JS snippet against [ctx] and return the resulting value.
  Future<dynamic> eval(String rawCode, LegadoJsContext ctx) async {
    final code = rawCode.trim();
    if (code.isEmpty) return ctx.result;

    await _store.hydrateSourceSession(ctx.source.sourceKey);

    final interpreter = JSInterpreter();
    _registerHostChannels(interpreter, ctx);

    // Bootstrap Legado globals (`java`, `cookie`, `cache`, `source`, `book`,
    // `chapter`, `result`, `baseUrl`, `key`, `page`) and optional `jsLib`.
    interpreter.setGlobal('result', ctx.result);
    interpreter.setGlobal(
      'src',
      ctx.content.isNotEmpty ? ctx.content : ctx.result,
    );
    interpreter.setGlobal('baseUrl', ctx.baseUrl);
    interpreter.setGlobal('key', ctx.key);
    interpreter.setGlobal('page', ctx.page);

    interpreter.eval(_legadoBootstrapJs);

    if (ctx.source.jsLib.trim().isNotEmpty) {
      try {
        interpreter.eval(ctx.source.jsLib);
      } catch (e) {
        ctx.logs.add('[jsLib error] $e');
      }
    }

    final lifted = liftAsyncHostCalls(code);
    final usesAsync =
        lifted.contains('await ') ||
        code.contains('sendMessageAsync') ||
        code.contains('async ');

    dynamic out;
    if (usesAsync) {
      final wrapped = _wrapForAsyncReturn(lifted);
      final jsVal = await interpreter.evalAsync(wrapped);
      out = _jsToDart(jsVal);
    } else {
      final jsVal = interpreter.eval(code);
      out = _jsToDart(jsVal);
    }

    // Sync mutated globals back to context.
    final updatedBase = interpreter.getGlobal('baseUrl');
    if (updatedBase is String && updatedBase.isNotEmpty) {
      ctx.baseUrl = updatedBase;
    } else if (updatedBase is JSValue &&
        !updatedBase.isUndefined &&
        !updatedBase.isNull) {
      ctx.baseUrl = updatedBase.toString();
    }
    return out;
  }

  dynamic _jsToDart(JSValue? val) {
    if (val == null || val.isUndefined || val.isNull) return null;
    if (val.isPrimitive) return val.primitiveValue;
    if (val is JSArray) {
      return val.elements.map(_jsToDart).toList(growable: false);
    }
    if (val is JSObject) {
      final map = <String, dynamic>{};
      for (final key in val.getPropertyNames()) {
        map[key] = _jsToDart(val.getProperty(key));
      }
      return map;
    }
    return val.toString();
  }

  void _registerHostChannels(JSInterpreter interpreter, LegadoJsContext ctx) {
    final sourceKey = ctx.source.sourceKey;
    final srcHeaders = LegadoHttpClient.parseHeaderString(ctx.source.header);

    // ── Async network channels ───────────────────────────────────────────────
    interpreter.onMessage('legado_ajax', (dynamic msg) async {
      final urlExpr = (msg is List ? msg.first : msg).toString();
      final spec = LegadoHttpClient.buildRequestSpec(
        urlExpr,
        baseUrl: ctx.baseUrl,
        key: ctx.key,
        page: ctx.page,
        variables: ctx.variables,
        sourceHeaders: srcHeaders,
      );
      final resp = await _http.send(spec, source: ctx.source);
      return resp.body;
    });

    interpreter.onMessage('legado_ajax_all', (dynamic msg) async {
      final urls = (msg is List ? msg : [msg])
          .map((e) => e.toString())
          .toList();
      final results = <Map<String, dynamic>>[];
      for (final u in urls) {
        final spec = LegadoHttpClient.buildRequestSpec(
          u,
          baseUrl: ctx.baseUrl,
          key: ctx.key,
          page: ctx.page,
          variables: ctx.variables,
          sourceHeaders: srcHeaders,
        );
        final resp = await _http.send(spec, source: ctx.source);
        results.add({
          'url': resp.url,
          'code': resp.statusCode,
          'body': resp.body,
          'headers': resp.headers,
        });
      }
      return results;
    });

    interpreter.onMessage('legado_connect', (dynamic msg) async {
      final args = msg is List ? msg : [msg];
      final urlExpr = args.isNotEmpty ? args[0].toString() : '';
      final extraHeaders = args.length > 1 && args[1] != null
          ? _coerceHeaderMap(args[1])
          : const <String, String>{};
      final spec = LegadoHttpClient.buildRequestSpec(
        urlExpr,
        baseUrl: ctx.baseUrl,
        key: ctx.key,
        page: ctx.page,
        variables: ctx.variables,
        sourceHeaders: {...srcHeaders, ...extraHeaders},
      );
      final resp = await _http.send(spec, source: ctx.source);
      return {
        'url': resp.url,
        'code': resp.statusCode,
        'body': resp.body,
        'headers': resp.headers,
      };
    });

    interpreter.onMessage('legado_post', (dynamic msg) async {
      final args = msg is List ? msg : [msg];
      final url = args.isNotEmpty ? args[0].toString() : '';
      final body = args.length > 1 && args[1] != null ? args[1].toString() : '';
      final extraHeaders = args.length > 2 && args[2] != null
          ? _coerceHeaderMap(args[2])
          : const <String, String>{};
      final resolved = LegadoHttpClient.resolveUrl(ctx.baseUrl, url);
      final spec = LegadoRequestSpec(
        url: resolved,
        method: 'POST',
        body: body,
        headers: {
          'User-Agent': LegadoHttpClient.defaultUserAgent,
          ...srcHeaders,
          ...extraHeaders,
        },
      );
      final resp = await _http.send(spec, source: ctx.source);
      return {
        'url': resp.url,
        'code': resp.statusCode,
        'body': resp.body,
        'headers': resp.headers,
      };
    });

    interpreter.onMessage('legado_head', (dynamic msg) async {
      final args = msg is List ? msg : [msg];
      final url = args.isNotEmpty ? args[0].toString() : '';
      final extraHeaders = args.length > 1 && args[1] != null
          ? _coerceHeaderMap(args[1])
          : const <String, String>{};
      final resolved = LegadoHttpClient.resolveUrl(ctx.baseUrl, url);
      final spec = LegadoRequestSpec(
        url: resolved,
        method: 'HEAD',
        headers: {
          'User-Agent': LegadoHttpClient.defaultUserAgent,
          ...srcHeaders,
          ...extraHeaders,
        },
      );
      final resp = await _http.send(spec, source: ctx.source);
      return {
        'url': resp.url,
        'code': resp.statusCode,
        'body': resp.body,
        'headers': resp.headers,
      };
    });

    // ── Synchronous parsing & variable channels ──────────────────────────────
    interpreter.onMessage('legado_put_var', (dynamic msg) {
      final args = msg as List;
      final k = args[0].toString();
      final v = args.length > 1 && args[1] != null ? args[1].toString() : '';
      ctx.variables[k] = v;
      return v;
    });

    interpreter.onMessage('legado_get_var', (dynamic msg) {
      final k = (msg is List ? msg[0] : msg).toString();
      return ctx.variables[k] ?? '';
    });

    interpreter.onMessage('legado_set_content', (dynamic msg) {
      final args = msg is List ? msg : [msg];
      ctx.content = args.isNotEmpty && args[0] != null
          ? args[0].toString()
          : '';
      if (args.length > 1 && args[1] != null && args[1].toString().isNotEmpty) {
        ctx.baseUrl = args[1].toString();
      }
      return true;
    });

    interpreter.onMessage('legado_get_string', (dynamic msg) {
      final args = msg as List;
      final rule = args[0].toString();
      final isUrl = args.length > 1 && args[1] == true;
      final doc = ctx.content.isNotEmpty
          ? ctx.content
          : (ctx.result?.toString() ?? '');
      return _queryString?.call(rule, doc, ctx.baseUrl, isUrl) ?? '';
    });

    interpreter.onMessage('legado_get_string_list', (dynamic msg) {
      final args = msg as List;
      final rule = args[0].toString();
      final isUrl = args.length > 1 && args[1] == true;
      final doc = ctx.content.isNotEmpty
          ? ctx.content
          : (ctx.result?.toString() ?? '');
      return _queryList?.call(rule, doc, ctx.baseUrl, isUrl) ?? const [];
    });

    // ── Crypto & encoding channels ───────────────────────────────────────────
    interpreter.onMessage('legado_base64_encode', (dynamic msg) {
      final s = (msg is List ? msg[0] : msg).toString();
      return base64Encode(utf8.encode(s));
    });

    interpreter.onMessage('legado_base64_decode', (dynamic msg) {
      final s = (msg is List ? msg[0] : msg).toString().trim();
      final padded = base64.normalize(s.replaceAll(RegExp(r'\s+'), ''));
      final bytes = base64Decode(padded);
      return utf8.decode(bytes, allowMalformed: true);
    });

    interpreter.onMessage('legado_hex_decode', (dynamic msg) {
      final hex = (msg is List ? msg[0] : msg).toString().replaceAll(
        RegExp(r'\s+'),
        '',
      );
      final bytes = _hexToBytes(hex);
      return utf8.decode(bytes, allowMalformed: true);
    });

    interpreter.onMessage('legado_hex_encode', (dynamic msg) {
      final s = (msg is List ? msg[0] : msg).toString();
      return _bytesToHex(Uint8List.fromList(utf8.encode(s)));
    });

    interpreter.onMessage('legado_md5', (dynamic msg) {
      final args = msg is List ? msg : [msg];
      final s = args[0].toString();
      final is16 = args.length > 1 && args[1] == true;
      final hex = md5.convert(utf8.encode(s)).toString();
      return is16 ? hex.substring(8, 24) : hex;
    });

    interpreter.onMessage('legado_digest_hex', (dynamic msg) {
      final args = msg as List;
      final data = utf8.encode(args[0].toString());
      final alg = (args.length > 1 ? args[1].toString() : 'sha256')
          .toLowerCase()
          .replaceAll('-', '');
      final hash = switch (alg) {
        'md5' => md5.convert(data),
        'sha1' => sha1.convert(data),
        'sha384' => sha384.convert(data),
        'sha512' => sha512.convert(data),
        _ => sha256.convert(data),
      };
      return hash.toString();
    });

    interpreter.onMessage('legado_hmac_hex', (dynamic msg) {
      final args = msg as List;
      final data = utf8.encode(args[0].toString());
      final alg = args[1].toString().toLowerCase().replaceAll('-', '');
      final key = utf8.encode(args[2].toString());
      final hashFn = switch (alg) {
        'hmacmd5' || 'md5' => md5,
        'hmacsha1' || 'sha1' => sha1,
        'hmacsha512' || 'sha512' => sha512,
        _ => sha256,
      };
      return Hmac(hashFn, key).convert(data).toString();
    });

    interpreter.onMessage('legado_symmetric_crypto', (dynamic msg) {
      final args = msg as List;
      final op = args[0].toString();
      final transformation = args[1].toString();
      final keyStr = args[2].toString();
      final ivStr = args[3]?.toString() ?? '';
      final input = args[4].toString();
      return _runSymmetricCrypto(
        op: op,
        transformation: transformation,
        keyStr: keyStr,
        ivStr: ivStr,
        input: input,
      );
    });

    interpreter.onMessage('legado_encode_uri', (dynamic msg) {
      final args = msg as List;
      final s = args[0].toString();
      final enc = args.length > 1 && args[1] != null ? args[1].toString() : '';
      return LegadoHttpClient.encodeQueryComponent(s, charsetName: enc);
    });

    interpreter.onMessage('legado_time_format', (dynamic msg) {
      final args = msg is List ? msg : [msg];
      final ts = int.tryParse(args[0].toString()) ?? 0;
      final dt = DateTime.fromMillisecondsSinceEpoch(ts);
      String p2(int n) => n.toString().padLeft(2, '0');
      return '${dt.year}-${p2(dt.month)}-${p2(dt.day)} ${p2(dt.hour)}:${p2(dt.minute)}:${p2(dt.second)}';
    });

    interpreter.onMessage('legado_html_format', (dynamic msg) {
      final raw = (msg is List ? msg[0] : msg).toString();
      return raw
          .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
          .replaceAll(RegExp(r'</p>', caseSensitive: false), '\n')
          .replaceAll(RegExp(r'<[^>]+>'), '')
          .replaceAll('&nbsp;', ' ')
          .replaceAll('&amp;', '&')
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .replaceAll('&quot;', '"')
          .trim();
    });

    interpreter.onMessage('legado_random_uuid', (dynamic _) {
      final rng = Random.secure();
      final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
      bytes[6] = (bytes[6] & 0x0f) | 0x40;
      bytes[8] = (bytes[8] & 0x3f) | 0x80;
      final hex = _bytesToHex(Uint8List.fromList(bytes));
      return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
          '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
    });

    interpreter.onMessage('legado_log', (dynamic msg) {
      final line = (msg is List ? msg[0] : msg).toString();
      ctx.logs.add(line);
      return line;
    });

    // ── Isolated per-source cookie, cache, source, book, chapter channels ───
    interpreter.onMessage('legado_cookie_get', (dynamic msg) {
      final args = msg is List ? msg : [msg];
      final key = args.length > 1 && args[1] != null
          ? args[1].toString()
          : null;
      return _store.getCookieHeaderSync(sourceKey, key: key);
    });

    interpreter.onMessage('legado_cookie_set', (dynamic msg) {
      final args = msg as List;
      final cookieStr = args.length > 1
          ? args[1].toString()
          : args[0].toString();
      _store.setCookieSync(sourceKey, cookieStr);
      return true;
    });

    interpreter.onMessage('legado_cookie_remove', (dynamic _) {
      _store.removeCookies(sourceKey);
      return true;
    });

    interpreter.onMessage('legado_cache_get', (dynamic msg) {
      final k = '$sourceKey::${(msg is List ? msg[0] : msg)}';
      final entry = _memCache[k];
      if (entry == null) return null;
      if (entry.expiresAtMs != null &&
          DateTime.now().millisecondsSinceEpoch > entry.expiresAtMs!) {
        _memCache.remove(k);
        return null;
      }
      return entry.value;
    });

    interpreter.onMessage('legado_cache_put', (dynamic msg) {
      final args = msg as List;
      final k = '$sourceKey::${args[0]}';
      final v = args[1]?.toString() ?? '';
      final ttlSec = args.length > 2 && args[2] is num
          ? (args[2] as num).toInt()
          : 0;
      final exp = ttlSec > 0
          ? DateTime.now().millisecondsSinceEpoch + ttlSec * 1000
          : null;
      _memCache[k] = (value: v, expiresAtMs: exp);
      return true;
    });

    interpreter.onMessage('legado_cache_delete', (dynamic msg) {
      final k = '$sourceKey::${(msg is List ? msg[0] : msg)}';
      _memCache.remove(k);
      return true;
    });

    interpreter.onMessage('legado_source_op', (dynamic msg) {
      final args = msg as List;
      final op = args[0].toString();
      return switch (op) {
        'getKey' => ctx.source.bookSourceUrl,
        'getVariable' => _store.getSourceVariableSync(sourceKey),
        'setVariable' => () {
          final v = args.length > 1 && args[1] != null
              ? args[1].toString()
              : '';
          _store.setSourceVariable(sourceKey, v);
          return v;
        }(),
        'getLoginHeader' => _store.getLoginHeaderSync(sourceKey),
        'putLoginHeader' => () {
          final h = args.length > 1 && args[1] != null
              ? args[1].toString()
              : '';
          _store.putLoginHeader(sourceKey, h);
          return true;
        }(),
        'getLoginHeaderMap' => LegadoHttpClient.parseHeaderString(
          _store.getLoginHeaderSync(sourceKey),
        ),
        _ => '',
      };
    });

    interpreter.onMessage('legado_book_op', (dynamic msg) {
      final args = msg as List;
      final op = args[0].toString();
      if (op == 'get') return ctx.book[args[1].toString()] ?? '';
      if (op == 'putVar') {
        ctx.variables['book_${args[1]}'] = args[2]?.toString() ?? '';
        return true;
      }
      if (op == 'getVar') return ctx.variables['book_${args[1]}'] ?? '';
      return '';
    });

    interpreter.onMessage('legado_chapter_op', (dynamic msg) {
      final args = msg as List;
      return ctx.chapter[args[0].toString()] ?? '';
    });
  }

  static Map<String, String> _coerceHeaderMap(dynamic raw) {
    if (raw is Map) {
      return {
        for (final e in raw.entries) e.key.toString(): e.value.toString(),
      };
    }
    if (raw is String) {
      return LegadoHttpClient.parseHeaderString(raw);
    }
    return const {};
  }

  static Uint8List _hexToBytes(String hex) {
    final clean = hex.length.isOdd ? '0$hex' : hex;
    final out = Uint8List(clean.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  static String _bytesToHex(Uint8List bytes) {
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  static String _runSymmetricCrypto({
    required String op,
    required String transformation,
    required String keyStr,
    required String ivStr,
    required String input,
  }) {
    final parts = transformation.toUpperCase().split('/');
    final mode = parts.length > 1 ? parts[1] : 'ECB';
    final keyBytes = Uint8List.fromList(utf8.encode(keyStr));
    final ivBytes = ivStr.isNotEmpty
        ? Uint8List.fromList(utf8.encode(ivStr))
        : Uint8List(16);

    final isEncrypt = op.startsWith('encrypt');
    final aes = pc.AESEngine();
    final pc.BlockCipher blockCipher = mode == 'CBC'
        ? pc.CBCBlockCipher(aes)
        : aes;
    final cipher = pc.PaddedBlockCipherImpl(pc.PKCS7Padding(), blockCipher);

    final pc.CipherParameters inner = mode == 'CBC'
        ? pc.ParametersWithIV<pc.KeyParameter>(
            pc.KeyParameter(keyBytes),
            ivBytes,
          )
        : pc.KeyParameter(keyBytes);
    cipher.init(
      isEncrypt,
      pc.PaddedBlockCipherParameters<pc.CipherParameters, pc.CipherParameters>(
        inner,
        null,
      ),
    );

    if (isEncrypt) {
      final out = cipher.process(Uint8List.fromList(utf8.encode(input)));
      return op == 'encryptHex' ? _bytesToHex(out) : base64Encode(out);
    } else {
      Uint8List cipherBytes;
      if (op == 'decryptHex') {
        cipherBytes = _hexToBytes(input);
      } else {
        cipherBytes = base64Decode(
          base64.normalize(input.replaceAll(RegExp(r'\s+'), '')),
        );
      }
      final plain = cipher.process(cipherBytes);
      return utf8.decode(plain, allowMalformed: true);
    }
  }

  static const String _legadoBootstrapJs = r'''
function _wrapResponse(r) {
  return {
    body: () => (r && r.body != null ? String(r.body) : ''),
    url: () => (r && r.url != null ? String(r.url) : ''),
    code: () => (r && r.code != null ? Number(r.code) : 0),
    headers: () => (r && r.headers ? r.headers : {}),
    raw: () => r
  };
}

const java = {
  ajax: async (url) => await sendMessageAsync('legado_ajax', String(url)),
  ajaxAll: async (urls) => {
    const list = await sendMessageAsync('legado_ajax_all', Array.isArray(urls) ? urls : [urls]);
    return (list || []).map(_wrapResponse);
  },
  connect: async (url, header) => _wrapResponse(await sendMessageAsync('legado_connect', String(url), header || null)),
  __httpGet: async (url, header) => _wrapResponse(await sendMessageAsync('legado_connect', String(url), header || null)),
  post: async (url, body, header) => _wrapResponse(await sendMessageAsync('legado_post', String(url), body != null ? String(body) : '', header || null)),
  head: async (url, header) => _wrapResponse(await sendMessageAsync('legado_head', String(url), header || null)),
  webView: async (html, url, js) => await sendMessageAsync('legado_ajax', String(url || '')),
  put: (k, v) => sendMessage('legado_put_var', String(k), v != null ? String(v) : ''),
  get: (k) => sendMessage('legado_get_var', String(k)),
  setContent: (c, u) => sendMessage('legado_set_content', c != null ? String(c) : '', u != null ? String(u) : ''),
  getString: (rule, isUrl) => sendMessage('legado_get_string', String(rule), !!isUrl),
  getStringList: (rule, isUrl) => sendMessage('legado_get_string_list', String(rule), !!isUrl),
  getElements: (rule) => sendMessage('legado_get_string_list', String(rule), false),
  base64Encode: (s, flags) => sendMessage('legado_base64_encode', String(s ?? '')),
  base64Decode: (s, flags) => sendMessage('legado_base64_decode', String(s ?? '')),
  hexDecodeToString: (s) => sendMessage('legado_hex_decode', String(s ?? '')),
  hexEncodeToString: (s) => sendMessage('legado_hex_encode', String(s ?? '')),
  md5Encode: (s) => sendMessage('legado_md5', String(s ?? ''), false),
  md5Encode16: (s) => sendMessage('legado_md5', String(s ?? ''), true),
  digestHex: (data, alg) => sendMessage('legado_digest_hex', String(data ?? ''), String(alg || 'sha256')),
  hmacHex: (data, alg, key) => sendMessage('legado_hmac_hex', String(data ?? ''), String(alg || 'hmacsha256'), String(key ?? '')),
  createSymmetricCrypto: (transformation, key, iv) => ({
    encryptBase64: (data) => sendMessage('legado_symmetric_crypto', 'encryptBase64', String(transformation), String(key ?? ''), iv != null ? String(iv) : '', String(data ?? '')),
    encryptHex: (data) => sendMessage('legado_symmetric_crypto', 'encryptHex', String(transformation), String(key ?? ''), iv != null ? String(iv) : '', String(data ?? '')),
    decryptStr: (data) => sendMessage('legado_symmetric_crypto', 'decryptBase64', String(transformation), String(key ?? ''), iv != null ? String(iv) : '', String(data ?? '')),
    decryptHexStr: (data) => sendMessage('legado_symmetric_crypto', 'decryptHex', String(transformation), String(key ?? ''), iv != null ? String(iv) : '', String(data ?? ''))
  }),
  encodeURI: (s, enc) => sendMessage('legado_encode_uri', String(s ?? ''), enc != null ? String(enc) : ''),
  timeFormat: (ts) => sendMessage('legado_time_format', Number(ts || 0)),
  timeFormatUTC: (ts, fmt, sh) => sendMessage('legado_time_format', Number(ts || 0)),
  htmlFormat: (s) => sendMessage('legado_html_format', String(s ?? '')),
  randomUUID: () => sendMessage('legado_random_uuid'),
  log: (m) => sendMessage('legado_log', typeof m === 'object' ? JSON.stringify(m) : String(m)),
  toast: (m) => sendMessage('legado_log', '[toast] ' + String(m)),
  longToast: (m) => sendMessage('legado_log', '[toast] ' + String(m)),
  t2s: (s) => String(s ?? ''),
  s2t: (s) => String(s ?? '')
};

const cookie = {
  getCookie: (url, key) => sendMessage('legado_cookie_get', String(url || ''), key != null ? String(key) : null),
  setCookie: (url, ck) => sendMessage('legado_cookie_set', String(url || ''), String(ck || '')),
  removeCookie: (url) => sendMessage('legado_cookie_remove', String(url || ''))
};

const cache = {
  get: (k) => sendMessage('legado_cache_get', String(k)),
  put: (k, v, ttl) => sendMessage('legado_cache_put', String(k), v != null ? String(v) : '', Number(ttl || 0)),
  delete: (k) => sendMessage('legado_cache_delete', String(k))
};

const source = {
  getKey: () => sendMessage('legado_source_op', 'getKey'),
  getVariable: () => sendMessage('legado_source_op', 'getVariable'),
  setVariable: (v) => sendMessage('legado_source_op', 'setVariable', v != null ? String(v) : ''),
  getLoginHeader: () => sendMessage('legado_source_op', 'getLoginHeader'),
  putLoginHeader: (h) => sendMessage('legado_source_op', 'putLoginHeader', h != null ? String(h) : ''),
  getLoginHeaderMap: () => sendMessage('legado_source_op', 'getLoginHeaderMap'),
  getLoginInfoMap: () => sendMessage('legado_source_op', 'getLoginHeaderMap')
};

const book = {
  get origin() { return source.getKey(); },
  get name() { return sendMessage('legado_book_op', 'get', 'name'); },
  get author() { return sendMessage('legado_book_op', 'get', 'author'); },
  get bookUrl() { return sendMessage('legado_book_op', 'get', 'bookUrl'); },
  get tocUrl() { return sendMessage('legado_book_op', 'get', 'tocUrl'); },
  putVariable: (k, v) => sendMessage('legado_book_op', 'putVar', String(k), v != null ? String(v) : ''),
  getVariable: (k) => sendMessage('legado_book_op', 'getVar', String(k))
};

const chapter = {
  get title() { return sendMessage('legado_chapter_op', 'title'); },
  get url() { return sendMessage('legado_chapter_op', 'url'); },
  get index() { return Number(sendMessage('legado_chapter_op', 'index') || 0); }
};
''';
}
