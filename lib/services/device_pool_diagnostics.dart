/// Only display known hints. Old cores may include URLs, OS paths or response
/// fragments in the same error as the registration stage.
String? poolStorageHint(Object error) {
  final text = error.toString();
  if (text.contains('Linux 设备池密钥不可用') ||
      text.contains('Linux device pool requires a confirmed key') ||
      text.contains('device pool key') ||
      text.contains('fqapp_device_pool_key_v1')) {
    return '无法读取设备池密钥。请解锁系统密钥环，确认允许访问后重试。请勿删除原密钥。';
  }
  if (text.contains('encrypted pool file') ||
      text.contains('Linux device pool invalid')) {
    return '设备池文件校验失败。请使用原系统账户和对应的密钥环，检查备份是否匹配。请勿清除应用数据，可先离线阅读。';
  }
  if (text.contains('pool_storage:') ||
      text.contains('persist re-registered device:') ||
      text.contains('device_pool.json')) {
    return '无法读写设备池。请检查存储空间和应用数据目录权限后重试。';
  }
  return null;
}

/// Errors can also arrive wrapped by an endpoint or the old native core.
/// Classify these before trusting any localized text in an upstream body.
String? devicePoolHint(Object error) {
  final message = error.toString().trim();
  if (message.contains('get device:') ||
      message.contains('device_register:') ||
      message.contains('register_key:')) {
    return _registrationHint(message);
  }
  return poolStorageHint(message);
}

String _registrationHint(String message) {
  final retry = RegExp(r'\[retry_after=(\d{1,2})\]$').firstMatch(message);
  final wait = int.tryParse(retry?.group(1) ?? '') ?? 0;
  final hint = _registrationReason(message);
  return wait > 0 && wait <= 30 ? '$hint（请在 $wait 秒后重试）' : hint;
}

String _registrationReason(String message) {
  final keyStage = message.contains('register_key: ');
  final marker = keyStage ? 'register_key: ' : 'device_register: ';
  final stage = message.indexOf(marker);
  if (stage < 0) {
    return poolStorageHint(message) ??
        (message.contains('no secret key') ? '设备密钥未就绪，请稍后重试' : '设备初始化失败，请稍后重试');
  }
  final reason = message.substring(stage + marker.length);
  final operation = keyStage ? '设备密钥登记' : '设备注册';
  final host = keyStage ? 'reading.snssdk.com' : 'log.snssdk.com';
  final status = RegExp(r'^HTTP (\d{3})\b').firstMatch(reason)?.group(1);
  if (status != null) {
    return switch (status) {
      '403' => '$operation请求被拒绝（HTTP 403），请稍后重试',
      '429' => '$operation过于频繁（HTTP 429），请稍后重试',
      '504' => '$operation网关超时（HTTP 504），请稍后重试',
      _ => '$operation服务返回异常（HTTP $status），请稍后重试',
    };
  }
  if (reason.startsWith('Network(')) {
    if (reason.startsWith('Network("dns")')) {
      return '$operation域名解析失败，请检查 $host:443 的 DNS 和拦截规则';
    }
    if (reason.startsWith('Network("tls")')) {
      return '$operation安全连接失败，请检查系统时间和网络证书配置';
    }
    if (reason.startsWith('Network("proxy")')) {
      return '$operation代理连接失败，请检查代理地址和连接状态';
    }
    if (reason.startsWith('Network("timeout")') ||
        reason.contains('request deadline exceeded')) {
      return '$operation连接超时，请检查网络后重试';
    }
    return '$operation连接失败，请检查 $host:443 的网络与拦截规则后重试，无需关闭代理';
  }
  return '$operation响应异常，请稍后重试';
}

/// A healthy local process does not guarantee a usable upstream identity.
String poolHealthSummary(Map data) {
  final pool = data['device_pool'];
  if (pool case {
    'ready': final int ready,
    'android_count': final int total,
  } when ready >= 0 && ready <= total) {
    final parts = ['设备池可用 $ready/$total'];
    for (final (key, label) in [
      ('pending_repair', '待修复'),
      ('retired_versions', '版本变更停用'),
    ]) {
      final count = pool[key];
      if (count is int &&
          count > 0 &&
          (key != 'pending_repair' || count == total - ready)) {
        parts.add('$label $count');
      }
    }
    final wait = pool['retry_after_seconds'];
    if (wait is int && wait > 0) parts.add('注册冷却 $wait 秒');
    return ' · ${parts.join(' · ')}';
  }
  final total = data['devices'];
  return total is num && total.isFinite && total >= 0 && total == total.toInt()
      ? ' · 设备池 ${total.toInt()} 个设备'
      : '';
}
