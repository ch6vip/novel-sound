import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show BindingBase;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/services.dart';
import 'package:js_interpreter/js_interpreter.dart';

import 'backend_transport.dart';
import 'legado_http_tts_catalog.dart';
import 'legado_http_tts_rule.dart';

class LegadoTtsScriptOption {
  const LegadoTtsScriptOption({
    required this.key,
    required this.label,
    required this.type,
    required this.defaultValue,
    this.values = const [],
    this.digits = 13,
    this.allowLeadingZero = false,
  });
  final String key, label, type, defaultValue;
  final List<({String label, String value})> values;
  final int digits;
  final bool allowLeadingZero;

  bool isValidRandomNumber(String value) =>
      value.length == digits &&
      RegExp(r'^[0-9]+$').hasMatch(value) &&
      (allowLeadingZero || !value.startsWith('0'));

  String generateRandomNumber() {
    final random = math.Random.secure();
    return [
      random.nextInt(allowLeadingZero ? 10 : 9) + (allowLeadingZero ? 0 : 1),
      for (var i = 1; i < digits; i++) random.nextInt(10),
    ].join();
  }

  static List<LegadoTtsScriptOption> parse(Object? raw) {
    if (raw is! List || raw.length > 128) {
      throw const FormatException('朗读脚本 options() 必须返回不超过 128 项的数组');
    }
    final keys = <String>{};
    String text(Object? value) =>
        value is String || value is num || value is bool
        ? value.toString()
        : '';
    return List.unmodifiable([
      for (final item in raw)
        (() {
          if (item is! Map ||
              item['key'] is! String ||
              (item['key'] as String).trim().isEmpty ||
              (item['key'] as String).length > 256 ||
              !keys.add(item['key'] as String)) {
            throw const FormatException('朗读脚本 options() 含有无效或重复的选项标识');
          }
          final key = item['key'] as String;
          final label = text(item['label'] ?? item['name']);
          final choices = item['values'] ?? item['items'] ?? item['chars'];
          final values = <String, ({String label, String value})>{};
          if (choices is List) {
            for (final choice in choices) {
              final value = choice is Map
                  ? text(choice['value'] ?? choice['id'])
                  : text(choice);
              final label = choice is Map
                  ? text(choice['label'] ?? choice['name'])
                  : value;
              if (value.isNotEmpty) {
                values.putIfAbsent(
                  value,
                  () => (label: label.isEmpty ? value : label, value: value),
                );
              }
            }
          }
          final type = switch (text(item['type']).trim().toLowerCase()) {
            'bool' || 'boolean' || 'switch' || 'toggle' => 'boolean',
            'select' || 'choice' || 'list' || 'enum' => 'select',
            'password' => 'password',
            'number' || 'int' || 'integer' || 'float' || 'decimal' => 'number',
            'randomnumber' ||
            'random_number' ||
            'random-number' => 'random_number',
            _ => 'text',
          };
          return LegadoTtsScriptOption(
            key: key,
            label: label.isEmpty ? key : label,
            type: type,
            defaultValue: text(
              item['defaultValue'] ?? item['default_value'] ?? item['default'],
            ),
            values: List.unmodifiable(values.values),
            digits: (int.tryParse(text(item['digits'] ?? item['length'])) ?? 13)
                .clamp(1, 64),
            allowLeadingZero:
                item['allowLeadingZero'] == true ||
                item['allow_leading_zero'] == true,
          );
        })(),
    ]);
  }
}

/// Run only user-approved scripts. This isolate has no application channels,
/// module loader, HTTP client, book store, or native Java bridge.
Future<void> _evaluate(SendPort reply) async {
  final inbox = ReceivePort();
  try {
    final js = JSInterpreter();
    js.setModuleLoader((_) async => throw UnsupportedError('module'));
    // Initialise the parser and JSON builtins before accepting user code.
    // Slow cold starts must not consume the script's execution deadline.
    js.eval('JSON.stringify(JSON.parse("[]"))');
    reply.send(inbox.sendPort);
    final source = await inbox.first as String;
    final result = js.eval(source);
    if (result is JSString && result.value.length <= 256 * 1024) {
      reply.send(result.value);
      return;
    }
  } catch (_) {
    // Script exceptions can include book contents and headers. Do not log them.
  } finally {
    inbox.close();
  }
  reply.send(null);
}

