import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:js_interpreter/js_interpreter.dart';

import 'legado_charset.dart';
import 'legado_http_client.dart' show LegadoHttpClient;

/// The pure subset of NG JsExtensions/JsEncodeUtils used by TTS scripts.
/// These functions have no application, filesystem or credential access.
abstract final class LegadoTtsScriptBridge {
  static void install(JSInterpreter js) {
    final java = JSObject();
    void add(String name, Object? Function(List<JSValue>) operation) {
      java.setProperty(
        name,
        JSNativeFunction(
          functionName: name,
          hasContextBound: true,
          nativeImpl: (args) {
            try {
              return JSValueFactory.fromDart(operation(args));
            } catch (_) {
              // Host exceptions must not expose book text, keys or headers.
              throw JSError('TTS helper failed');
            }
          },
        ),
      );
    }

    String text(List<JSValue> args, int index, [String fallback = '']) {
      final value = args.elementAtOrNull(index);
      if (value == null || value.isNull || value.isUndefined) return fallback;
      final result = value.toString();
      if (result.length > 256 * 1024) throw const FormatException();
      return result;
    }

    int flags(List<JSValue> args, int index, int fallback) =>
        int.tryParse(text(args, index)) ?? fallback;
    List<int> decoded(String value) =>
        base64.decode(base64.normalize(value.replaceAll(RegExp(r'\s+'), '')));
    List<int> hex(String value) {
      final input = value.replaceAll(RegExp(r'\s+'), '');
      if (input.length.isOdd || !RegExp(r'^[0-9a-fA-F]*$').hasMatch(input)) {
        throw const FormatException();
      }
      return [
        for (var i = 0; i < input.length; i += 2)
          int.parse(input.substring(i, i + 2), radix: 16),
      ];
    }

    Encoding codec(String name) =>
        LegadoCharset.byName(name) ?? (throw const FormatException());
    List<int> bytes(List<JSValue> args, int index) {
      final value = args.elementAtOrNull(index);
      if (value is! JSArray || value.elements.length > 256 * 1024) {
        throw const FormatException();
      }
      return [
        for (final item in value.elements)
          if (item is JSNumber &&
              item.value.isFinite &&
              item.value == item.value.truncateToDouble() &&
              item.value >= -128 &&
              item.value <= 255)
            item.value.toInt() & 255
          else
            throw const FormatException(),
      ];
    }

    add(
      'encodeURI',
      (a) => LegadoHttpClient.javaEncodeUri(
        text(a, 0),
        charsetName: text(a, 1, 'UTF-8'),
      ),
    );
    add('base64Encode', (a) {
      final f = flags(a, 1, 2);
      final data = utf8.encode(text(a, 0));
      var result = (f & 8 == 0 ? base64 : base64Url).encode(data);
      if (f & 1 != 0) result = result.replaceFirst(RegExp(r'=+$'), '');
      if (f & 2 != 0 || result.isEmpty) return result;
      final newline = f & 4 == 0 ? '\n' : '\r\n';
      return RegExp(
            '.{1,76}',
          ).allMatches(result).map((m) => m[0]).join(newline) +
          newline;
    });
    add('base64Decode', (a) {
      final data = decoded(text(a, 0));
      final encoding = a.elementAtOrNull(1);
      return encoding is JSString
          ? codec(encoding.value).decode(data)
          : utf8.decode(data, allowMalformed: true);
    });
    add('base64DecodeToByteArray', (a) {
      final value = text(a, 0).trim();
      return value.isEmpty
          ? null
          : decoded(value).map((b) => b.toSigned(8)).toList();
    });
    add(
      'hexDecodeToByteArray',
      (a) => hex(text(a, 0)).map((b) => b.toSigned(8)).toList(),
    );
    add(
      'hexDecodeToString',
      (a) => utf8.decode(hex(text(a, 0)), allowMalformed: true),
    );
    add(
      'hexEncodeToString',
      (a) => LegadoCharset.bytesToHex(utf8.encode(text(a, 0))),
    );
    add(
      'strToBytes',
      (a) => LegadoCharset.encode(
        text(a, 0),
        codec(text(a, 1, 'UTF-8')),
      ).map((b) => b.toSigned(8)).toList(),
    );
    add('bytesToStr', (a) {
      final encoding = codec(text(a, 1, 'UTF-8'));
      final data = bytes(a, 0);
      return encoding == utf8
          ? utf8.decode(data, allowMalformed: true)
          : encoding.decode(data);
    });
    add('md5Encode', (a) => md5.convert(utf8.encode(text(a, 0))).toString());
    add(
      'md5Encode16',
      (a) => md5.convert(utf8.encode(text(a, 0))).toString().substring(8, 24),
    );
    Hash algorithm(String name) =>
        switch (name.toLowerCase().replaceAll('-', '')) {
          'md5' => md5,
          'sha1' => sha1,
          'sha256' => sha256,
          'sha384' => sha384,
          'sha512' => sha512,
          _ => throw const FormatException(),
        };
    add(
      'digestHex',
      (a) => algorithm(
        text(a, 1, 'SHA-256'),
      ).convert(utf8.encode(text(a, 0))).toString(),
    );
    add(
      'digestBase64Str',
      (a) => base64.encode(
        algorithm(text(a, 1, 'SHA-256')).convert(utf8.encode(text(a, 0))).bytes,
      ),
    );
    add(
      'HMacHex',
      (a) => Hmac(
        algorithm(
          text(a, 1).replaceFirst(RegExp('^Hmac', caseSensitive: false), ''),
        ),
        utf8.encode(text(a, 2)),
      ).convert(utf8.encode(text(a, 0))).toString(),
    );
    add(
      'HMacBase64',
      (a) => base64.encode(
        Hmac(
          algorithm(
            text(a, 1).replaceFirst(RegExp('^Hmac', caseSensitive: false), ''),
          ),
          utf8.encode(text(a, 2)),
        ).convert(utf8.encode(text(a, 0))).bytes,
      ),
    );
    add('randomUUID', (_) {
      final random = Random.secure();
      final data = List<int>.generate(16, (_) => random.nextInt(256));
      data[6] = (data[6] & 15) | 64;
      data[8] = (data[8] & 63) | 128;
      final value = LegadoCharset.bytesToHex(data);
      return '${value.substring(0, 8)}-${value.substring(8, 12)}-${value.substring(12, 16)}-${value.substring(16, 20)}-${value.substring(20)}';
    });
    // NG log/toast have no effect on synthesis. Drop their arguments so a
    // source cannot leak speech text or private options into application logs.
    for (final name in ['log', 'toast', 'longToast']) {
      add(name, (_) => null);
    }
    js.registerGlobal('java', java);
    js.registerGlobal('console', JSObject());
    js.eval(
      'console.log = java.log; console.warn = java.log; console.error = java.log;',
    );
  }
}

