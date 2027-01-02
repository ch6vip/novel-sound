import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum DramaAmbient {
  off('关闭', 0),
  dim('暗', .25),
  medium('中', .43),
  bright('亮', .65);

  const DramaAmbient(this.label, this.brightness);
  final String label;
  final double brightness;

  static const key = 'drama_tablet_ambient';
  static final current = ValueNotifier<DramaAmbient>(medium);

  static void load(SharedPreferences prefs) {
    final stored = prefs.get(key);
    current.value = values.firstWhere(
      (level) => level.name == stored,
      orElse: () => medium,
    );
  }

  static Future<bool> save(DramaAmbient level) async {
    current.value = level;
    try {
      final prefs = await SharedPreferences.getInstance();
      return await prefs.setString(key, level.name);
    } catch (_) {
      return false;
    }
  }
}