class LegadoTtsScript {
  static final _optionDefinitions = <String, List<LegadoTtsScriptOption>>{};
  static final _generatedNumbers = <String, String>{};
  static Future<Map<String, String>>? _appIdentity;

  static String _scriptKey(LegadoHttpTtsRule rule) => sha256
      .convert(utf8.encode(jsonEncode([rule.id, rule.script])))
      .toString();

  static Future<Map<String, String>> _readAppIdentity() async {
    try {
      final raw =
          await const MethodChannel('dev.fluttercommunity.plus/package_info')
              .invokeMapMethod<String, dynamic>('getAll')
              .timeout(const Duration(milliseconds: 500));
      final package = raw?['packageName'];
      final version = raw?['version'];
      if (package is String &&
          package.isNotEmpty &&
          version is String &&
          version.isNotEmpty) {
        return {'packageName': package, 'versionName': version};
      }
    } catch (_) {
      // Package metadata is optional. Older installations can lack the bridge.
    }
    _appIdentity = null;
    return const {};
  }

  static Future<Map<String, String>> _effectiveOptions(
    LegadoHttpTtsRule rule, {
    BackendRequest? cancellation,
  }) async {
    final definitions = await options(rule, cancellation: cancellation);
    if (definitions.isEmpty) {
      return rule.scriptOptions;
    }
    return {
      for (final option in definitions)
        option.key: (() {
          final value = rule.scriptOptions[option.key] ?? option.defaultValue;
          if (option.type != 'random_number' ||
              option.isValidRandomNumber(value)) {
            return value;
          }
          final key =
              '${_scriptKey(rule)}\n${option.key}\n${option.digits}\n${option.allowLeadingZero}';
          if (_generatedNumbers.length >= 1024 &&
              !_generatedNumbers.containsKey(key)) {
            _generatedNumbers.remove(_generatedNumbers.keys.first);
          }
          return _generatedNumbers.putIfAbsent(
            key,
            option.generateRandomNumber,
          );
        })(),
    };
  }

  static Future<dynamic> _call(
    LegadoHttpTtsRule rule,
    String function,
    List<Object?> args, {
    BackendRequest? cancellation,
  }) async {
    if (!rule.scriptAllowed || rule.script.isEmpty) {
      throw const FormatException('请先在朗读规则中允许执行此脚本并保存');
    }
    if (cancellation?.isCancelled == true) {
      throw BackendRequestAborted('朗读请求已取消');
    }
    final effective = function == 'options'
        ? const <String, String>{}
        : await _effectiveOptions(rule, cancellation: cancellation);
    final source =
        '''
(function() {
${rule.script}
var __settings = typeof options === "function" ? options() : [];
if(typeof __settings === "string") __settings = JSON.parse(__settings);
if(!Array.isArray(__settings) || __settings.length > 128) throw new Error("invalid options");
var __keys = Object.create(null);
for(var n=0; n<__settings.length; n++){
  var setting=__settings[n];
  if(!setting || typeof setting.key!=="string" || !setting.key.trim() || setting.key.length>256 || __keys[setting.key]) throw new Error("invalid option key");
  __keys[setting.key]=true;
}
if(${jsonEncode(function)} === "options") return JSON.stringify(__settings);
var __opts = Object.create(null);
for(var i=0; i<__settings.length; i++){
  var item=__settings[i];
  __opts[item.key] = String(item.defaultValue ?? item.default_value ?? item.default ?? "");
}
var __input = JSON.parse(${jsonEncode(jsonEncode(effective))});
Object.keys(__input).forEach(function(key){__opts[key]=__input[key];});
var __args = JSON.parse(${jsonEncode(jsonEncode(args))});
__args.splice(__args.length-1,0,__opts);
var __value = typeof $function==="function" ? $function.apply(null,__args) : null;
return JSON.stringify(__value);
})()
''';
    final port = ReceivePort();
    final result = Completer<dynamic>();
    void abort() {
      if (!result.isCompleted) {
        result.completeError(BackendRequestAborted('朗读请求已取消'));
      }
    }

    Isolate? worker;
    Timer? deadline;
    void expire(String message) {
      if (!result.isCompleted) result.completeError(FormatException(message));
    }

    try {
      worker = await Isolate.spawn(
        _evaluate,
        port.sendPort,
        onExit: port.sendPort,
        onError: port.sendPort,
      );
      deadline = Timer(const Duration(seconds: 5), () => expire('朗读脚本解释器启动超时'));
      port.listen((event) {
        if (result.isCompleted) return;
        if (event is SendPort) {
          deadline?.cancel();
          deadline = Timer(
            const Duration(seconds: 2),
            () => expire('朗读脚本执行超时'),
          );
          event.send(source);
        } else {
          result.complete(event);
        }
      });
      if (cancellation?.register(abort) == false) abort();
      final raw = await result.future;
      if (raw is! String) {
        throw const FormatException('朗读脚本运行失败或结果过大');
      }
      final value = jsonDecode(raw);
      if (value is String &&
          (value.trimLeft().startsWith('{') ||
              value.trimLeft().startsWith('['))) {
        return jsonDecode(value);
      }
      return value;
    } finally {
      deadline?.cancel();
      cancellation?.unregister(abort);
      worker?.kill(priority: Isolate.immediate);
      port.close();
    }
  }

