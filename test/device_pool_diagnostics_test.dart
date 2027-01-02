import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/device_pool_diagnostics.dart';
import 'package:fqapp/services/user_facing_error.dart';

void main() {
  test('旧核心和端点包装的错误不能回显中文响应、路径和地址', () {
    for (final error in [
      'search failed: get device: device_register: HTTP 429 私密数据',
      'device_register: bad response: 私密数据',
      '读取失败：pool_storage: read failed /私密数据',
      '设备异常：device pool key lock poisoned 私密数据',
    ]) {
      final hint = userFacingError(ApiException(error));
      expect(hint, isNot(contains('私密数据')));
      expect(hint, contains('设备'));
    }
    expect(
      userFacingError(
        const ApiException('请求失败：get device: device_register: HTTP 429 私密数据'),
      ),
      contains('HTTP 429'),
    );
  });

  test('残缺或矛盾的健康统计不误报设备可用性', () {
    for (final ready in [-1, 3]) {
      expect(
        poolHealthSummary({
          'device_pool': {'ready': ready, 'android_count': 2},
          'devices': 2,
        }),
        ' · 设备池 2 个设备',
      );
    }
    expect(
      poolHealthSummary({
        'device_pool': {'ready': 1, 'android_count': 2, 'pending_repair': 3},
      }),
      ' · 设备池可用 1/2',
    );
    for (final total in [-1, 1.5, double.infinity]) {
      expect(poolHealthSummary({'devices': total}), isEmpty);
    }
  });

  for (final entry in {
    'Network("dns")': '域名解析',
    'Network("tls")': '证书',
    'Network("proxy")': '代理连接',
    'Network("timeout")': '连接超时',
    'Network("connect")': 'log.snssdk.com:443',
    'HTTP 403': '被拒绝',
    'HTTP 429': '过于频繁',
    'HTTP 503': 'HTTP 503',
    'HTTP 504': '网关超时',
    'json: invalid': '响应异常',
  }.entries) {
    test('注册错误 ${entry.key} 不回显响应正文', () {
      final hint = userFacingError(
        ApiException(
          'get device: device_register: ${entry.key} 隐私 https://example.invalid/private [retry_after=4]',
        ),
      );
      expect(hint, contains(entry.value));
      expect(hint, contains('4 秒后'));
      expect(hint, isNot(contains('隐私')));
      expect(hint, isNot(contains('private')));
    });
  }
  test('健康状态分别展示可用、待修复、版本停用和冷却，不将旧版总数当作可用数', () {
    expect(poolHealthSummary({'devices': 5}), ' · 设备池 5 个设备');
    expect(
      poolHealthSummary({
        'devices': 4,
        'device_pool': {
          'ready': 4,
          'android_count': 5,
          'pending_repair': 1,
          'retired_versions': 2,
          'retry_after_seconds': 8,
        },
      }),
      ' · 设备池可用 4/5 · 待修复 1 · 版本变更停用 2 · 注册冷却 8 秒',
    );
    expect(
      poolHealthSummary({
        'devices': 0,
        'device_pool': {'ready': 'bad'},
      }),
      ' · 设备池 0 个设备',
    );
  });
  test('存储错误与网络错误独立处理', () {
    expect(poolStorageHint(StateError('Linux 设备池密钥不可用')), contains('解锁'));
    expect(
      poolStorageHint('encrypted pool file authentication failed'),
      contains('勿清除'),
    );
    expect(
      poolStorageHint('Linux device pool invalid: malformed'),
      contains('备份'),
    );
    expect(poolStorageHint('pool_storage: read failed'), contains('权限'));
    expect(poolStorageHint('proxy invalid'), isNull);
    expect(
      userFacingError(
        const ApiException('get device: pool_storage: save failed'),
      ),
      contains('权限'),
    );
  });
}
