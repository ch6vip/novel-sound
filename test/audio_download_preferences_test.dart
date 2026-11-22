import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/audio_download_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    AudioDownloadPreferences.instance.debugReset();
  });

  test('明文导出默认开启，初始没有保存目录', () async {
    final settings = await AudioDownloadPreferences.instance.load();
    expect(settings.plainExport, isTrue);
    expect(settings.hasDirectory, isFalse);
    expect(settings.treeUri, isNull);
  });

  test('保存目录和开关会被持久化', () async {
    await AudioDownloadPreferences.instance.setDirectory(
      'content://com.android.externalstorage.documents/tree/primary%3AMusic',
      '内部存储/Music',
    );
    await AudioDownloadPreferences.instance.setPlainExport(false);

    AudioDownloadPreferences.instance.debugReset();
    final restored = await AudioDownloadPreferences.instance.load();
    expect(restored.plainExport, isFalse);
    expect(restored.treeUri, contains('primary%3AMusic'));
    expect(restored.treeLabel, '内部存储/Music');

    await AudioDownloadPreferences.instance.clearDirectory();
    AudioDownloadPreferences.instance.debugReset();
    final cleared = await AudioDownloadPreferences.instance.load();
    expect(cleared.hasDirectory, isFalse);
    expect(cleared.plainExport, isFalse);
  });
}