  static Future<Map<String, Object?>> _context(LegadoHttpTtsRule rule) async {
    final cue = rule.expression;
    final app = await (_appIdentity ??= _readAppIdentity());
    final performance = const [
      'performanceInstruction',
      'sceneTitle',
      'sceneContext',
      'emotion',
      'emotionIntensity',
      'styleTags',
    ].any((key) => cue[key]?.isNotEmpty == true);
    return {
      'engine': {'id': rule.id, 'name': rule.name},
      if (app.isNotEmpty) 'app': app,
      'synthesis': {
        'mode': performance ? 'performance' : 'basic',
        if (cue.containsKey('roleName') || cue.containsKey('roleTag'))
          'role': {
            if (cue.containsKey('roleName')) 'name': cue['roleName'],
            if (cue.containsKey('roleTag')) 'role_tag': cue['roleTag'],
          },
        'performance_instruction': cue['performanceInstruction'] ?? '',
        if (cue.containsKey('sceneContext') || cue.containsKey('sceneTitle'))
          'scene': {
            if (cue.containsKey('sceneTitle')) 'title': cue['sceneTitle'],
            'text': cue['sceneContext'] ?? '',
            'context_texts': [
              if (cue.containsKey('sceneContext')) cue['sceneContext'],
            ],
          },
        'expressive': {
          'emotion': cue['emotion'],
          'intensity': double.tryParse(cue['emotionIntensity'] ?? ''),
          'style_concepts': cue['styleTags']?.split(',') ?? [],
        },
      },
    };
  }

  static Future<List<HttpTtsOption>> voices(
    LegadoHttpTtsRule rule, {
    BackendRequest? cancellation,
  }) async {
    final result = await _call(rule, 'voices', [
      await _context(rule),
    ], cancellation: cancellation);
    if (result == null) {
      return rule.speakers;
    }
    return HttpTtsOption.parse({
      'voices': result is Map ? result['voices'] : result,
    }, speaker: true);
  }

  static Future<List<LegadoTtsScriptOption>> options(
    LegadoHttpTtsRule rule, {
    BackendRequest? cancellation,
  }) async {
    if (!rule.scriptAllowed || rule.script.isEmpty) {
      throw const FormatException('请先在朗读规则中允许执行此脚本并保存');
    }
    if (cancellation?.isCancelled == true) {
      throw BackendRequestAborted('朗读请求已取消');
    }
    final key = _scriptKey(rule);
    final cached = _optionDefinitions.remove(key);
    if (cached != null) {
      _optionDefinitions[key] = cached;
      return cached;
    }
    final result = LegadoTtsScriptOption.parse(
      await _call(rule, 'options', [], cancellation: cancellation),
    );
    if (_optionDefinitions.length >= 16) {
      _optionDefinitions.remove(_optionDefinitions.keys.first);
    }
    _optionDefinitions[key] = result;
    return result;
  }

