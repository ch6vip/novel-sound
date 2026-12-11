import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/plugin_manager.dart';

void main() {
  test(
    'InstalledPlugin detects full 5-media coverage (novel/audio/drama/motion_comic/comic)',
    () {
      const fullMedia = InstalledPlugin(
        id: 'org.fqapp.novel_official',
        name: '官方全媒体书源',
        version: '1.2.0',
        author: 'FQApp',
        description: '覆盖小说/听书/短剧/漫剧/漫画',
        zipPath: '/tmp/official.zip',
        capabilities: [
          'home',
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
      );

      expect(fullMedia.supportsNovelFullChain, isTrue);
      expect(fullMedia.supportsAudio, isTrue);
      expect(fullMedia.supportsDrama, isTrue);
      expect(fullMedia.supportsMotionComic, isTrue);
      expect(fullMedia.supportsComic, isTrue);
      expect(fullMedia.supportsAllFiveMediaTypes, isTrue);
    },
  );
}