/// Network methods use a single bounded RPC. The controlling isolate checks
/// the origin, local-network grant and current background approval itself.
const legadoTtsScriptNetworkBootstrap = r'''
// This is a JS compatibility object, never a native package loader.
var Packages = {org:{jsoup:{Connection:{Method:{GET:'GET',POST:'POST',HEAD:'HEAD'}}}}};
(function() {
  function response(r) {
    var h = r.headers || {};
    function header(name) {
      var key = String(name).toLowerCase();
      for (var k in h) if (k.toLowerCase() === key) return h[k];
      return '';
    }
    return {
      body: function(){return r.body;},
      url: function(){return r.url;},
      code: function(){return r.code;},
      statusCode: function(){return r.code;},
      isSuccessful: function(){return r.code >= 200 && r.code < 300;},
      header: header,
      headers: function(){return h;}
    };
  }
  async function request(method, url, headers, body, timeout) {
    return await sendMessageAsync('__tts_http', {
      method: method, url: String(url), headers: headers || {},
      body: body == null ? null : String(body), timeout: timeout == null ? null : Number(timeout)
    });
  }
  java.ajax = async function(url, timeout) {
    var r = await request('AUTO', Array.isArray(url) ? url[0] : url, null, null, timeout);
    return r.body;
  };
  java.connect = async function(url, headers, timeout) {
    return response(await request('AUTO', url, headers, null, timeout));
  };
  java.__httpGet = async function(url, headers, timeout) {
    return response(await request('GET', url, headers, null, timeout));
  };
  java.get = java.__httpGet;
  java.post = async function(url, body, headers, timeout) {
    return response(await request('POST', url, headers, body, timeout));
  };
  java.head = async function(url, headers, timeout) {
    return response(await request('HEAD', url, headers, null, timeout));
  };
  java.ajaxAll = async function(urls) {
    if (!Array.isArray(urls) || urls.length > 8) throw new Error('TTS request limit');
    var out = [];
    for (var i=0; i<urls.length; i++) out.push(await java.connect(urls[i]));
    return out;
  };
  Packages.org.jsoup.Jsoup = {connect:function(url) {
    var verb='GET', headers=Object.create(null), body=null, timeoutSeconds=null;
    var maximum=262144, errors=false;
    var connection={
      method:function(value){verb=String(value).toUpperCase();return connection;},
      header:function(name,value){headers[String(name)]=String(value);return connection;},
      userAgent:function(value){return connection.header('User-Agent',value);},
      requestBody:function(value){body=String(value);return connection;},
      timeout:function(value){
        value=Number(value);if(!isFinite(value)||value<=0)throw new Error('TTS timeout');
        timeoutSeconds=value/1000;return connection;
      },
      maxBodySize:function(value){
        value=Number(value);if(!Number.isInteger(value)||value<1||value>262144)throw new Error('TTS response limit');
        maximum=value;return connection;
      },
      ignoreContentType:function(value){if(value!==true)throw new Error('TTS requires text response');return connection;},
      ignoreHttpErrors:function(value){errors=Boolean(value);return connection;},
      followRedirects:function(value){if(value!==false)throw new Error('TTS redirects unavailable');return connection;},
      execute:async function(){
        var r=await sendMessageAsync('__tts_http',{
          method:verb,url:String(url),headers:headers,body:body,timeout:timeoutSeconds,maxBytes:maximum
        });
        if(!errors && (r.code<200 || r.code>=300))throw new Error('TTS HTTP '+r.code);
        return response(r);
      }
    };
    return connection;
  }};
})()
''';