  /// Snapshot options once so generated values survive a service restart.
  /// Never serialize a grant. Android verifies the current local grant and
  /// source definition before and after each evaluation.
  static Future<Map<String, Object>> backgroundSettings(
    LegadoHttpTtsRule rule,
  ) async {
    final options = await _effectiveOptions(rule);
    final app = await (_appIdentity ??= _readAppIdentity());
    return {'options': options, if (app.isNotEmpty) 'app': app};
  }

  static Future<Map<String, dynamic>> backgroundRequest({
    required LegadoHttpTtsRule source,
    required Map settings,
    required Map clip,
    required BackendRequest cancellation,
  }) async {
    final rule = source;
    final text = clip['text'] as String;
    final rate = (clip['scriptRate'] as num).toDouble();
    if (!rule.scriptAllowed ||
        rule.id != clip['scriptSource'] ||
        rule.script.isEmpty ||
        text.trim().isEmpty ||
        text.length > 12000 ||
        !rate.isFinite ||
        rate <= 0) {
      throw const FormatException('后台脚本参数无效');
    }
    final selected = rule.copyWith(
      scriptOptions: Map<String, String>.from(settings['options'] as Map),
      selectedToneId: clip['tone'],
      selectedEmotionTag: clip['emotion'],
      expression: Map<String, String>.from(clip['expression'] as Map),
    );
    selected.validate();
    final request = await LegadoTtsScript.request(
      selected,
      text,
      rate,
      cancellation: cancellation,
    );
    if (request['method'] == 'GET' && request['body'] != null) {
      throw const FormatException('独立后台不支持带正文的 GET 请求');
    }
    return request;
  }

  static Future<Map<String, dynamic>> request(
    LegadoHttpTtsRule rule,
    String text,
    double rate, {
    BackendRequest? cancellation,
  }) async {
    final speaker = rule.activeSpeaker;
    final result = await _call(rule, 'synthesize', [
      text,
      speaker?.scriptVoice(selectedStyle: rule.activeVoiceStyle) ??
          const HttpTtsOption('', '').scriptVoice(),
      {
        'speed': ((rule.scriptParams['speed'] ?? 50) * rate).round().clamp(
          0,
          100,
        ),
        'volume': rule.scriptParams['volume'] ?? 50,
        'pitch': rule.scriptParams['pitch'] ?? 50,
      },
      await _context(rule),
    ], cancellation: cancellation);
    final data = result is String ? {'url': result} : result;
    if (data is! Map ||
        data['url'] is! String ||
        (data['url'] as String).trim().isEmpty) {
      throw const FormatException('synthesize 必须返回地址或请求对象');
    }
    final template = rule.validate();
    final uri = template.url.resolve(data['url']);
    if (uri.scheme != template.url.scheme ||
        uri.host != template.url.host ||
        uri.port != template.url.port ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty ||
        uri.toString().length > 32768) {
      throw const FormatException('脚本返回地址必须与已授权的朗读规则同源');
    }
    final rawHeaders = data['headers'] ?? const {};
    if (rawHeaders is! Map) {
      throw const FormatException('脚本请求头无效');
    }
    final body = data['body'];
    final headers = <String, String>{
      for (final item in template.headers.entries)
        item.key.toLowerCase(): rule.expand(item.value, text: text, rate: rate),
      for (final item in rawHeaders.entries)
        item.key.toString().toLowerCase(): item.value.toString(),
    };
    final requestType =
        data['requestContentType'] ?? data['request_content_type'];
    if (requestType != null) {
      headers['content-type'] = requestType.toString();
    }
    if (body != null) {
      headers.putIfAbsent(
        'content-type',
        () => body is String
            ? 'text/plain; charset=utf-8'
            : 'application/json; charset=utf-8',
      );
    }
    final method = (data['method'] ?? (body == null ? 'GET' : 'POST'))
        .toString()
        .toUpperCase();
    if (!const {'GET', 'POST'}.contains(method)) {
      throw const FormatException('脚本请求只支持 GET 和 POST');
    }
    LegadoHttpTtsRule.validateLiteralHeaders(headers);
    String? firstString(List<String> keys) {
      for (final key in keys) {
        final value = data[key];
        if (value is String && value.trim().isNotEmpty) return value;
      }
      return null;
    }

    final timeout = int.tryParse(
      (data['timeout'] ?? data['timeoutSeconds'] ?? data['timeout_seconds'])
          .toString(),
    );
    final retry = int.tryParse(data['retry'].toString());
    final extract = firstString([
      'audioExtract',
      'audio_extract',
      'audioPath',
      'audio_path',
    ]);
    final responseType = firstString(['responseType', 'response_type']);
    return {
      'url': uri.toString(),
      'headers': headers,
      'method': method,
      'body': body == null
          ? null
          : base64Encode(utf8.encode(body is String ? body : jsonEncode(body))),
      'retry': retry is int ? retry.clamp(0, 3) : template.retry,
      'timeoutMs': timeout is int
          ? timeout.clamp(1, 60) * 1000
          : rule.timeoutMs,
      'allowLocalTarget': rule.allowLocalTarget,
      'responseContentType': template.responseContentType,
      ...template.transport,
      for (final key in ['stream', 'websocket'])
        if (data[key] != null) key: data[key],
      'audioContentType': ?firstString([
        'audioContentType',
        'audio_content_type',
        'audioType',
        'audio_type',
        'contentType',
        'content_type',
      ]),
      'responseType': ?(responseType ?? (extract == null ? null : 'json')),
      'audioExtract': ?extract,
      'audioEncoding': ?firstString(['audioEncoding', 'audio_encoding']),
    };
  }
}

