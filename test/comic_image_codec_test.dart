import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/services/chapter_illustration_download.dart';
import 'package:fqapp/widgets/comic/comic_image_tile.dart';
import 'package:fqapp/widgets/reader/heif_illustration_provider.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// Synthetic 2x3 white rectangles; no recorded image or signed URL.
const jpeg =
    '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAMCAgICAgMCAgIDAwMDBAYEBAQEBAgGBgUGCQgKCgkICQkKDA8MCgsOCwkJDRENDg8QEBEQCgwSExIQEw8QEBD/wAALCAADAAIBAREA/8QAFAABAAAAAAAAAAAAAAAAAAAACf/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8AVN//2Q==';
const webp = 'UklGRiQAAABXRUJQVlA4IBgAAAAwAQCdASoCAAMAAgA0JaQAA3AA/vuUAAA=';
const png =
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAADAQAAAACRkeMsAAAADElEQVQI12M4wACEAAbGAkG5zgcjAAAAAElFTkSuQmCC';

Future<Size> dimensions(ImageProvider provider) async {
  final result = Completer<Size>();
  final stream = provider.resolve(ImageConfiguration.empty);
  final listener = ImageStreamListener((info, _) {
    result.complete(
      Size(info.image.width.toDouble(), info.image.height.toDouble()),
    );
    info.dispose();
  }, onError: result.completeError);
  stream.addListener(listener);
  try {
    return await result.future;
  } finally {
    stream.removeListener(listener);
    await provider.evict();
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const page = ComicImage(
    url: 'https://example.test/_session/fake-capability/page.heic',
    headers: {'X-Test': 'fake-header'},
  );
  test(
    'extensionless offline HEIC uses bounded WIC for page and preview',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/0001');
      await file.writeAsBytes([
        0,
        0,
        0,
        16,
        ...'ftypheic'.codeUnits,
        0,
        0,
        0,
        0,
      ]);
      final local = ComicImage.local(file.path);
      const channel = MethodChannel('fqapp/heic_images');
      final calls = <(int, int)>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add((
          call.arguments['maxWidth'] as int,
          call.arguments['maxHeight'] as int,
        ));
        return {'png': base64Decode(png)};
      });
      addTearDown(
        () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      for (final provider in [
        defaultComicImageProvider(local, useHeifBridge: true),
        comicPreviewProvider(local, useHeifBridge: true),
      ]) {
        expect(await dimensions(provider), const Size(2, 3));
      }
      expect(calls, [(2048, 8192), (240, 320)]);
    },
  );
  test(
    'JPEG and WebP under HEIC name use native codec, no poster cache',
    () async {
      for (final body in [jpeg, webp]) {
        final bytes = base64Decode(body);
        await verifyChapterIllustration(bytes);
        final provider =
            defaultComicImageProvider(page, useHeifBridge: true)
                as HeifIllustrationProvider;
        expect(provider.url, isNot(contains('fake')));
        await http.runWithClient(
          () async {
            expect(await dimensions(provider), const Size(2, 3));
          },
          () => MockClient((request) async {
            expect(request.headers['X-Test'], 'fake-header');
            expect(request.url.toString(), page.url);
            return http.Response.bytes(bytes, 200);
          }),
        );
      }
    },
  );
  test(
    'Windows bridge preserves signed page expiry without leaking the URL',
    () async {
      final provider =
          comicPreviewProvider(page, useHeifBridge: true)
              as HeifIllustrationProvider;
      await http.runWithClient(() async {
        await expectLater(
          provider.loader!(provider.url),
          throwsA(
            isA<NetworkImageLoadException>()
                .having((e) => e.statusCode, 'status', 403)
                .having(
                  (e) => e.uri.toString(),
                  'uri',
                  isNot(contains('fake')),
                ),
          ),
        );
      }, () => MockClient((_) async => http.Response('', 403)));
    },
  );
  test('invalid HTTP 200 bytes cannot pass download verification', () async {
    for (final bytes in [
      Uint8List(0),
      utf8.encode('<html>failure</html>'),
      Uint8List.fromList([1, 2, 3]),
    ]) {
      await expectLater(verifyChapterIllustration(bytes), throwsA(anything));
    }
  });
}
