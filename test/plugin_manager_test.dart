import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/plugin_manager_page.dart';
import 'package:fqapp/services/plugin_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const official = PluginManager.defaultOfficialPluginId;
  const retired = 'org.fqapp.short_drama_discover';
  const publisher = 'official:org.fqapp';
  const registry = 'fq_installed_plugins_v1';
  const active = 'fq_active_book_source_id_v1';
  const removed = 'fq_uninstalled_builtin_plugins_v1';
  final manager = PluginManager.instance;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PluginManager.instance.resetForTest();
  });

  tearDown(() {
    PluginManager.instance.resetForTest();
  });

  PluginInspection fakeInspect(String zipPath) {
    final text = File(zipPath).readAsStringSync();
    if (text.contains('v2.0.0')) {
      return const PluginInspection(
        id: 'org.fqapp.novel_official',
        name: '官方全媒体书源',
        version: '2.0.0',
        author: 'fqapp',
        description: '新版覆盖升级包',
        apiVersion: '1.0',
        capabilities: ['home', 'search', 'detail', 'chapters', 'content'],
        httpHosts: [],
        signedRequestHosts: ['api5-normal-sinfonlineb.fqnovel.com'],
        storage: true,
        trustLevel: 'official',
        wasmSize: 2048,
        publisher: 'official:org.fqapp',
      );
    }
    if (zipPath.contains('short_drama_discover')) {
      return const PluginInspection(
        id: 'org.fqapp.short_drama_discover',
        name: '短剧题材发现',
        version: '1.1.0',
        author: 'fqapp',
        description: '内置官方短剧发现插件',
        apiVersion: '1.0',
        capabilities: ['discover', 'drama'],
        httpHosts: [],
        signedRequestHosts: ['api5-normal-sinfonlineb.fqnovel.com'],
        storage: true,
        trustLevel: 'official',
        wasmSize: 1024,
        publisher: 'official:org.fqapp',
      );
    }
    return const PluginInspection(
      id: 'org.fqapp.novel_official',
      name: '官方全媒体书源',
      version: '1.3.0',
      author: 'fqapp',
      description: '内置官方全媒体书源',
      apiVersion: '1.0',
      capabilities: [
        'home',
        'discover',
        'search',
        'detail',
        'chapters',
        'content',
        'drama',
      ],
      httpHosts: [],
      signedRequestHosts: ['api5-normal-sinfonlineb.fqnovel.com'],
      storage: true,
      trustLevel: 'official',
      wasmSize: 1024,
      publisher: 'official:org.fqapp',
    );
  }

  void wireMocks(Directory directory) {
    manager.allowBuiltInInstallInTest = true;
    manager.documentsDirOverride = () async => directory;
    manager.assetBytesLoaderOverride = (path) async =>
        Uint8List.fromList('bundled:$path'.codeUnits);
    manager.inspectZipOverride = fakeInspect;
  }

  File privateFile(Directory root, String id, {String author = publisher}) {
    final hash = sha256.convert(utf8.encode('$id::$author'));
    return File(
      p.join(
        root.path,
        'plugin_isolated_storage',
        '$hash',
        'private_store.json',
      ),
    );
  }

  Future<Directory> seedUpgrade({
    bool? media = true,
    bool? discover = true,
    String? selected = retired,
    String discoverPublisher = publisher,
  }) async {
    final root = await Directory.systemTemp.createTemp('fq_discover_upgrade_');
    addTearDown(() => root.delete(recursive: true));
    final records = <Map<String, Object>>[];
    for (final (id, enabled) in [(official, media), (retired, discover)]) {
      if (enabled == null) continue;
      final file = File(p.join(root.path, 'plugins', id, 'plugin.zip'));
      await file.parent.create(recursive: true);
      await file.writeAsString('original:$id');
      records.add({
        'id': id,
        'version': id == official ? '1.2.3' : '1.1.0',
        'zipPath': file.path,
        'enabled': enabled,
        'publisher': id == official ? publisher : discoverPublisher,
        'trustLevel': id == official || discoverPublisher == publisher
            ? 'official'
            : 'unsigned_third_party',
        'capabilities': id == official ? ['home'] : ['discover', 'drama'],
      });
    }
    SharedPreferences.setMockInitialValues({
      registry: jsonEncode(records),
      active: ?selected,
      removed: <String>[
        if (media == null) official,
        if (discover == null) retired,
      ],
    });
    wireMocks(root);
    return root;
  }

  test(
    'the sole shipped ZIP matches the registry and includes discovery and all five channels',
    () async {
      final bundled = kBundledOfficialPlugins.single;
      expect(
        Directory('assets/plugins')
            .listSync()
            .whereType<File>()
            .where((file) => file.path.endsWith('.zip'))
            .map((file) => p.basename(file.path)),
        ['novel_official.zip'],
      );
      final zip = ZipDecoder().decodeBytes(
        await File(bundled.assetPath).readAsBytes(),
      );
      final manifest =
          jsonDecode(utf8.decode(zip.findFile('manifest.json')!.content))
              as Map;
      expect(manifest['id'], official);
      expect(manifest['publisher'], publisher);
      expect(manifest['version'], bundled.bundledVersion);
      expect(
        manifest['capabilities'],
        containsAll([
          'home',
          'discover',
          'search',
          'categories',
          'rankings',
          'detail',
          'chapters',
          'content',
          'bookReviews',
          'audio',
          'drama',
          'motion_comic',
          'comic',
        ]),
      );
      expect(
        manifest['sha256'],
        sha256.convert(zip.findFile('plugin.wasm')!.content).toString(),
      );
    },
  );

  test('PluginInspection parses signedRequestHosts and trustLevel', () {
    final info = PluginInspection.fromNative({
      'ok': true,
      'wasmSize': 102400,
      'trustLevel': 'unsigned_third_party',
      'manifest': {
        'id': 'org.fqapp.short_drama_discover',
        'name': '短剧题材发现',
        'version': '1.0.0',
        'author': 'fqapp',
        'description': 'desc',
        'apiVersion': '1.0',
        'capabilities': ['discover'],
        'permissions': {
          'httpHosts': ['api.example.com'],
          'signedRequestHosts': ['signed.example.com'],
          'storage': true,
        },
      },
    });
    expect(info.isOfficial, isFalse);
    expect(info.usesSignedRequests, isTrue);
    expect(info.signedRequestHosts, ['signed.example.com']);
    expect(info.capabilities, ['discover']);
  });

  test(
    'fresh install auto-installs built-in official plugins; supports disable, uninstall, restore defaults, and upgrade preserving data/settings',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'fq_plugin_builtin_',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final mgr = PluginManager.instance;
      wireMocks(tempDir);
      await mgr.init();
      expect(mgr.plugins.single.id, official);
      expect(mgr.activeDiscoverPlugin?.id, official);
      expect(mgr.hasMissingBuiltInPlugins, isFalse);
      expect(mgr.findById('org.fqapp.novel_official')?.isBuiltIn, isTrue);
      expect(mgr.findById('org.fqapp.novel_official')?.enabled, isTrue);

      // Simulate isolated private storage file for novel_official.
      final privateFile = File(
        p.join(
          tempDir.path,
          'plugin_isolated_storage',
          'ns_test',
          'private_store.json',
        ),
      );
      await privateFile.parent.create(recursive: true);
      await privateFile.writeAsString('{"kv":{"k":"keep_me"}}');

      await mgr.setActiveSource('org.fqapp.novel_official');

      final v2Zip = File(p.join(tempDir.path, 'novel_v2.zip'));
      await v2Zip.writeAsString('upgraded:v2.0.0');
      final upgraded = await mgr.installZip(v2Zip.path);
      expect(upgraded.version, '2.0.0');
      expect(upgraded.enabled, isTrue);
      expect(mgr.activeSourceId, 'org.fqapp.novel_official');
      expect(await privateFile.readAsString(), contains('keep_me'));

      // Also verify upgrading a disabled plugin preserves `enabled == false`.
      await mgr.setEnabled('org.fqapp.novel_official', false);
      final upgradedWhileDisabled = await mgr.installZip(v2Zip.path);
      expect(upgradedWhileDisabled.enabled, isFalse);
      await mgr.setEnabled('org.fqapp.novel_official', true);

      mgr.resetForTest();
      wireMocks(tempDir);
      await mgr.init();
      expect(await mgr.restoreDefaultPlugins(), isEmpty);
      expect(mgr.plugins.single.version, '2.0.0');

      await mgr.uninstall(official);
      expect(mgr.hasMissingBuiltInPlugins, isTrue);
      mgr.resetForTest();
      wireMocks(tempDir);
      await mgr.init();
      expect(mgr.plugins, isEmpty);
      final restored = await mgr.restoreDefaultPlugins();
      expect(restored.single.id, official);
      expect(mgr.activeDiscoverPlugin?.id, official);
      expect(mgr.hasMissingBuiltInPlugins, isFalse);
    },
  );

  test(
    'upgrade merges official namespaces, remaps selection and cleans only retired files and caches',
    () async {
      final root = await seedUpgrade();
      final prefs = await SharedPreferences.getInstance();
      const cache = 'fq_plugin_home_cache_v1_${retired}_1.1.0_drama';
      await prefs.setString(cache, 'old tiles');
      await prefs.setString('fq_plugin_home_cache_v1_other_1.0_drama', 'keep');
      final legacy = privateFile(root, retired);
      final target = privateFile(root, official);
      final unrelated = privateFile(root, retired, author: 'unsigned');
      for (final file in [legacy, target, unrelated]) {
        await file.parent.create(recursive: true);
      }
      await legacy.writeAsString(
        '{"kv":{"genre":"都市","same":"old"},"session":{"theme":"light"}}',
      );
      await target.writeAsString(
        '{"kv":{"same":"current"},"session":{"layout":"grid"}}',
      );
      await unrelated.writeAsString('untouched');
      await manager.init();
      expect(manager.plugins.single.id, official);
      expect(manager.activePlugin?.id, official);
      expect(manager.resolvePluginForItemSource(retired)?.id, official);
      expect(prefs.getString(active), official);
      expect(prefs.getString(registry), isNot(contains(retired)));
      expect(prefs.containsKey(cache), isFalse);
      expect(
        prefs.getString('fq_plugin_home_cache_v1_other_1.0_drama'),
        'keep',
      );
      expect(
        await Directory(p.join(root.path, 'plugins', retired)).exists(),
        isFalse,
      );
      expect(await legacy.parent.exists(), isFalse);
      expect(await unrelated.readAsString(), 'untouched');
      final stored = await target.readAsString();
      final merged = jsonDecode(stored);
      expect(merged['kv']['genre'], '都市');
      expect(merged['kv']['same'], 'current');
      expect(merged['kv']['discover:same'], 'old');
      expect(merged['session'], {'layout': 'grid', 'theme': 'light'});
      manager.resetForTest();
      wireMocks(root);
      await manager.init();
      expect(await target.readAsString(), stored);
      expect(manager.activeSourceId, official);
      expect(manager.plugins.single.id, official);
      final oldZip = File(p.join(root.path, 'short_drama_discover.zip'));
      await oldZip.writeAsString('retired');
      await expectLater(manager.installZip(oldZip.path), throwsStateError);
      expect(manager.plugins.single.id, official);
    },
  );

  for (final media in [true, false, null]) {
    for (final discover in [true, false, null]) {
      test(
        'independent upgrade choices: media=$media discover=$discover',
        () async {
          final root = await seedUpgrade(
            media: media,
            discover: discover,
            selected: 'other.source',
          );
          await manager.init();
          expect(manager.findById(official)?.enabled, media);
          expect(manager.findById(retired), isNull);
          expect(manager.activeSourceId, 'other.source');
          final prefs = await SharedPreferences.getInstance();
          expect(prefs.getStringList(removed), isNot(contains(retired)));
          expect(
            manager.activeDiscoverPlugin != null,
            media == true && discover == true,
          );
          if (media == null) await manager.restoreDefaultPlugins();
          if (media == false) await manager.setEnabled(official, true);
          expect(manager.activeDiscoverPlugin != null, discover == true);
          await manager.setOfficialDiscoverEnabled(discover != true);
          manager.resetForTest();
          wireMocks(root);
          await manager.init();
          expect(manager.activeDiscoverPlugin != null, discover != true);
          expect(manager.plugins.single.enabled, isTrue);
        },
      );
    }
  }

  test(
    'failed verification preserves installed ZIPs and selection until retry',
    () async {
      final root = await seedUpgrade();
      manager.inspectZipOverride = (_) => throw StateError('invalid asset');
      await manager.init();
      expect(manager.activeSourceId, retired);
      for (final id in [retired, official]) {
        expect(
          await File(manager.findById(id)!.zipPath).readAsString(),
          'original:$id',
        );
      }
      manager.resetForTest();
      wireMocks(root);
      await manager.init();
      expect(manager.plugins.single.id, official);
      expect(manager.activeSourceId, official);
    },
  );

  test(
    'unreadable storage preserves opt-out and old files until a clean restart',
    () async {
      final root = await seedUpgrade(discover: false);
      final legacy = privateFile(root, retired);
      final target = privateFile(root, official);
      await legacy.parent.create(recursive: true);
      await target.parent.create(recursive: true);
      const pending = '{"kv":{"genre":"都市"}}';
      await legacy.writeAsString(pending);
      await target.writeAsString('{');
      await manager.init();
      expect(manager.activeDiscoverPlugin, isNull);
      expect(manager.activeSourceId, retired);
      expect(await File(manager.findById(retired)!.zipPath).exists(), isTrue);
      expect(await legacy.readAsString(), pending);
      expect(await target.readAsString(), '{');

      await target.writeAsString('{"kv":{"genre":"古装","discover:genre":"悬疑"}}');
      manager.resetForTest();
      wireMocks(root);
      await manager.init();
      expect(manager.plugins.single.id, official);
      expect(manager.activeDiscoverPlugin, isNull);
      expect(await legacy.parent.exists(), isFalse);
      final saved = await target.readAsString();
      expect(jsonDecode(saved)['kv'], {
        'genre': '古装',
        'discover:genre': '悬疑',
        'discover:genre:1': '都市',
      });

      await legacy.parent.create(recursive: true);
      await legacy.writeAsString(pending);
      manager.resetForTest();
      wireMocks(root);
      await manager.init();
      expect(await target.readAsString(), saved);
      expect(await legacy.parent.exists(), isFalse);
      expect(manager.activeDiscoverPlugin, isNull);
    },
  );

  test(
    'foreign publisher sharing the old ID is not a retired official plugin',
    () async {
      await seedUpgrade(discoverPublisher: 'unsigned');
      await manager.init();
      expect(manager.activeSourceId, retired);
      expect(
        manager.resolvePluginForItemSource(retired)?.publisher,
        'unsigned',
      );
      expect(await File(manager.findById(retired)!.zipPath).exists(), isTrue);
    },
  );

  testWidgets(
    'media card restores disabled discovery without disabling search',
    (tester) async {
      await tester.runAsync(() async {
        await seedUpgrade(discover: false, selected: official);
        await manager.init();
      });
      await tester.binding.setSurfaceSize(const Size(350, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const MaterialApp(home: PluginManagerPage()));
      await tester.pumpAndSettle();
      expect(find.text('打开小说搜索'), findsOneWidget);
      expect(find.text('打开题材发现'), findsNothing);
      await tester.tap(find.text('短剧题材发现'));
      await tester.pumpAndSettle();
      expect(find.text('打开题材发现'), findsOneWidget);
      expect(find.text('打开小说搜索'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'PluginManagerPage removes plugin store and offers restore defaults + import ZIP',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(const MaterialApp(home: PluginManagerPage()));
      await tester.pumpAndSettle();

      expect(find.text('书源插件'), findsOneWidget);
      expect(find.text('导入 ZIP'), findsOneWidget);
      expect(find.text('恢复默认'), findsOneWidget);
      expect(find.text('插件商店'), findsNothing);
      expect(find.textContaining('恢复默认官方插件'), findsWidgets);
    },
  );
}
