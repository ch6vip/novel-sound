import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/pages/plugin_source_pages.dart';
import 'package:fqapp/services/plugin_manager.dart';

void main() {
  test(
    'InstalledPlugin detects full 5-media coverage (novel/audio/drama/motion_comic/comic)',
    () {
      const fullMedia = InstalledPlugin(
        id: 'org.fqapp.novel_official',
        name: '官方全媒体书源',
        version: '1.3.0',
        author: 'FQApp',
        description: '覆盖小说/听书/短剧/漫剧/漫画',
        zipPath: '/tmp/official.zip',
        capabilities: [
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
        ],
        httpHosts: [],
        signedRequestHosts: ['api5-normal-sinfonlineb.fqnovel.com'],
        trustLevel: 'official',
        enabled: true,
        publisher: 'official:org.fqapp',
      );

      expect(fullMedia.supportsNovelFullChain, isTrue);
      expect(fullMedia.supportsDiscover, isTrue);
      expect(fullMedia.supportsAudio, isTrue);
      expect(fullMedia.supportsDrama, isTrue);
      expect(fullMedia.supportsMotionComic, isTrue);
      expect(fullMedia.supportsComic, isTrue);
      expect(fullMedia.supportsAllFiveMediaTypes, isTrue);
    },
  );

  testWidgets(
    'PluginSourceHomeBody renders all 5 media channel chips and degrades undeclared media channels',
    (tester) async {
      const dramaOnly = InstalledPlugin(
        id: 'org.example.drama',
        name: '短剧题材发现',
        version: '1.0.0',
        author: 'fqapp',
        description: '仅声明短剧发现能力',
        zipPath: '/tmp/drama.zip',
        capabilities: ['discover', 'drama'],
        httpHosts: [],
        signedRequestHosts: ['api5-normal-sinfonlineb.fqnovel.com'],
        trustLevel: 'unsigned_third_party',
        enabled: true,
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: PluginSourceHomeBody(plugin: dramaOnly)),
        ),
      );
      await tester.pump();

      for (final label in ['小说', '听书', '短剧', '漫剧', '漫画']) {
        expect(find.text(label), findsOneWidget);
      }

      await tester.tap(
        find.byKey(const ValueKey('plugin_media_channel_comic')),
      );
      await tester.pump();
      expect(find.text('当前书源不支持「漫画频道」'), findsOneWidget);
    },
  );
}
