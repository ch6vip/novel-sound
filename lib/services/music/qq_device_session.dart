import 'dart:convert';
import 'dart:math';

import 'music_http_client.dart';
import 'music_models.dart';
import 'qq_request_codec.dart';

Map<String, dynamic> qqCgiData(Map<String, dynamic> response) {
  final outerCode = MusicJson.intOr(response['code'], -1);
  if (outerCode != 0) {
    throw MusicProviderException('QQ 音乐请求失败（$outerCode）', outerCode);
  }
  final item = MusicJson.mapOrNull(response['req_0']);
  if (item == null) throw MusicProviderException('QQ 音乐响应异常');
  final code = MusicJson.intOr(item['code'], -1);
  if (code != 0) {
    throw MusicProviderException('QQ 音乐请求失败（$code）', code);
  }
  final data = MusicJson.mapOrNull(item['data']);
  if (data == null) throw MusicProviderException('QQ 音乐响应异常');
  return data;
}

String _str(Object? value) {
  if (value == null) return '';
  if (value is String) return value;
  return '$value';
}

/// QQMusicApi 0.8.2 Android identity/QIMEI/session subset, GPL-3.0.
/// Uses a private generated identity; it never reads device hardware IDs.
class QqDeviceSession {
  QqDeviceSession(
    this.http,
    this.saved,
    this.persist, {
    QqRequestCodec? codec,
    Random? random,
  }) : _codec = codec ?? QqRequestCodec(random);

  final MusicHttpClient http;
  final Map<String, dynamic> saved;
  final void Function() persist;
  final QqRequestCodec _codec;
  late final Map<String, dynamic> _device = _loadDevice();

  String get userAgent => 'QQMusic 20090008(android 15)';

  Map<String, dynamic> _loadDevice() {
    final existing = MusicJson.mapOrNull(saved['device']);
    if (existing != null) return existing;
    final device = <String, dynamic>{
      'androidId': _codec.randomHex(16),
      'openUdid': _codec.randomHex(32),
      'openUdid2': _codec.randomHex(32),
      'imei': _randomImei(),
    };
    saved['device'] = device;
    persist();
    return device;
  }

  Future<Map<String, dynamic>> comm(
    Map<String, dynamic> credential, {
    bool includeSession = true,
  }) async {
    final qimei = await _ensureQimei();
    final session = includeSession ? await _ensureSession() : null;
    final rawId = _str(credential['musicid']);
    final musicId = rawId == '0' ? '' : rawId;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final common = <String, dynamic>{
      'ct': '11',
      'cv': '20090008',
      'v': '20090008',
      'chid': '10003505',
      'tmeAppID': 'qqmusic',
      'traceid':
          '10002_${musicId.isNotEmpty ? musicId : _str(_device['openUdid'])}_$now',
      'QIMEI36': _str(qimei['q36']),
      'OpenUDID': _str(_device['openUdid']),
      'udid': _str(_device['openUdid']),
      'OpenUDID2': _str(_device['openUdid2']),
      'aid': _str(_device['androidId']),
      'os_ver': '15',
      'phonetype': 'V2408A',
    };
    if (musicId.isNotEmpty) common['qq'] = musicId;
    final musicKey = _str(credential['musickey']);
    if (musicKey.isNotEmpty) common['authst'] = musicKey;
    final loginType = MusicJson.intOr(credential['loginType'], 0);
    if (loginType != 0) common['tmeLoginType'] = '$loginType';
    if (session != null) {
      common['uid'] = _str(session['uid']);
      common['sid'] = _str(session['sid']);
    }
    return common;
  }

