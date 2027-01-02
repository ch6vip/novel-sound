import 'dart:io';

import 'native_narration.dart';

/// A short filesystem transaction, shared with the Android cache owner.
/// Synthesis and network calls remain outside this protection.
abstract interface class ReadAloudSharedCache {
  static final ReadAloudSharedCache? platform = Platform.isAndroid
      ? _AndroidReadAloudSharedCache()
      : null;

  Future<bool> begin({
    required Directory root,
    required int operation,
    required int capacityBytes,
    required Set<String> pins,
  });

  Future<void> end({
    required Directory root,
    required int operation,
    required int capacityBytes,
    required Set<String> pins,
  });
}

class _AndroidReadAloudSharedCache implements ReadAloudSharedCache {
  final _session =
      'dart-${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(Object())}';

  @override
  Future<bool> begin({
    required Directory root,
    required int operation,
    required int capacityBytes,
    required Set<String> pins,
  }) => NativeNarration.cacheMaintenance(
    begin: true,
    session: _session,
    operation: operation,
    path: root.path,
    pins: pins,
    capacityBytes: capacityBytes,
  );

  @override
  Future<void> end({
    required Directory root,
    required int operation,
    required int capacityBytes,
    required Set<String> pins,
  }) async {
    if (!await NativeNarration.cacheMaintenance(
      begin: false,
      session: _session,
      operation: operation,
      path: root.path,
      pins: pins,
      capacityBytes: capacityBytes,
    )) {
      throw StateError('共享朗读缓存维护未完成');
    }
  }
}
