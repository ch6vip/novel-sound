import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_reading/ai_client.dart';
import 'package:http/http.dart' as http;

class _CatalogueClient extends http.BaseClient {
  _CatalogueClient(this.respond);

  final Future<http.StreamedResponse> Function(http.BaseRequest) respond;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      respond(request);
}

void main() {
  for (final status in [302, 401, 404, 429, 500]) {
    test('model catalogue cancels the unread HTTP $status response', () async {
      var listened = false;
      var cancelled = false;
      final body = StreamController<List<int>>(
        onListen: () => listened = true,
        onCancel: () => cancelled = true,
      );
      addTearDown(() {
        unawaited(body.close());
      });
      final transport = _CatalogueClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.toString(), 'https://example.org/v1/models');
        expect(request.followRedirects, isFalse);
        expect(request.headers['Authorization'], 'Bearer test-key');
        return http.StreamedResponse(body.stream, status);
      });
      addTearDown(transport.close);
      final client = AiChatCompletionsClient(client: transport);

      await expectLater(
        client.modelLimits(
          baseUrl: 'https://example.org/v1',
          model: 'test-model',
          apiKey: 'test-key',
          abortTrigger: Completer<void>().future,
        ),
        throwsA(
          isA<AiNetworkException>().having(
            (error) => error.code,
            'code',
            'MODEL_CATALOGUE',
          ),
        ),
      );
      expect(listened, isTrue);
      expect(cancelled, isTrue);
    });
  }

  test(
    'model catalogue still reads declared limits from a successful body',
    () async {
      final transport = _CatalogueClient(
        (_) async => http.StreamedResponse(
          Stream.value(
            utf8.encode(
              jsonEncode({
                'data': [
                  {
                    'id': 'test-model',
                    'context_length': 32000,
                    'max_completion_tokens': 4096,
                  },
                ],
              }),
            ),
          ),
          200,
        ),
      );
      addTearDown(transport.close);
      final limits = await AiChatCompletionsClient(client: transport)
          .modelLimits(
            baseUrl: 'https://example.org/v1',
            model: 'test-model',
            apiKey: 'test-key',
            abortTrigger: Completer<void>().future,
          );
      expect(limits, (context: 32000, output: 4096));
    },
  );
}
