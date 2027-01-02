import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:fqapp/services/drama_browse_preferences.dart';

void main() {
  final preferences = DramaBrowsePreferences.instance;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    preferences.resetForTest();
  });
  tearDown(preferences.resetForTest);

  test('默认全屏，双列写入后可重新载入', () async {
    await preferences.load();
    expect(preferences.recommendGrid.value, isFalse);
    expect(await preferences.setRecommendGrid(true), isTrue);
    preferences.resetForTest();
    await preferences.load();
    expect(preferences.recommendGrid.value, isTrue);
    expect(await preferences.setRecommendGrid(false), isTrue);
    preferences.resetForTest();
    await preferences.load();
    expect(preferences.recommendGrid.value, isFalse);
  });

  test('非法存储值回落全屏，显式选择优先于启动读取', () async {
    SharedPreferences.setMockInitialValues({DramaBrowsePreferences.key: 'bad'});
    await preferences.load();
    expect(preferences.recommendGrid.value, isFalse);
    preferences.resetForTest();
    final loading = preferences.load();
    await preferences.setRecommendGrid(true);
    await loading;
    expect(preferences.recommendGrid.value, isTrue);
  });

  test('写入失败仍作用当前会话并报告失败', () async {
    final platform = SharedPreferencesStorePlatform.instance;
    addTearDown(() => SharedPreferencesStorePlatform.instance = platform);
    SharedPreferencesStorePlatform.instance = _FailingStore();
    expect(await preferences.setRecommendGrid(true), isFalse);
    expect(preferences.recommendGrid.value, isTrue);
  });
}

class _FailingStore extends InMemorySharedPreferencesStore {
  _FailingStore() : super.empty();

  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      false;
}
