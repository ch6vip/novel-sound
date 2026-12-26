import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

/// Offsets are part of a mark's key. Write all destinations together, then
/// remove obsolete keys, so moving paragraph 1 to 2 and 2 to 3 loses neither.
class ReaderMarkMoves {
  final _before = <String, Map<String, dynamic>>{};
  final _after = <String, Map<String, dynamic>>{};

  bool get isEmpty => _before.isEmpty;

  void add(
    String oldKey,
    Map<String, dynamic> oldValue,
    String newKey,
    Map<String, dynamic> newValue,
  ) {
    if (oldKey == newKey && mapEquals(oldValue, newValue)) return;
    if (_after.containsKey(newKey)) throw StateError('多个标记指向同一位置');
    _before[oldKey] = oldValue;
    _after[newKey] = newValue;
  }

  Future<void> apply(Box<dynamic> box, {required bool undo}) async {
    final from = undo ? _after : _before;
    final to = undo ? _before : _after;
    for (final entry in from.entries) {
      final stored = box.get(entry.key);
      if (stored is! Map || !mapEquals(stored, entry.value)) {
        throw StateError('标记已变更，请重试');
      }
    }
    if (to.keys.any((k) => !from.containsKey(k) && box.containsKey(k))) {
      throw StateError('标记位置冲突');
    }
    await box.putAll(to);
    try {
      await box.deleteAll(from.keys.where((k) => !to.containsKey(k)));
    } catch (_) {
      await box.putAll(from);
      await box.deleteAll(to.keys.where((k) => !from.containsKey(k)));
      rethrow;
    }
  }
}