  Future<Map<String, dynamic>> _ensureQimei() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final savedQimei = MusicJson.mapOrNull(saved['qimei']);
    if (savedQimei != null &&
        _str(savedQimei['q16']).isNotEmpty &&
        _str(savedQimei['q36']).isNotEmpty) {
      final age = now - MusicJson.intOr(savedQimei['savedAt'], 0);
      if (age >= 0 && age < 86400000) return savedQimei;
    }
    final cryptKey = _codec.randomHex(16);
    final nonce = _codec.randomHex(16);
    final seconds = now ~/ 1000;
    const extra = '{"appKey":"0AND0HD6FE4HY80F"}';
    final key = _codec.rsaBase64(cryptKey);
    final params = _codec.aesBase64(cryptKey, jsonEncode(_qimeiPayload()));
    final request = <String, dynamic>{
      'app': 0,
      'os': 1,
      'qimeiParams': {
        'key': key,
        'params': params,
        'time': '$seconds',
        'nonce': nonce,
        'sign': _codec.md5(
          key,
          params,
          '${seconds * 1000}',
          nonce,
          'ZdJqM15EeO2zWc08',
          extra,
        ),
        'extra': extra,
      },
    };
    final response = await http.postJson(
      'https://api.tencentmusic.com/tme/trpc/proxy',
      request,
      headers: {
        'method': 'GetQimei',
        'service': 'trpc.tme_datasvr.qimeiproxy.QimeiProxy',
        'appid': 'qimei_qq_android',
        'user-agent': 'QQMusic',
        'timestamp': '$seconds',
        'sign': _codec.md5(
          'qimei_qq_androidpzAuCmaFAaFaHrdakPjLIEqKrGnSOOvH',
          '$seconds',
        ),
      },
    );
    if (response.status != 200) {
      throw MusicProviderException('QQ 音乐设备验证失败');
    }
    final outer = response.json();
    final rawData = outer['data'];
    Map<String, dynamic>? envelope;
    if (rawData is Map) {
      envelope = rawData.cast<String, dynamic>();
    } else if (rawData is String && rawData.isNotEmpty) {
      final decoded = jsonDecode(rawData);
      if (decoded is Map) envelope = decoded.cast<String, dynamic>();
    }
    if (envelope == null) {
      throw MusicProviderException('QQ 音乐设备验证响应异常');
    }
    final result = MusicJson.mapOrNull(envelope['data']);
    if (result == null ||
        _str(result['q16']).isEmpty ||
        _str(result['q36']).isEmpty) {
      throw MusicProviderException('QQ 音乐设备验证响应异常');
    }
    final qimei = <String, dynamic>{
      'q16': _str(result['q16']),
      'q36': _str(result['q36']),
      'savedAt': DateTime.now().millisecondsSinceEpoch,
    };
    saved['qimei'] = qimei;
    persist();
    return qimei;
  }

  Future<Map<String, dynamic>> _ensureSession() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final stale = MusicJson.mapOrNull(saved['session']);
    if (stale != null &&
        _str(stale['uid']).isNotEmpty &&
        _str(stale['sid']).isNotEmpty &&
        _sameDay(MusicJson.intOr(stale['savedAt'], 0), now)) {
      return stale;
    }
    final payload = <String, dynamic>{
      'comm': await comm(<String, dynamic>{}, includeSession: false),
      'req_0': {
        'module': 'music.getSession.session',
        'method': 'GetSession',
        'param': {
          'uid': _str(stale?['uid']),
          'vkey': 0,
          'caller': stale == null ? 2 : 1,
        },
      },
    };
    final response = await http.postJson(
      'https://u.y.qq.com/cgi-bin/musicu.fcg',
      payload,
      headers: {'User-Agent': userAgent},
    );
    final data = MusicJson.mapOrNull(qqCgiData(response.json())['session']);
    if (data == null ||
        _str(data['uid']).isEmpty ||
        _str(data['sid']).isEmpty) {
      throw MusicProviderException('QQ 音乐设备会话响应异常');
    }
    final session = <String, dynamic>{
      'uid': _str(data['uid']),
      'sid': _str(data['sid']),
      'savedAt': DateTime.now().millisecondsSinceEpoch,
    };
    saved['session'] = session;
    persist();
    return session;
  }

  Map<String, dynamic> _qimeiPayload() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final month = '${_utcFormat('yyyy-MM', now)}-01';
    final rand1 = 100000 + _codec.randomInt(900000);
    final rand2 = 100000000 + _codec.randomInt(900000000);
    const timeKeys = {
      1,
      2,
      13,
      14,
      17,
      18,
      21,
      22,
      25,
      26,
      29,
      30,
      33,
      34,
      37,
      38,
    };
    final beacon = StringBuffer();
    for (var index = 1; index <= 40; index++) {
      final String value;
      if (timeKeys.contains(index)) {
        value = '$month$rand1.$rand2';
      } else if (index == 3) {
        value = '0000000000000000';
      } else if (index == 4) {
        const alphabet = '123456789abcdef';
        value = List.generate(
          16,
          (_) => alphabet[_codec.randomInt(alphabet.length)],
        ).join();
      } else {
        value = '${_codec.randomInt(10000)}';
      }
      beacon.write('k$index:$value;');
    }
    final androidId = _str(_device['androidId']);
    final md5 = _codec.md5(androidId);
    final reserved = <String, dynamic>{
      'harmony': '0',
      'clone': '0',
      'containe': '',
      'oz': _codec.aesBase64('lvcwmSYVr2Axv1gn', androidId, 'Zs0ntDqG2jyhKN0c'),
      'oo': _codec.aesBase64('lvcwmSYVr2Axv1gn', 'V2408A', 'Zs0ntDqG2jyhKN0c'),
      'kelong': '0',
      'ip':
          '192.168.${int.parse(md5.substring(0, 2), radix: 16)}.'
          '${int.parse(md5.substring(2, 4), radix: 16) % 253 + 2}',
      'uptimes': _utcFormat(
        'yyyy-MM-dd HH:mm:ss',
        now - _codec.randomInt(14401) * 1000,
      ),
      'multiUser': '0',
      'bod': 'sun',
      'brd': 'vivo',
      'dv': 'PD2408',
      'firstLevel': '35',
      'manufact': 'vivo',
      'name': 'PD2408',
      'host': 'comdg01150014',
      'kernel':
          'Linux localhost 6.6.89-android15-8-g1f71897ac249-abogki467805059-4k '
          '#1 SMP PREEMPT Thu Dec 11 01:56:00 UTC 2025 aarch64',
      'pre': '0',
      'av': '20.9.0.8',
      'ch': '',
    };
    return <String, dynamic>{
      'androidId': androidId,
      'platformId': 1,
      'appKey': '0AND0HD6FE4HY80F',
      'appVersion': '20.9.0.8',
      'beaconIdSrc': beacon.toString(),
      'brand': 'vivo',
      'channelId': '10003505',
      'cid': '',
      'imei': _str(_device['imei']),
      'imsi': '',
      'mac': '',
      'model': 'V2408A',
      'networkType': 'wifi',
      'oaid': '',
      'osVersion': 'Android 15,level 35',
      'qimei': '',
      'qimei36': '',
      'sdkVersion': '1.2.13.6',
      'targetSdkVersion': '30',
      'audit': '',
      'userId': '{}',
      'packageId': 'com.tencent.qqmusic',
      'deviceType': 'Phone',
      'sdkName': '',
      'reserved': jsonEncode(reserved),
    };
  }

  bool _sameDay(int a, int b) {
    if (a <= 0 || a > b) return false;
    final first = DateTime.fromMillisecondsSinceEpoch(a);
    final second = DateTime.fromMillisecondsSinceEpoch(b);
    return first.year == second.year &&
        first.month == second.month &&
        first.day == second.day;
  }

  String _utcFormat(String pattern, int millis) {
    final time = DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
    String two(int value) => value.toString().padLeft(2, '0');
    return pattern
        .replaceAll('yyyy', time.year.toString().padLeft(4, '0'))
        .replaceAll('MM', two(time.month))
        .replaceAll('dd', two(time.day))
        .replaceAll('HH', two(time.hour))
        .replaceAll('mm', two(time.minute))
        .replaceAll('ss', two(time.second));
  }

  String _randomImei() {
    final digits = List.generate(14, (_) => _codec.randomInt(10));
    var sum = 0;
    for (var index = 0; index < digits.length; index++) {
      var value = digits[index];
      if (index % 2 == 1) {
        value *= 2;
        if (value > 9) value -= 9;
      }
      sum += value;
    }
    final check = (10 - sum % 10) % 10;
    return '${digits.join()}$check';
  }
}