// A background engine has no view, frame, gesture or rendering pipeline.
class _ScriptBinding extends BindingBase
    with SchedulerBinding, ServicesBinding {}

/// Invoked only by the service-owned, plugin-free engine. The JavaScript
/// itself still runs in the bounded, disposable isolate used for previews.
@pragma('vm:entry-point')
Future<void> nativeNarrationScriptMain() async {
  _ScriptBinding();
  const channel = MethodChannel('fqapp/native_narration_scripts');
  final jobs = <int, (BackendRequest, Completer<void>)>{};
  var closing = false;
  channel.setMethodCallHandler((call) async {
    if (call.method == 'shutdown') {
      closing = true;
      final pending = jobs.values.toList();
      for (final job in pending) {
        job.$1.cancel();
      }
      await Future.wait(pending.map((job) => job.$2.future));
      return null;
    }
    final args = call.arguments as Map;
    final id = args['id'] as int;
    if (call.method == 'cancel') {
      jobs[id]?.$1.cancel();
      return null;
    }
    if (closing || call.method != 'resolve' || jobs.containsKey(id)) {
      throw MissingPluginException();
    }
    final cancellation = BackendRequest();
    final done = Completer<void>();
    jobs[id] = (cancellation, done);
    try {
      final settings = jsonDecode(args['settings'] as String) as Map;
      if (settings['app'] case final Map app) {
        LegadoTtsScript._appIdentity = Future.value(
          Map<String, String>.from(app),
        );
      }
      final request = await LegadoTtsScript.backgroundRequest(
        source: LegadoHttpTtsRule.fromJson(
          jsonDecode(args['source'] as String) as Map,
        ).copyWith(scriptAllowed: true),
        settings: settings,
        clip: jsonDecode(args['clip'] as String) as Map,
        cancellation: cancellation,
      );
      return jsonEncode(request);
    } on FormatException catch (error) {
      throw PlatformException(
        code: switch (error.message) {
          '朗读脚本解释器启动超时' => 'interpreter_timeout',
          '朗读脚本执行超时' => 'execution_timeout',
          _ => 'script_failed',
        },
      );
    } catch (_) {
      // Neither source options nor the current book belong in channel errors.
      throw PlatformException(code: 'script_failed');
    } finally {
      jobs.remove(id);
      done.complete();
    }
  });
  await channel.invokeMethod<void>('ready');
}
