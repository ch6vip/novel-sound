import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/legado_http_tts_cache.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/legado_tts_speech_marks.dart';

void main() {
  final bytes = Uint8List.fromList([0x49, 0x44, 0x33, 0, 0xff, 0xfb]);
  final marks = LegadoTtsSpeechMarks.fromStoredStarts([100, 900])!;
  LegadoHttpTtsAudio audio({bool marked = true, int? byte}) =>
      LegadoHttpTtsAudio(
        bytes: byte == null ? bytes : Uint8List.fromList([byte, ...bytes]),
        contentType: 'audio/mpeg',
        speechMarks: marked ? marks : null,
      );

  group('paired timing cache', () {
    late Directory dir;
    late LegadoHttpTtsCache cache;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('tts-timing-');
      cache = LegadoHttpTtsCache(directory: () async => dir, maxBytes: 1000000);
    });
    tearDown(() async {
      await cache.trim();
      await dir.delete(recursive: true);
    });
    Future<HttpTtsCachedClip> obtain(
      String key, {
      String? bookId,
      bool marked = true,
    }) => cache.obtain(
      key: key,
      bookId: bookId,
      cancellation: BackendRequest(),
      synthesize: () async => audio(marked: marked),
    );

    test(
      'reopen and retain preserve timing without saving text or credentials',
      () async {
        final first = await obtain('reuse');
        final sidecar = File('${first.file.path}.timing');
        final payload = jsonDecode(await sidecar.readAsString()) as Map;
        expect(payload.keys.toSet(), {'version', 'audioSha256', 'startsMs'});
        final held = first.retain();
        expect(held.speechMarks?.startsMs, marks.startsMs);
        held.release();
        first.release();
        final reopened = LegadoHttpTtsCache(directory: () async => dir);
        final hit = await reopened.obtain(
          key: 'reuse',
          cancellation: BackendRequest(),
          synthesize: () => throw StateError('cache miss'),
        );
        expect(hit.speechMarks?.startsMs, marks.startsMs);
        expect((await cache.usage()).files, 1);
        expect(
          (await cache.usage()).totalBytes,
          bytes.length + await sidecar.length(),
        );
        hit.release();
      },
    );

    test(
      'mismatched or malformed timing never invalidates playable audio',
      () async {
        final first = await obtain('changed');
        final sidecar = File('${first.file.path}.timing');
        await first.file.writeAsBytes([9, ...bytes]);
        final changed = await obtain('changed');
        expect(changed.speechMarks, isNull);
        await sidecar.writeAsString('{broken');
        final broken = await obtain('changed');
        expect(broken.speechMarks, isNull);
        expect(await broken.file.exists(), isTrue);
        first.release();
        changed.release();
        broken.release();
      },
    );

    test(
      'legacy cache files remain reusable and sidecars are never audio hits',
      () async {
        final first = await obtain('legacy', marked: false);
        expect(first.speechMarks, isNull);
        first.release();
        final hit = await cache.obtain(
          key: 'legacy',
          cancellation: BackendRequest(),
          synthesize: () => throw StateError('legacy cache miss'),
        );
        expect(hit.speechMarks, isNull);
        hit.release();
        final orphan = File(
          '${dir.path}${Platform.pathSeparator}orphan.mp3.timing',
        );
        await orphan.writeAsString('{}');
        var produced = false;
        final fresh = await cache.obtain(
          key: 'orphan',
          cancellation: BackendRequest(),
          synthesize: () async {
            produced = true;
            return audio();
          },
        );
        expect(produced, isTrue);
        expect(fresh.file.path.endsWith('.mp3'), isTrue);
        fresh.release();
      },
    );

    test('concurrent writers use timing from the published audio', () async {
      final gate = Completer<LegadoHttpTtsAudio>();
      final started = Completer<void>();
      final pending = cache.obtain(
        key: 'race',
        cancellation: BackendRequest(),
        synthesize: () {
          started.complete();
          return gate.future;
        },
      );
      await started.future;
      final winner = await obtain('race', marked: false);
      gate.complete(audio(byte: 9));
      final loser = await pending;
      expect(loser.file.path, winner.file.path);
      expect(loser.speechMarks, isNull);
      expect(await loser.file.readAsBytes(), bytes);
      winner.release();
      loser.release();
    });

    test(
      'book clear keeps a pinned pair and removes it after release',
      () async {
        final clip = await obtain('book', bookId: 'one');
        final timing = File('${clip.file.path}.timing');
        final result = await cache.clearBook('one');
        expect(result.deferredFiles, 1);
        expect(await timing.exists(), isTrue);
        final retained = clip.retain();
        clip.release();
        await cache.trim();
        expect(await timing.exists(), isTrue);
        retained.release();
        await cache.trim();
        expect(await timing.exists(), isFalse);
        expect(await clip.file.exists(), isFalse);
      },
    );

    test(
      'invalidated and evicted audio delete paired timing and orphan metadata',
      () async {
        final clip = await obtain('invalid');
        final timing = File('${clip.file.path}.timing');
        await cache.invalidate(clip);
        expect(await timing.exists(), isTrue);
        clip.release();
        await cache.trim();
        expect(await timing.exists(), isFalse);
        final evicted = await obtain('evict');
        evicted.release();
        await cache.updateMaxBytes(0);
        expect(await File('${evicted.file.path}.timing').exists(), isFalse);
        final orphan = File(
          '${dir.path}${Platform.pathSeparator}missing.mp3.timing',
        );
        await orphan.writeAsString('{}');
        await cache.trim();
        expect(await orphan.exists(), isFalse);
      },
    );
  });

  group('real HTTP JSON timing response', () {
    late HttpServer server;
    HttpOverrides? overrides;
    setUp(() async {
      overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    });
    tearDown(() async {
      await server.close(force: true);
      HttpOverrides.global = overrides;
    });

    test(
      'inline and same-origin linked audio carry validated timing',
      () async {
        server.listen((request) async {
          if (request.uri.path == '/file.mp3') {
            request.response.headers.contentType = ContentType('audio', 'mpeg');
            request.response.add(bytes);
          } else {
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode({
                if (request.uri.path == '/inline')
                  'audioBase64': base64Encode(bytes)
                else
                  'audioUrl': '/file.mp3',
                'metadata': {
                  'words': [
                    {'word': '甲', 'start_ms': 100},
                    {'word': '乙', 'start_ms': 900},
                  ],
                },
              }),
            );
          }
          await request.response.close();
        });
        for (final path in ['/inline', '/linked']) {
          final rule = LegadoHttpTtsRule(
            id: path,
            name: path,
            urlRule: 'http://127.0.0.1:${server.port}$path',
            allowLocalTarget: true,
          );
          final result = await LegadoHttpTtsSynthesizer().synthesize(
            rule: rule,
            text: ' 甲\r\n\t乙。',
            rate: 1.5,
          );
          expect(result.bytes, bytes);
          expect(result.speechMarks?.startsMs, [100, 900]);
        }
      },
    );

    test('bad timing is optional and leaves inline audio playable', () async {
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'audioBase64': base64Encode(bytes),
            'words': [
              {'word': '不同正文', 'start_ms': 0, 'end_ms': 900},
            ],
          }),
        );
        await request.response.close();
      });
      final result = await LegadoHttpTtsSynthesizer().synthesize(
        rule: LegadoHttpTtsRule(
          id: 'bad',
          name: 'bad',
          urlRule: 'http://127.0.0.1:${server.port}/',
          allowLocalTarget: true,
        ),
        text: '甲乙',
        rate: 1,
      );
      expect(result.bytes, bytes);
      expect(result.speechMarks, isNull);
    });
  });
}
