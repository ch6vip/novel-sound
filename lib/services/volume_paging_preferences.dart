import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Android list paging is independent of the reader's volume-key preference.
@immutable
class VolumePagingPreferences {
  const VolumePagingPreferences({
    this.enabled = false,
    this.reverse = false,
    this.longPress = false,
    this.preferMedia = true,
    this.fraction = 0.85,
    this.previousKeys = const [92],
    this.nextKeys = const [93],
  });

  static const storageKey = 'volume_paging_preferences_v1';
  static final current = ValueNotifier<VolumePagingPreferences>(
    const VolumePagingPreferences(),
  );

  final bool enabled;
  final bool reverse;
  final bool longPress;
  final bool preferMedia;
  final double fraction;

  /// Additional Android key codes. Volume Up/Down are handled separately.
  final List<int> previousKeys;
  final List<int> nextKeys;

  static bool isValidKeyCode(int key) =>
      key > 0 &&
      key <= 338 &&
      !const {
        3,
        4,
        24,
        25,
        26,
        164,
        187,
        219,
        231,
        280,
        281,
        282,
        283,
      }.contains(key);

  String? get validationError {
    if (!fraction.isFinite || fraction < 0.25 || fraction > 1.0) {
      return '翻屏距离应在 25% 到 100% 之间';
    }
    if ([...previousKeys, ...nextKeys].any((key) => !isValidKeyCode(key))) {
      return '请输入有效 Android 键码，音量键和系统导航键不可自定义';
    }
    if (previousKeys.any(nextKeys.contains)) return '上一屏和下一屏不能使用相同键码';
    return null;
  }

  VolumePagingPreferences copyWith({
    bool? enabled,
    bool? reverse,
    bool? longPress,
    bool? preferMedia,
    double? fraction,
    List<int>? previousKeys,
    List<int>? nextKeys,
  }) => VolumePagingPreferences(
    enabled: enabled ?? this.enabled,
    reverse: reverse ?? this.reverse,
    longPress: longPress ?? this.longPress,
    preferMedia: preferMedia ?? this.preferMedia,
    fraction: fraction ?? this.fraction,
    previousKeys: List.unmodifiable(previousKeys ?? this.previousKeys),
    nextKeys: List.unmodifiable(nextKeys ?? this.nextKeys),
  );

  static void load(SharedPreferences prefs) {
    var value = const VolumePagingPreferences();
    try {
      final raw = prefs.get(storageKey);
      if (raw is String) {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        value = VolumePagingPreferences(
          enabled: map['enabled'] as bool? ?? false,
          reverse: map['reverse'] as bool? ?? false,
          longPress: map['longPress'] as bool? ?? false,
          preferMedia: map['preferMedia'] as bool? ?? true,
          fraction: (map['fraction'] as num?)?.toDouble() ?? 0.85,
          previousKeys: List.unmodifiable(
            ((map['previousKeys'] as List?) ?? const [92]).cast<int>().toSet(),
          ),
          nextKeys: List.unmodifiable(
            ((map['nextKeys'] as List?) ?? const [93]).cast<int>().toSet(),
          ),
        );
        if (value.validationError != null) {
          value = const VolumePagingPreferences();
        }
      }
    } catch (_) {
      // Corrupt or incompatible optional settings always leave interception off.
    }
    current.value = value;
  }

  Future<bool> save([SharedPreferences? preferences]) async {
    if (validationError != null) return false;
    final next = copyWith(
      previousKeys: previousKeys.toSet().toList(),
      nextKeys: nextKeys.toSet().toList(),
    );
    try {
      final prefs = preferences ?? await SharedPreferences.getInstance();
      final saved = await prefs.setString(
        storageKey,
        jsonEncode({
          'enabled': next.enabled,
          'reverse': next.reverse,
          'longPress': next.longPress,
          'preferMedia': next.preferMedia,
          'fraction': next.fraction,
          'previousKeys': next.previousKeys,
          'nextKeys': next.nextKeys,
        }),
      );
      if (saved) current.value = next;
      return saved;
    } catch (_) {
      return false;
    }
  }
}
