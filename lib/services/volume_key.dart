import 'package:flutter/services.dart';

import 'platform_channel.dart';

/// Only the topmost active reader or list owns Android's key dispatch.
/// An outgoing route may be disposed after the next one has registered.
class VolumeKeyService {
  static final instance = VolumeKeyService._();
  static const _channel = AppMethodChannel('fqapp/volume-key');
  final _bindings =
      <Object, ({void Function(int) page, Map<String, Object> config})>{};

  VolumeKeyService._() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'volumeKey' && _bindings.isNotEmpty) {
        final direction = call.arguments as int?;
        if (direction == 1 || direction == -1) {
          _bindings.values.last.page(direction!);
        }
      }
    });
  }

  Future<void> release(Object owner) async {
    if (_bindings.isEmpty) return;
    final active = _bindings.keys.last == owner;
    _bindings.remove(owner);
    if (active) await _sync();
  }

  Future<void> setEnabled(
    bool enabled, {
    required Object owner,
    required void Function(int) onPage,
    bool volumeKeys = true,
    bool longPress = false,
    bool preferMedia = false,
    List<int> previousKeys = const [],
    List<int> nextKeys = const [],
  }) {
    if (!enabled) return release(owner);
    _bindings[owner] = (
      page: onPage,
      config: {
        'enabled': true,
        'volumeKeys': volumeKeys,
        'longPress': longPress,
        'preferMedia': preferMedia,
        'previousKeys': previousKeys,
        'nextKeys': nextKeys,
      },
    );
    return _sync();
  }

  Future<void> _sync() async {
    try {
      await _channel.invokeMethod<void>(
        'setEnabled',
        _bindings.isEmpty
            ? const {'enabled': false}
            : _bindings.values.last.config,
      );
    } on MissingPluginException {
      // No native handler on desktop.
    } on PlatformException {
      // A channel error must not interrupt reading.
    }
  }
}
