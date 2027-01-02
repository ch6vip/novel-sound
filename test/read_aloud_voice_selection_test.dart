import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/pages/read_aloud_voice_selection.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/legado_http_tts_rule.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('identical voice ids stay distinct across native and HTTP sources', () {
    final choices = [
      const ReadAloudVoiceSelection(
        engine: ListenEngine.system,
        systemEngine: 'native.a',
        voiceId: 'shared',
      ),
      const ReadAloudVoiceSelection(
        engine: ListenEngine.system,
        systemEngine: 'native.b',
        voiceId: 'shared',
      ),
      ReadAloudVoiceSelection(
        engine: ListenEngine.http,
        httpRule: _rule('a'),
        voiceId: 'shared',
      ),
      ReadAloudVoiceSelection(
        engine: ListenEngine.http,
        httpRule: _rule('b'),
        voiceId: 'shared',
      ),
    ];
    expect(choices.map((choice) => choice.key).toSet(), hasLength(4));
    expect(jsonDecode(choices.first.key), ['system:native.a', 'shared']);
  });

  test(
    'attaching parameters preserves the exact immutable source snapshot',
    () {
      final rule = _rule('a');
      final choice = ReadAloudVoiceSelection(
        engine: ListenEngine.http,
        httpRule: rule,
        voiceId: '',
      );
      final configured = choice.withParameters(
        const ReadAloudVoiceParameters(rate: 5, pitch: 1.2),
      );
      expect(configured.httpRule, same(rule));
      expect(configured.key, choice.key);
      expect(configured.parameters?.safeRate, 5);
      expect(configured.withParameters(null).parameters, isNull);
      expect(choice.parameters, isNull);
    },
  );

  test('voice controls clamp to engine ranges and reject non-finite JSON', () {
    const controls = ReadAloudVoiceParameters(rate: 99, pitch: -1);
    expect(controls.toJson(), {'rate': 5.0, 'pitch': .5});
    expect(
      const ReadAloudVoiceParameters(
        rate: double.nan,
        pitch: double.infinity,
      ).toJson(),
      {'rate': 1.0, 'pitch': 1.0},
    );
    expect(
      ReadAloudVoiceParameters.fromJson({'rate': '1', 'pitch': 1}),
      isNull,
    );
    expect(
      ReadAloudVoiceParameters.fromJson({'rate': double.nan, 'pitch': 1}),
      isNull,
    );
    expect(ReadAloudVoiceParameters.fromJson(null), isNull);
  });

  test(
    'parameter persistence is isolated by source and resets one voice',
    () async {
      final store = ReadAloudVoiceParameterStore();
      const first = '["system:native.a","shared"]';
      const second = '["system:native.b","shared"]';
      await store.write(
        first,
        const ReadAloudVoiceParameters(rate: 5, pitch: 1),
      );
      await store.write(
        second,
        const ReadAloudVoiceParameters(rate: 2, pitch: 1.5),
      );
      expect((await store.read(first))?.safeRate, 5);
      expect((await store.read(second))?.safePitch, 1.5);
      await store.write(first, null);
      expect(await store.read(first), isNull);
      expect((await store.read(second))?.safeRate, 2);
    },
  );

  test(
    'corrupt parameter entries fall back without erasing other settings',
    () async {
      SharedPreferences.setMockInitialValues({
        'read_aloud_voice_parameters_v1_broken-json': '{',
        'read_aloud_voice_parameters_v1_wrong-type': 3,
        'read_aloud_voice_parameters_v1_wrong-fields': '{"rate":1}',
        'unrelated': 'keep',
      });
      final store = ReadAloudVoiceParameterStore();
      for (final key in [
        'broken-json',
        'wrong-type',
        'wrong-fields',
        'missing',
      ]) {
        expect(await store.read(key), isNull);
      }
      expect(
        (await SharedPreferences.getInstance()).getString('unrelated'),
        'keep',
      );
    },
  );

  test(
    'parameter storage contains numeric controls without source secrets',
    () async {
      final rule = _rule('secret-source');
      final choice = ReadAloudVoiceSelection(
        engine: ListenEngine.http,
        httpRule: rule,
        voiceId: 'shared',
      );
      await ReadAloudVoiceParameterStore().write(
        choice.key,
        const ReadAloudVoiceParameters(rate: 1.5, pitch: 1),
      );
      final preferences = await SharedPreferences.getInstance();
      final entry = preferences.getString(preferences.getKeys().single)!;
      expect(jsonDecode(entry), {'rate': 1.5, 'pitch': 1.0});
      expect(entry, isNot(contains('https://')));
      expect(entry, isNot(contains('secret-token')));
    },
  );
}

LegadoHttpTtsRule _rule(String id) => LegadoHttpTtsRule(
  id: id,
  name: 'Source $id',
  urlRule:
      'https://example.invalid/tts?token=secret-token&t={{speakTextEncoded}}',
);
