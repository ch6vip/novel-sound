import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';
import 'package:fqapp/services/legado_http_tts_synthesizer.dart';
import 'package:fqapp/services/legado_tts_stream_protocol.dart';

void main() {
  final audio = Uint8List.fromList([73, 68, 51, 4, 0, 0]);
  group('bounded stream protocol', () {
    test(
      'text rules support array paths, outbound messages, timing and completion',
      () {
        final protocol = LegadoTtsStreamProtocol(
          text: '甲乙',
          config: {
            'openMessages': [
              {'synthesize': '甲乙'},
            ],
            'textRules': [
              {
                'matchPath': 'type',
                'equals': 'audio',
                'audioPath': r'$.chunks[0].bytes',
              },
              {
                'matchPath': 'type',
                'equals': 'finish',
                'finish': true,
                'sendMessages': ['ack'],
              },
            ],
          },
        );
        expect(protocol.openMessages, ['{"synthesize":"甲乙"}']);
        for (var i = 0; i < 2; i++) {
          protocol.text(
            jsonEncode({
              'type': 'audio',
              'chunks': [
                {'bytes': base64Encode(audio.sublist(i * 3, (i + 1) * 3))},
              ],
              'words': [
                {'word': i == 0 ? '甲' : '乙', 'start_ms': i == 0 ? 100 : 900},
              ],
            }),
          );
        }
        expect(protocol.text('{"type":"finish"}'), ['ack']);
        expect(protocol.finished, isTrue);
        expect(protocol.finishAudio(), audio);
        expect(protocol.marks.complete()?.startsMs, [100, 900]);
        expect(
          LegadoTtsStreamProtocol.atPath({
            'a': [1],
          }, r'$.a[9]'),
          isNull,
        );
        expect(
          LegadoTtsStreamProtocol.atPath({
            'a': [1],
          }, r'$.a[0]junk'),
          isNull,
        );
      },
    );
    test('PCM receives an accurate WAV header and rejects partial frames', () {
      final protocol = LegadoTtsStreamProtocol(
        text: '甲',
        config: {
          'pcm': {'sampleRate': 16000},
        },
      );
      protocol.append([1, 0, 2, 0]);
      final wav = protocol.finishAudio();
      expect(ascii.decode(wav.sublist(0, 4)), 'RIFF');
      expect(ByteData.sublistView(wav).getUint32(40, Endian.little), 4);
      expect(wav.sublist(44), [1, 0, 2, 0]);
      final partial = LegadoTtsStreamProtocol(
        text: '甲',
        config: {
          'pcm': {'sampleRate': 16000},
        },
      )..append([1]);
      expect(partial.finishAudio, throwsFormatException);
    });
    test(
      'PCM chunks contain whole frames and cannot mutate final WAV data',
      () {
        final protocol = LegadoTtsStreamProtocol(
          text: '甲',
          config: {
            'pcm': {'sampleRate': 16000, 'channels': 2},
          },
          capturePcm: true,
        );
        protocol.binary([1, 0, 2]);
        expect(protocol.takePcmChunk(), isEmpty);
        protocol.binary([0, 3, 0, 4, 0]);
        final chunk = protocol.takePcmChunk();
        expect(chunk, [1, 0, 2, 0, 3, 0, 4, 0]);
        chunk.fillRange(0, chunk.length, 255);
        expect(protocol.finishAudio().sublist(44), [1, 0, 2, 0, 3, 0, 4, 0]);
      },
    );
    test('failed text events never commit or expose their audio', () {
      final protocol = LegadoTtsStreamProtocol(
        text: '甲',
        config: {
          'pcm': {'sampleRate': 16000},
          'textRules': [
            {'matchPath': 'audio', 'audioPath': 'audio', 'finish': true},
            {'matchPath': 'error', 'errorPath': 'error'},
          ],
        },
        capturePcm: true,
      );
      expect(
        () => protocol.text('{"audio":"AQA=","error":"private-token"}'),
        throwsFormatException,
      );
      expect(protocol.audioBytes, 0);
      expect(protocol.takePcmChunk(), isEmpty);
      expect(protocol.finished, isFalse);
      expect(() => protocol.binary([1, -1]), throwsFormatException);
      expect(protocol.audioBytes, 0);
    });
    test('only valid PCM16 playback formats expose early chunks', () {
      for (final format in [
        {'sampleRate': 7999},
        {'sampleRate': 192001},
        {'sampleRate': '16000'},
        {'sampleRate': 16000.0},
        {'sampleRate': 16000, 'channels': 3},
        {'sampleRate': 16000, 'channels': 1.0},
        {'sampleRate': 16000, 'bitsPerSample': 8},
        {'sampleRate': 16000, 'bitsPerSample': 16.0},
      ]) {
        final protocol = LegadoTtsStreamProtocol(
          text: '甲',
          config: {'pcm': format},
          capturePcm: true,
        )..binary([1, 0, 2, 0, 3, 0]);
        expect(protocol.pcmFormat, isNull, reason: '$format');
        expect(protocol.takePcmChunk(), isEmpty, reason: '$format');
      }
      final fileOnly = LegadoTtsStreamProtocol(
        text: '甲',
        config: {
          'pcm': {'sampleRate': 16000, 'bitsPerSample': 8},
        },
        capturePcm: true,
      )..binary([1, 2]);
      expect(fileOnly.finishAudio().sublist(44), [1, 2]);
    });
    test(
      'limits and server error rules fail without revealing server text',
      () {
        final protocol = LegadoTtsStreamProtocol(
          text: '甲',
          config: {'maxAudioBytes': 2},
        );
        expect(() => protocol.binary([1, 2, 3]), throwsFormatException);
        final errors = LegadoTtsStreamProtocol(
          text: '甲',
          config: {
            'textRules': [
              {'matchPath': 'code', 'notEquals': 0, 'errorPath': 'secret'},
            ],
          },
        );
        expect(
          () => errors.text('{"code":1,"secret":"token=private"}'),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              isNot(contains('private')),
            ),
          ),
        );
      },
    );
  });

  test('streaming entry preserves existing synthesis overrides', () async {
    final synthesizer = _OverrideSynthesizer();
    final cancellation = BackendRequest();
    var callbacks = 0;
    final result = await synthesizer.synthesizeStreaming(
      rule: const LegadoHttpTtsRule(
        id: 'override',
        name: 'override',
        urlRule: 'https://8.8.8.8/',
      ),
      text: '甲',
      rate: 1,
      cancellation: cancellation,
      onPcm: (_, _, _) async => callbacks++,
    );
    expect(synthesizer.cancellation, same(cancellation));
    expect(synthesizer.calls, 1);
    expect(callbacks, 0);
    expect(result.bytes, [1, 2]);
  });

  group('real SSE and WebSocket transport', () {
    late HttpServer server;
    HttpOverrides? overrides;
    final sockets = <WebSocket>[];
    setUp(() async {
      overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    });
    tearDown(() async {
      for (final socket in sockets) {
        await socket.close();
      }
      sockets.clear();
      await server.close(force: true);
      HttpOverrides.global = overrides;
    });
    LegadoHttpTtsRule rule(
      String path, {
      bool ws = false,
      bool local = true,
      Map<String, dynamic> options = const {},
    }) => LegadoHttpTtsRule(
      id: path,
      name: path,
      allowLocalTarget: local,
      urlRule:
          '${ws ? 'ws' : 'http'}://127.0.0.1:${server.port}$path,${jsonEncode(options)}',
    );

    for (final transport in ['http', 'sse', 'websocket']) {
      test(
        '$transport streams split encoded signatures and isolates the cache',
        () async {
          final first = Completer<void>(), release = Completer<void>();
          final seen = <int>[];
          final chunks = [
            [0xff],
            [0xf1, 0x50, 0x80, 1, 0x1f, 0xfc, 1],
            [0xff, 0xf1, 0x50, 0x80, 1, 0x1f, 0xfc, 2],
          ];
          final expected = chunks.expand((c) => c).toList();
          server.listen((request) async {
            if (transport == 'websocket') {
              final socket = await WebSocketTransformer.upgrade(request);
              sockets.add(socket);
              socket.add(chunks.first);
              socket.add(chunks[1]);
              await first.future;
              socket.add(chunks.last);
              socket.add('{"done":true}');
            } else {
              final out = request.response..bufferOutput = false;
              final sse = transport == 'sse';
              out.headers.contentType = sse
                  ? ContentType('text', 'event-stream')
                  : ContentType('audio', 'aac');
              for (var i = 0; i < chunks.length; i++) {
                if (i == 2) await first.future;
                if (sse) {
                  out.write('data: {"audio":"${base64Encode(chunks[i])}"}\n\n');
                } else {
                  out.add(chunks[i]);
                }
                await out.flush();
              }
              if (sse) out.write('data: [DONE]\n\n');
              await out.close();
            }
          });
          final pending = LegadoHttpTtsSynthesizer().synthesizeStreaming(
            rule: rule('/encoded', ws: transport == 'websocket'),
            text: '甲',
            rate: 1,
            cancellation: BackendRequest(),
            onPcm: (_, _, _) async => fail('compressed bytes reached PCM'),
            onEncoded: (type, bytes) async {
              seen.addAll(bytes);
              bytes.fillRange(0, bytes.length, 0);
              if (!first.isCompleted) {
                first.complete();
                await release.future;
              }
            },
          );
          try {
            await first.future.timeout(const Duration(seconds: 5));
            expect(seen, expected.take(8));
            release.complete();
            final result = await pending;
            expect(result.bytes, expected);
            expect(seen, expected);
            expect(result.extension, 'aac');
          } finally {
            if (!first.isCompleted) first.complete();
            if (!release.isCompleted) release.complete();
          }
        },
      );
    }

    test(
      'encoded probing never receives JSON errors, malformed events or WAV',
      () async {
        server.listen((request) async {
          final out = request.response..bufferOutput = false;
          out.headers.contentType = ContentType('text', 'event-stream');
          if (request.uri.path == '/invalid') {
            out.write('data: {"audio":[73,68,51,4],"error":"invalid"}\n\n');
          } else {
            out.write(
              'data: {"audio":[82,73,70,70,0,0,0,0,87,65,86,69]}\n\ndata: [DONE]\n\n',
            );
          }
          await out.close();
        });
        var sent = 0;
        Future<LegadoHttpTtsAudio> synth(String path) =>
            LegadoHttpTtsSynthesizer().synthesizeStreaming(
              rule: rule(path),
              text: '甲',
              rate: 1,
              cancellation: BackendRequest(),
              onEncoded: (_, _) async => sent++,
              onPcm: (_, _, _) async => sent++,
            );
        await expectLater(
          synth('/invalid'),
          throwsA(isA<LegadoHttpTtsException>()),
        );
        expect((await synth('/wav')).extension, 'wav');
        expect(sent, 0);
      },
    );

    test(
      'SSE publishes before completion and awaits each PCM consumer',
      () async {
        final first = Completer<void>(), release = Completer<void>();
        final chunks = <List<int>>[];
        var completed = false;
        server.listen((request) async {
          // Dart HttpServer may buffer this tiny event until the next write
          // even after flush. A streaming endpoint must send it immediately.
          request.response.bufferOutput = false;
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          for (var i = 0; i < 2; i++) {
            request.response.write(
              'data: ${jsonEncode({
                'audio': base64Encode([i + 1, 0]),
                'words': [
                  {'word': i == 0 ? '甲' : '乙', 'start_ms': i == 0 ? 100 : 900},
                ],
              })}\n\n',
            );
            await request.response.flush();
            if (i == 0) await first.future;
          }
          request.response.write('data: [DONE]\n\n');
          await request.response.close();
        });
        final pending = LegadoHttpTtsSynthesizer()
            .synthesizeStreaming(
              rule: rule(
                '/pcm-sse',
                options: {
                  'stream': {
                    'pcm': {'sampleRate': 16000},
                  },
                },
              ),
              text: '甲乙',
              rate: 1,
              cancellation: BackendRequest(),
              onPcm: (rate, channels, bytes) async {
                expect(rate, 16000);
                expect(channels, 1);
                chunks.add(List<int>.of(bytes));
                bytes.fillRange(0, bytes.length, 255);
                if (chunks.length == 1) {
                  first.complete();
                  await release.future;
                }
              },
            )
            .then((audio) {
              completed = true;
              return audio;
            });
        try {
          await first.future.timeout(const Duration(seconds: 3));
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(chunks, [
            [1, 0],
          ]);
          expect(completed, isFalse);
          release.complete();
          final result = await pending;
          expect(chunks, [
            [1, 0],
            [2, 0],
          ]);
          expect(result.bytes.sublist(44), [1, 0, 2, 0]);
          expect(result.contentType, 'audio/wav');
          expect(result.speechMarks?.startsMs, [100, 900]);
        } finally {
          if (!first.isCompleted) first.complete();
          if (!release.isCompleted) release.complete();
        }
      },
    );

    test(
      'WebSocket publishes PCM before done and applies consumer backpressure',
      () async {
        final first = Completer<void>(), release = Completer<void>();
        final chunks = <List<int>>[];
        var completed = false;
        server.listen((request) async {
          final socket = await WebSocketTransformer.upgrade(request);
          sockets.add(socket);
          socket.add([1, 0]);
          await first.future;
          socket.add([2, 0]);
          socket.add('{"words":[{"word":"甲乙","start_ms":100,"end_ms":1700}]}');
          socket.add('{"done":true}');
        });
        final pending = LegadoHttpTtsSynthesizer()
            .synthesizeStreaming(
              rule: rule(
                '/pcm-ws',
                ws: true,
                options: {
                  'websocket': {
                    'pcm': {'sampleRate': 16000},
                  },
                },
              ),
              text: '甲乙',
              rate: 1,
              cancellation: BackendRequest(),
              onPcm: (rate, channels, bytes) async {
                expect((rate, channels), (16000, 1));
                chunks.add(List<int>.of(bytes));
                if (chunks.length == 1) {
                  first.complete();
                  await release.future;
                }
              },
            )
            .then((audio) {
              completed = true;
              return audio;
            });
        try {
          await first.future.timeout(const Duration(seconds: 3));
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(chunks, [
            [1, 0],
          ]);
          expect(completed, isFalse);
          release.complete();
          final result = await pending;
          expect(chunks, [
            [1, 0],
            [2, 0],
          ]);
          expect(result.bytes.sublist(44), [1, 0, 2, 0]);
          expect(result.speechMarks?.startsMs, [100, 900]);
        } finally {
          if (!first.isCompleted) first.complete();
          if (!release.isCompleted) release.complete();
        }
      },
    );

    for (final ws in [false, true]) {
      final transport = ws ? 'WebSocket' : 'SSE';
      for (final payload in [
        '{"audio":"AQA=","error":"private-token"}',
        '{"audio":[1,-1],"done":true}',
        '{"audio":"AQ==","done":true}',
        '{"audio":"AQID","done":true}',
      ]) {
        test(
          '$transport rejects invalid events before publishing PCM $payload',
          () async {
            var callbacks = 0;
            final closed = Completer<int?>();
            server.listen((request) async {
              if (ws) {
                final socket = await WebSocketTransformer.upgrade(request);
                sockets.add(socket);
                socket.listen(
                  null,
                  onDone: () => closed.complete(socket.closeCode),
                );
                socket.add(payload);
                socket.add('{"done":true}');
              } else {
                request.response.headers.contentType = ContentType(
                  'text',
                  'event-stream',
                );
                request.response.write('data: $payload\n\ndata: [DONE]\n\n');
                await request.response.close();
              }
            });
            await expectLater(
              LegadoHttpTtsSynthesizer().synthesizeStreaming(
                rule: rule(
                  '/invalid',
                  ws: ws,
                  options: {
                    ws ? 'websocket' : 'stream': {
                      'pcm': {'sampleRate': 16000},
                    },
                  },
                ),
                text: '甲',
                rate: 1,
                cancellation: BackendRequest(),
                onPcm: (_, _, _) async => callbacks++,
              ),
              throwsA(
                isA<LegadoHttpTtsException>().having(
                  (error) => error.message,
                  'message',
                  isNot(contains('private-token')),
                ),
              ),
            );
            expect(callbacks, 0);
            if (ws) {
              expect(
                await closed.future.timeout(const Duration(seconds: 3)),
                1000,
              );
            }
          },
        );
      }

      test('$transport invalid PCM metadata never produces a chunk', () async {
        var callbacks = 0;
        server.listen((request) async {
          if (ws) {
            final socket = await WebSocketTransformer.upgrade(request);
            sockets.add(socket);
            socket.add([1, 0]);
            socket.add('{"done":true}');
          } else {
            request.response.headers.contentType = ContentType(
              'text',
              'event-stream',
            );
            request.response.write('data: {"audio":"AQA=","done":true}\n\n');
            await request.response.close();
          }
        });
        await expectLater(
          LegadoHttpTtsSynthesizer().synthesizeStreaming(
            rule: rule(
              '/invalid-format',
              ws: ws,
              options: {
                ws ? 'websocket' : 'stream': {
                  'pcm': {'sampleRate': '16000'},
                },
              },
            ),
            text: '甲',
            rate: 1,
            cancellation: BackendRequest(),
            onPcm: (_, _, _) async => callbacks++,
          ),
          throwsA(isA<LegadoHttpTtsException>()),
        );
        expect(callbacks, 0);
      });

      test(
        '$transport rejects response MIME before any PCM callback',
        () async {
          var callbacks = 0;
          server.listen((request) async {
            if (ws) {
              final socket = await WebSocketTransformer.upgrade(request);
              sockets.add(socket);
              socket.add([1, 0]);
              socket.add('{"done":true}');
            } else {
              request.response.headers.contentType = ContentType(
                'text',
                'event-stream',
              );
              request.response.write('data: {"audio":"AQA=","done":true}\n\n');
              await request.response.close();
            }
          });
          await expectLater(
            LegadoHttpTtsSynthesizer().synthesizeStreaming(
              rule: rule(
                '/mime',
                ws: ws,
                options: {
                  ws ? 'websocket' : 'stream': {
                    'pcm': {'sampleRate': 16000},
                  },
                },
              ).copyWith(contentType: 'audio/mpeg'),
              text: '甲',
              rate: 1,
              cancellation: BackendRequest(),
              onPcm: (_, _, _) async => callbacks++,
            ),
            throwsA(isA<LegadoHttpTtsException>()),
          );
          expect(callbacks, 0);
        },
      );

      test(
        '$transport cancellation interrupts a blocked PCM consumer',
        () async {
          final first = Completer<void>(), release = Completer<void>();
          final cancellation = BackendRequest();
          var callbacks = 0;
          server.listen((request) async {
            if (ws) {
              final socket = await WebSocketTransformer.upgrade(request);
              sockets.add(socket);
              socket.add([1, 0]);
              socket.add([2, 0]);
              socket.add('{"done":true}');
            } else {
              request.response.headers.contentType = ContentType(
                'text',
                'event-stream',
              );
              request.response.write('data: {"audio":"AQA="}\n\n');
              request.response.write('data: {"audio":"AgA="}\n\n');
              request.response.write('data: [DONE]\n\n');
              await request.response.close();
            }
          });
          final pending = LegadoHttpTtsSynthesizer().synthesizeStreaming(
            rule: rule(
              '/cancel-pcm',
              ws: ws,
              options: {
                ws ? 'websocket' : 'stream': {
                  'pcm': {'sampleRate': 16000},
                },
              },
            ),
            text: '甲',
            rate: 1,
            cancellation: cancellation,
            onPcm: (_, _, _) async {
              callbacks++;
              if (!first.isCompleted) first.complete();
              await release.future;
            },
          );
          final rejected = expectLater(
            pending,
            throwsA(isA<BackendRequestAborted>()),
          );
          try {
            await first.future.timeout(const Duration(seconds: 3));
            cancellation.cancel();
            await rejected.timeout(const Duration(seconds: 3));
            expect(callbacks, 1);
          } finally {
            release.complete();
          }
        },
      );
    }

    for (final published in [false, true]) {
      test(
        'interrupted encoded probe retries only before playback (published=$published)',
        () async {
          final received = Completer<void>();
          var requests = 0, callbacks = 0, resets = 0;
          const good = [73, 68, 51, 4, 0, 0, 0, 0, 0, 0, 1, 2, 3];
          server.listen((request) async {
            final out = request.response;
            out.headers.contentType = ContentType('audio', 'mpeg');
            if (++requests == 1) {
              out.contentLength = 999;
              final socket = await out.detachSocket(writeHeaders: true);
              socket.add([73, 68, 51, 3]);
              await socket.flush();
              await received.future;
              socket.destroy();
            } else {
              out.add(good);
              await out.close();
            }
          });
          final pending = LegadoHttpTtsSynthesizer().synthesizeStreaming(
            rule: rule('/interrupted', options: {'retry': 1}),
            text: '甲',
            rate: 1,
            cancellation: BackendRequest(),
            onPcm: (_, _, _) async => fail('expected encoded bytes'),
            onEncoded: (_, bytes) async {
              callbacks++;
              if (!received.isCompleted) received.complete();
            },
            discardProbe: () async {
              resets++;
              return !published;
            },
          );
          if (published) {
            await expectLater(pending, throwsA(isA<LegadoHttpTtsException>()));
          } else {
            expect((await pending).bytes, good);
          }
          expect(callbacks, 1);
          expect(resets, 1);
          expect(requests, published ? 1 : 2);
        },
      );
    }

    test(
      'SSE transport failure cannot retry after a PCM chunk was delivered',
      () async {
        final received = Completer<void>();
        var requests = 0, callbacks = 0;
        server.listen((request) async {
          requests++;
          final body = utf8.encode('data: {"audio":"AQA="}\n\n');
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
          );
          request.response.contentLength = body.length + 1000;
          final socket = await request.response.detachSocket(
            writeHeaders: true,
          );
          socket.add(body);
          await socket.flush();
          await received.future;
          socket.destroy();
        });
        await expectLater(
          LegadoHttpTtsSynthesizer().synthesizeStreaming(
            rule: rule(
              '/interrupted',
              options: {
                'retry': 2,
                'stream': {
                  'pcm': {'sampleRate': 16000},
                  'finishOnEof': false,
                },
              },
            ),
            text: '甲',
            rate: 1,
            cancellation: BackendRequest(),
            onPcm: (_, _, _) async {
              callbacks++;
              if (!received.isCompleted) received.complete();
            },
          ),
          throwsA(isA<LegadoHttpTtsException>()),
        );
        expect(callbacks, 1);
        expect(requests, 1);
      },
    );

    test(
      'one synthesizer isolates concurrent streaming callbacks by request',
      () async {
        server.listen((request) async {
          final value = request.uri.path == '/a' ? 1 : 2;
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
          );
          request.response.write(
            'data: {"audio":"${base64Encode([value, 0])}","done":true}\n\n',
          );
          await request.response.close();
        });
        final synthesizer = LegadoHttpTtsSynthesizer();
        final chunks = <String, List<int>>{};
        final results = await Future.wait([
          for (final path in ['/a', '/b'])
            synthesizer.synthesizeStreaming(
              rule: rule(
                path,
                options: {
                  'stream': {
                    'pcm': {'sampleRate': 16000},
                  },
                },
              ),
              text: '甲',
              rate: 1,
              cancellation: BackendRequest(),
              onPcm: (_, _, bytes) async => chunks[path] = List<int>.of(bytes),
            ),
        ]);
        expect(chunks, {
          '/a': [1, 0],
          '/b': [2, 0],
        });
        expect(results[0].bytes.sublist(44), [1, 0]);
        expect(results[1].bytes.sublist(44), [2, 0]);
      },
    );

    test(
      'WebSocket JSON templates escape text once in both message phases',
      () {
        const text = r'他说："看看 C:\书架"';
        final request = LegadoHttpTtsSynthesizer.prepareRequest(
          rule: rule(
            '/ws',
            ws: true,
            options: {
              'websocket': {
                'openMessages': [
                  '{"text":"{{speakText}}"}',
                  {'text': '{{speakText}}'},
                ],
                'textRules': [
                  {
                    'sendMessages': ['[{{speakText}}]'],
                  },
                ],
              },
            },
          ),
          text: text,
          rate: 1,
        );
        final config = request['websocket'] as Map;
        final messages = LegadoTtsStreamProtocol.messages(
          config['openMessages'],
        );
        expect(messages, [
          jsonEncode({'text': text}),
          jsonEncode({'text': text}),
        ]);
        expect(config['textRules'].first['sendMessages'], [
          jsonEncode([text]),
        ]);
      },
    );

    test(
      'SSE gathers split audio, multiline JSON and successive timing fragments',
      () async {
        server.listen((request) async {
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          request.response.write(': heartbeat\r\n\r\n');
          for (var i = 0; i < 2; i++) {
            request.response.write(
              'data: {"audio":"${base64Encode(audio.sublist(i * 3, (i + 1) * 3))}",\n',
            );
            request.response.write(
              'data: "words":[{"word":"${i == 0 ? '甲' : '乙'}","start_ms":${i == 0 ? 100 : 900}}]}\n\n',
            );
            await request.response.flush();
          }
          request.response.write('data: [DONE]\n\n');
          await request.response.close();
        });
        final result = await LegadoHttpTtsSynthesizer().synthesize(
          rule: rule('/sse'),
          text: '甲乙',
          rate: 1.5,
        );
        expect(result.bytes, audio);
        expect(result.speechMarks?.startsMs, [100, 900]);
      },
    );

    test(
      'SSE requires completion when configured and stops on cancellation',
      () async {
        final connected = Completer<void>();
        server.listen((request) async {
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
          );
          request.response.write(
            'data: {"audio":"${base64Encode(audio)}"}\n\n',
          );
          await request.response.flush();
          if (request.uri.path == '/incomplete') {
            await request.response.close();
          } else {
            connected.complete();
            unawaited(request.response.done.catchError((_) {}));
          }
        });
        await expectLater(
          LegadoHttpTtsSynthesizer().synthesize(
            rule: rule(
              '/incomplete',
              options: {
                'stream': {'finishOnEof': false},
              },
            ),
            text: '甲',
            rate: 1,
          ),
          throwsA(isA<LegadoHttpTtsException>()),
        );
        final cancel = BackendRequest();
        final pending = LegadoHttpTtsSynthesizer().synthesize(
          rule: rule('/cancel'),
          text: '甲',
          rate: 1,
          cancellation: cancel,
        );
        final expected = expectLater(
          pending,
          throwsA(isA<BackendRequestAborted>()),
        );
        await connected.future;
        cancel.cancel();
        await expected;
      },
    );

    test(
      'WebSocket sends open messages and combines binary audio with text timing',
      () async {
        final received = Completer<String>();
        server.listen((request) async {
          final socket = await WebSocketTransformer.upgrade(request);
          sockets.add(socket);
          socket.listen((message) {
            if (!received.isCompleted) received.complete(message as String);
            socket.add(audio.sublist(0, 3));
            socket.add(audio.sublist(3));
            socket.add(
              '{"words":[{"word":"甲乙","start_ms":100,"end_ms":1700}]}',
            );
            socket.add('{"type":"complete"}');
          });
        });
        final result = await LegadoHttpTtsSynthesizer().synthesize(
          rule: rule(
            '/ws',
            ws: true,
            options: {
              'websocket': {
                'openMessages': [
                  {'text': '甲乙'},
                ],
                'textRules': [
                  {'matchPath': 'type', 'equals': 'complete', 'finish': true},
                ],
              },
            },
          ),
          text: '甲乙',
          rate: 2,
        );
        expect(await received.future, '{"text":"甲乙"}');
        expect(result.bytes, audio);
        expect(result.speechMarks?.startsMs, [100, 900]);
      },
    );

    test(
      'WebSocket cancellation interrupts a connection with no audio',
      () async {
        final connected = Completer<void>();
        server.listen((request) async {
          sockets.add(await WebSocketTransformer.upgrade(request));
          connected.complete();
        });
        final cancel = BackendRequest();
        final pending = LegadoHttpTtsSynthesizer().synthesize(
          rule: rule('/wait', ws: true),
          text: '甲',
          rate: 1,
          cancellation: cancel,
        );
        final expected = expectLater(
          pending,
          throwsA(isA<BackendRequestAborted>()),
        );
        await connected.future;
        cancel.cancel();
        await expected;
      },
    );

    test(
      'WebSocket rejects redirects and blocks private destinations by default',
      () async {
        var requests = 0;
        server.listen((request) async {
          requests++;
          request.response.statusCode = 302;
          request.response.headers.set(
            'location',
            'ws://127.0.0.1:${server.port}/other',
          );
          await request.response.close();
        });
        await expectLater(
          LegadoHttpTtsSynthesizer().synthesize(
            rule: rule('/blocked', ws: true, local: false),
            text: '甲',
            rate: 1,
          ),
          throwsA(isA<LegadoHttpTtsException>()),
        );
        expect(requests, 0);
        await expectLater(
          LegadoHttpTtsSynthesizer().synthesize(
            rule: rule('/redirect', ws: true),
            text: '甲',
            rate: 1,
          ),
          throwsA(isA<LegadoHttpTtsException>()),
        );
        expect(requests, 1);
      },
    );
  });
}

class _OverrideSynthesizer extends LegadoHttpTtsSynthesizer {
  int calls = 0;
  BackendRequest? cancellation;

  @override
  Future<LegadoHttpTtsAudio> synthesize({
    required LegadoHttpTtsRule rule,
    required String text,
    required double rate,
    BackendRequest? cancellation,
  }) async {
    calls++;
    this.cancellation = cancellation;
    return LegadoHttpTtsAudio(
      bytes: Uint8List.fromList([1, 2]),
      contentType: 'audio/mpeg',
    );
  }
}
