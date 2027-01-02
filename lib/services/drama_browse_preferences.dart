import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 推荐频道的浏览形态，与播放和缓存设置独立。
class DramaBrowsePreferences {
  DramaBrowsePreferences._();

  static final instance = DramaBrowsePreferences._();
  static const key = 'drama_recommend_grid';
  final recommendGrid = ValueNotifier<bool>(false);
  bool _loaded = false;

  void loadFrom(SharedPreferences preferences) {
    if (_loaded) return;
    _loaded = true;
    recommendGrid.value = preferences.get(key) == true;
  }

  Future<void> load() async {
    if (_loaded) return;
    try {
      loadFrom(await SharedPreferences.getInstance());
    } catch (_) {
      // 可选偏好读取失败时保持默认播放流，下次进入可重试。
    }
  }

  Future<bool> setRecommendGrid(bool value) async {
    _loaded = true;
    recommendGrid.value = value;
    try {
      return await (await SharedPreferences.getInstance()).setBool(key, value);
    } catch (_) {
      return false;
    }
  }

  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    recommendGrid.value = false;
  }
}
