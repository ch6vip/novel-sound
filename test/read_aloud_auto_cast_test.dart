import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_reading/ai_client.dart';
import 'package:fqapp/services/narration_roles.dart';
import 'package:fqapp/services/read_aloud_auto_cast.dart';
import 'package:fqapp/services/read_aloud_casting.dart';
import 'package:fqapp/services/read_aloud_storyboard.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef _Choices = Map<ReadAloudCastKey, ReadAloudVoiceChoice>;

NarrationRoles _roles({
  String book = 'book',
  String chapter = 'chapter',
  String engine = 'engine',
  List<String> names = const ['林雨'],
}) {
  final roles = NarrationRoles(
    book,
    chapter,
    names.map((name) => '$name说：“你好。”').join('\n'),
    engine,
  )..enabled = true;
  for (final (i, name) in names.indexed) {
    roles.manual[i] = name;
  }
  return roles;
}

class _Harness {
  _Harness(
    this.coordinator, {
    String book = 'book',
    String engine = 'engine',
    List<String> names = const ['林雨'],
  }) : saved = _roles(book: book, engine: engine, names: names);

  final ReadAloudAutoCast coordinator;
  NarrationRoles saved;
  var model = 'provider/https://example.test/model';
  var allowed = true;
  var requests = 0;
  var loads = 0;
  var saves = 0;
  var catalogue = {'auto': '中文 多语 女青年', 'other': '中文 多语 男青年'};
  Future<_Choices> Function(ReadAloudCastingRequest)? onRequest;
  Future<void> Function(NarrationRoles)? onSave;

  ReadAloudAutoCastScope get scope =>
      (bookId: saved.bookId, engine: saved.engine, model: model);

  Future<NarrationRoles> reload() async {
    loads++;
    return saved.draft();
  }

  Future<_Choices> request(ReadAloudCastingRequest request) async {
    requests++;
    return onRequest == null ? choices(request) : await onRequest!(request);
  }

  static _Choices choices(ReadAloudCastingRequest request) => {
    for (final target in request.targets)
      target.key: const ReadAloudVoiceChoice('auto', 0.9),
  };

  Future<void> save(NarrationRoles roles) async {
    if (onSave != null) await onSave!(roles);
    saves++;
    saved = roles.draft();
  }

  Future<ReadAloudAutoCastResult> assign({
    bool enabled = true,
    ReadAloudAutoCastRetry? retry,
  }) => coordinator.assignMissing(
    scope: scope,
    enabled: enabled,
    canSend: () => allowed,
    reload: reload,
    voices: () => catalogue,
    request: request,
    save: save,
    retry: retry,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('automatic casting is disabled unless explicitly enabled', () async {
    final h = _Harness(ReadAloudAutoCast());
    final result = await h.coordinator.assignMissing(
      scope: h.scope,
      canSend: () => true,
      reload: h.reload,
      voices: () => h.catalogue,
      request: h.request,
      save: h.save,
    );
    expect(result.status, ReadAloudAutoCastStatus.disabled);
    expect(h.loads, 0);
    expect(h.requests, 0);
    expect(h.saves, 0);
  });

  test(
    'an unauthorized demand never loads or sends even with a retry',
    () async {
      final h = _Harness(ReadAloudAutoCast())..allowed = false;
      final result = await h.assign(retry: h.coordinator.retryTicket());
      expect(result.status, ReadAloudAutoCastStatus.disabled);
      expect(h.loads, 0);
      expect(h.requests, 0);
    },
  );

  test('disabled role playback does not start an automatic request', () async {
    final h = _Harness(ReadAloudAutoCast());
    h.saved.enabled = false;
    expect((await h.assign()).status, ReadAloudAutoCastStatus.disabled);
    expect(h.requests, 0);
  });

  test(
    'foreground and prefetch recheck bindings inside the book lock',
    () async {
      final h = _Harness(ReadAloudAutoCast());
      final entered = Completer<void>();
      final reply = Completer<_Choices>();
      h.onRequest = (request) {
        entered.complete();
        return reply.future;
      };
      final foreground = h.assign();
      await entered.future;
      final prefetch = h.assign();
      reply.complete({
        h.saved.castingTargets.single.key: const ReadAloudVoiceChoice(
          'auto',
          0.9,
        ),
      });
      expect((await foreground).assigned, 1);
      expect((await prefetch).status, ReadAloudAutoCastStatus.unchanged);
      expect(h.requests, 1);
      expect(h.saves, 1);
    },
  );

  test(
    'a bound chapter bypasses another chapter pending network request',
    () async {
      final coordinator = ReadAloudAutoCast();
      final first = _Harness(coordinator);
      final bound = _Harness(coordinator);
      bound.saved.bindVoice('林雨', 'manual');
      final entered = Completer<void>();
      final reply = Completer<_Choices>();
      first.onRequest = (request) {
        entered.complete();
        return reply.future;
      };
      final pending = first.assign();
      await entered.future;
      expect(
        (await bound.assign().timeout(const Duration(seconds: 2))).status,
        ReadAloudAutoCastStatus.unchanged,
      );
      expect(bound.requests, 0);
      reply.complete({});
      await pending;
    },
  );

  test('different books can request voices concurrently', () async {
    final coordinator = ReadAloudAutoCast();
    final first = _Harness(coordinator, book: 'first');
    final second = _Harness(coordinator, book: 'second');
    final entered = Completer<void>();
    final reply = Completer<_Choices>();
    first.onRequest = (request) {
      entered.complete();
      return reply.future;
    };
    final pending = first.assign();
    await entered.future;
    expect(
      (await second.assign().timeout(const Duration(seconds: 2))).assigned,
      1,
    );
    reply.complete({});
    await pending;
  });

  test(
    'a queued demand sees the preceding failure without resending',
    () async {
      final h = _Harness(ReadAloudAutoCast(now: () => Duration.zero));
      final entered = Completer<void>();
      final reply = Completer<_Choices>();
      h.onRequest = (request) {
        entered.complete();
        return reply.future;
      };
      final first = expectLater(h.assign(), throwsA(isA<AiNetworkException>()));
      await entered.future;
      final queued = h.assign();
      reply.completeError(const AiNetworkException('TIMEOUT', 'timeout'));
      await first;
      final result = await queued;
      expect(result.status, ReadAloudAutoCastStatus.blocked);
      expect(result.retryAfter, const Duration(seconds: 30));
      expect(h.requests, 1);
    },
  );

  test(
    'cooldown retries only on demand and stops after another failure',
    () async {
      var elapsed = Duration.zero;
      final h = _Harness(ReadAloudAutoCast(now: () => elapsed));
      h.onRequest = (_) async =>
          throw const AiNetworkException('TIMEOUT', 'timeout');
      await expectLater(h.assign(), throwsA(isA<AiNetworkException>()));
      elapsed = const Duration(seconds: 29);
      expect((await h.assign()).status, ReadAloudAutoCastStatus.blocked);
      expect(h.requests, 1);
      elapsed = const Duration(seconds: 30);
      expect(h.requests, 1);
      await expectLater(h.assign(), throwsA(isA<AiNetworkException>()));
      elapsed = const Duration(days: 1);
      final blocked = await h.assign();
      expect(blocked.status, ReadAloudAutoCastStatus.blocked);
      expect(blocked.retryAfter, isNull);
      expect(h.requests, 2);
      h.onRequest = null;
      expect((await h.assign(retry: h.coordinator.retryTicket())).assigned, 1);
      expect(h.requests, 3);
    },
  );

  for (final seconds in [1, 90]) {
    test('Retry-After $seconds honors the thirty second minimum', () async {
      var elapsed = Duration.zero;
      final h = _Harness(ReadAloudAutoCast(now: () => elapsed));
      h.onRequest = (_) async => throw AiNetworkException(
        'RATE_LIMITED',
        'limited',
        statusCode: 429,
        retryAfter: Duration(seconds: seconds),
      );
      await expectLater(h.assign(), throwsA(isA<AiNetworkException>()));
      final wait = seconds < 30 ? 30 : seconds;
      expect((await h.assign()).retryAfter, Duration(seconds: wait));
      elapsed = Duration(seconds: wait - 1);
      expect((await h.assign()).status, ReadAloudAutoCastStatus.blocked);
      elapsed = Duration(seconds: wait);
      h.onRequest = null;
      expect((await h.assign()).assigned, 1);
    });
  }

  for (final status in [401, 403, 404, 429]) {
    test('HTTP $status also blocks a new role in the same scope', () async {
      final h = _Harness(ReadAloudAutoCast(now: () => Duration.zero));
      h.onRequest = (_) async =>
          throw AiNetworkException('API_ERROR', 'failed', statusCode: status);
      await expectLater(h.assign(), throwsA(isA<AiNetworkException>()));
      h.saved.manual[0] = '新角色';
      final result = await h.assign();
      expect(result.status, ReadAloudAutoCastStatus.blocked);
      expect(result.httpStatus, status);
      expect(result.blocked.single.name, '新角色');
      expect(h.requests, 1);
    });
  }

  test(
    'a click cannot waive a later failure from an already running request',
    () async {
      final h = _Harness(ReadAloudAutoCast());
      final entered = Completer<void>();
      final reply = Completer<_Choices>();
      h.onRequest = (request) {
        entered.complete();
        return reply.future;
      };
      final first = expectLater(h.assign(), throwsA(isA<FormatException>()));
      await entered.future;
      final ticket = h.coordinator.retryTicket();
      final queuedRetry = h.assign(retry: ticket);
      reply.completeError(const FormatException('invalid selection'));
      await first;
      expect((await queuedRetry).status, ReadAloudAutoCastStatus.blocked);
      expect(h.requests, 1);
      h.onRequest = null;
      expect((await h.assign(retry: h.coordinator.retryTicket())).assigned, 1);
    },
  );

  test('a retry does not enable a disabled demand', () async {
    final h = _Harness(ReadAloudAutoCast());
    final result = await h.assign(
      enabled: false,
      retry: h.coordinator.retryTicket(),
    );
    expect(result.status, ReadAloudAutoCastStatus.disabled);
    expect(h.requests, 0);
  });

  test('a retry ticket belongs to its coordinator', () async {
    final h = _Harness(ReadAloudAutoCast());
    await expectLater(
      h.assign(retry: ReadAloudAutoCast().retryTicket()),
      throwsArgumentError,
    );
    expect(h.requests, 0);
  });

  test(
    'omissions are remembered while another role can still be assigned',
    () async {
      final h = _Harness(ReadAloudAutoCast(), names: ['林雨', '苏雨']);
      h.onRequest = (request) async => {
        request.targets.first.key: const ReadAloudVoiceChoice('auto', 0.9),
      };
      expect((await h.assign()).assigned, 1);
      final blocked = await h.assign();
      expect(blocked.status, ReadAloudAutoCastStatus.blocked);
      expect(blocked.blocked.single.name, '苏雨');
      expect(h.requests, 1);
      h.saved.manual[1] = '新角色';
      h.onRequest = (request) async {
        expect(request.targets.single.key.name, '新角色');
        return _Harness.choices(request);
      };
      expect((await h.assign()).assigned, 1);
      expect(h.requests, 2);
    },
  );

  test('the same role can request an independent voice stage', () async {
    final h = _Harness(ReadAloudAutoCast());
    h.onRequest = (_) async => {};
    await h.assign();
    expect((await h.assign()).status, ReadAloudAutoCastStatus.blocked);
    final unit = h.saved.source.units.indexWhere((u) => u.suggestion != null);
    h.saved.useStoryboard({
      unit: (kind: SpeechKind.dialogue, speaker: '林雨', stage: '童年'),
    });
    h.onRequest = (request) async {
      expect(request.targets.single.key.stage, '童年');
      return _Harness.choices(request);
    };
    expect((await h.assign()).assigned, 1);
    expect(h.saved.automaticStage('林雨', '童年'), isTrue);
  });

  test('model and engine failures use independent scopes', () async {
    final coordinator = ReadAloudAutoCast();
    final failed = _Harness(coordinator);
    failed.onRequest = (_) async => throw const FormatException('failed');
    await expectLater(failed.assign(), throwsFormatException);
    final otherEngine = _Harness(coordinator, engine: 'other-engine');
    expect((await otherEngine.assign()).assigned, 1);
    final otherModel = _Harness(coordinator)..model = 'provider/other-model';
    expect((await otherModel.assign()).assigned, 1);
    expect((await failed.assign()).status, ReadAloudAutoCastStatus.blocked);
  });

  test(
    'temporary roles in a later chapter have independent failure memory',
    () async {
      final coordinator = ReadAloudAutoCast();
      void guest(_Harness h, String chapter) {
        h.saved = _roles(chapter: chapter, names: ['店员']);
        final unit = h.saved.source.units.indexWhere(
          (u) => u.suggestion != null,
        );
        h.saved.useStoryboard({
          unit: (kind: SpeechKind.temporary, speaker: '店员', stage: null),
        });
      }

      final first = _Harness(coordinator);
      guest(first, 'first');
      first.onRequest = (_) async => {};
      await first.assign();
      expect((await first.assign()).status, ReadAloudAutoCastStatus.blocked);
      final next = _Harness(coordinator);
      guest(next, 'next');
      expect((await next.assign()).assigned, 1);
    },
  );

  test('failure memory retains at most the latest 512 entries', () async {
    final h = _Harness(ReadAloudAutoCast());
    h.onRequest = (_) async => throw const FormatException('invalid');
    for (var i = 0; i <= 512; i++) {
      h.model = 'provider/model-$i';
      await expectLater(h.assign(), throwsFormatException);
    }
    h.model = 'provider/model-0';
    h.onRequest = null;
    expect((await h.assign()).assigned, 1);
    expect(h.requests, 514);
  });

  Future<void> regenerateGuest(
    _Harness harness, {
    bool temporary = true,
  }) async {
    final roles = harness.saved;
    roles.manual.clear();
    final source = roles.generationSource;
    final result = source.decodeResult(
      'R [["R1","${temporary ? '临时：' : ''}店员"]]\nA\nD1|R1',
      performanceFields: const {},
    );
    await roles.storyboardCache.save(result.source ?? source, result.parts);
    await roles.reloadStoryboard();
  }

  test(
    'regenerating a guest retires its pending choice even when every word is unchanged',
    () async {
      final harness = _Harness(ReadAloudAutoCast(), names: ['店员']);
      await regenerateGuest(harness);
      final oldRevision = harness.saved.storyboardRevision;
      final entered = Completer<ReadAloudCastingRequest>();
      final reply = Completer<_Choices>();
      harness.onRequest = (request) {
        entered.complete(request);
        return reply.future;
      };
      final pending = harness.assign();
      final request = await entered.future;
      await regenerateGuest(harness);
      expect(harness.saved.storyboardRevision, isNot(oldRevision));
      reply.complete(_Harness.choices(request));
      expect((await pending).assigned, 0);
      expect(harness.saves, 0);
      expect(harness.saved.roleVoice('店员'), isNull);
      harness.onRequest = null;
      expect((await harness.assign()).assigned, 1);
      expect(harness.requests, 2);
    },
  );

  test(
    'a promoted guest cannot inherit a late automatic choice for its former identity',
    () async {
      final harness = _Harness(ReadAloudAutoCast(), names: ['店员']);
      await regenerateGuest(harness);
      final entered = Completer<ReadAloudCastingRequest>();
      final reply = Completer<_Choices>();
      harness.onRequest = (request) {
        entered.complete(request);
        return reply.future;
      };
      final pending = harness.assign();
      final request = await entered.future;
      await regenerateGuest(harness, temporary: false);
      expect(harness.saved.kindAt(0), SpeechKind.dialogue);
      reply.complete(_Harness.choices(request));
      expect((await pending).assigned, 0);
      expect(harness.saves, 0);
      expect(harness.saved.roleVoice('店员'), isNull);
      harness.onRequest = null;
      expect((await harness.assign()).assigned, 1);
      expect(harness.requests, 2);
    },
  );

  test(
    'regenerated guests have independent omission memory without bypassing consent',
    () async {
      final harness = _Harness(ReadAloudAutoCast(), names: ['店员']);
      await regenerateGuest(harness);
      harness.onRequest = (_) async => {};
      await harness.assign();
      expect((await harness.assign()).status, ReadAloudAutoCastStatus.blocked);
      await regenerateGuest(harness);
      harness.allowed = false;
      expect((await harness.assign()).status, ReadAloudAutoCastStatus.disabled);
      expect(harness.requests, 1);
      harness.allowed = true;
      harness.onRequest = null;
      expect((await harness.assign()).assigned, 1);
      expect(harness.requests, 2);
    },
  );

  test(
    'authorization is checked again after waiting behind another demand',
    () async {
      final h = _Harness(ReadAloudAutoCast());
      final entered = Completer<void>();
      final reply = Completer<_Choices>();
      h.onRequest = (request) {
        entered.complete();
        return reply.future;
      };
      final first = h.assign();
      await entered.future;
      final queued = h.assign();
      await Future<void>.delayed(Duration.zero);
      h.allowed = false;
      reply.complete({});
      expect((await first).status, ReadAloudAutoCastStatus.stale);
      expect((await queued).status, ReadAloudAutoCastStatus.stale);
      expect(h.requests, 1);
    },
  );

  test(
    'manual changes during the request protect only their own slots',
    () async {
      final h = _Harness(ReadAloudAutoCast(), names: ['林雨', '苏雨']);
      final entered = Completer<ReadAloudCastingRequest>();
      final reply = Completer<_Choices>();
      h.onRequest = (request) {
        entered.complete(request);
        return reply.future;
      };
      final pending = h.assign();
      final request = await entered.future;
      await h.coordinator.withBookLock(h.saved.bookId, () {
        h.saved.bindVoice('林雨', 'manual');
        h.saved.bindVoice(NarrationRoles.narrator, 'manual-narrator');
      });
      reply.complete(_Harness.choices(request));
      final result = await pending;
      expect(result.assigned, 1);
      expect(h.saved.voices['林雨'], 'manual');
      expect(h.saved.automatic('林雨'), isFalse);
      expect(h.saved.voices['苏雨'], 'auto');
      expect(h.saved.voices[NarrationRoles.narrator], 'manual-narrator');
    },
  );

  test(
    'changed target facts discard a late choice without recording an omission',
    () async {
      final h = _Harness(ReadAloudAutoCast());
      h.onRequest = (request) async {
        h.saved.profiles['林雨'] = '新的已确认资料';
        return _Harness.choices(request);
      };
      expect((await h.assign()).assigned, 0);
      expect(h.saves, 0);
      h.onRequest = null;
      expect((await h.assign()).assigned, 1);
      expect(h.requests, 2);
    },
  );

  test(
    'a changed catalogue discards the response without poisoning retry state',
    () async {
      final h = _Harness(ReadAloudAutoCast());
      h.onRequest = (request) async {
        h.catalogue = {...h.catalogue, 'new': '中文 多语'};
        return _Harness.choices(request);
      };
      expect((await h.assign()).status, ReadAloudAutoCastStatus.stale);
      expect(h.saves, 0);
      h.onRequest = null;
      expect((await h.assign()).assigned, 1);
    },
  );

  test(
    'revoked authorization discards a late response and sends nothing else',
    () async {
      final h = _Harness(ReadAloudAutoCast());
      h.onRequest = (request) async {
        h.allowed = false;
        return _Harness.choices(request);
      };
      expect((await h.assign()).status, ReadAloudAutoCastStatus.stale);
      expect(h.saves, 0);
      expect((await h.assign()).status, ReadAloudAutoCastStatus.disabled);
      expect(h.requests, 1);
      h.allowed = true;
      h.onRequest = null;
      expect((await h.assign()).assigned, 1);
    },
  );

  for (final code in [
    'REQUEST_ABORTED',
    'STALE_POSITION',
    'PROVIDER_CHANGED',
    'CONSENT_REQUIRED',
    'NO_CONSENT',
    'DISABLED',
    'DEVICE_DISABLED',
    'STORE_UNAVAILABLE',
    'BUDGET_EXCEEDED',
  ]) {
    test(
      '$code admission or cancellation does not poison role failures',
      () async {
        final h = _Harness(ReadAloudAutoCast());
        h.onRequest = (_) async => throw AiNetworkException(code, 'not sent');
        await expectLater(h.assign(), throwsA(isA<AiNetworkException>()));
        h.onRequest = null;
        expect((await h.assign()).assigned, 1);
        expect(h.requests, 2);
      },
    );
  }

  test(
    'invalid catalogue voices and confidence become remembered omissions',
    () async {
      final h = _Harness(ReadAloudAutoCast(), names: ['林雨', '苏雨']);
      h.onRequest = (request) async => {
        request.targets.first.key: const ReadAloudVoiceChoice('invented', 0.9),
        request.targets.last.key: const ReadAloudVoiceChoice(
          'auto',
          double.nan,
        ),
      };
      expect((await h.assign()).assigned, 0);
      expect(h.saves, 0);
      expect((await h.assign()).blocked, hasLength(2));
      expect(h.requests, 1);
    },
  );

  test(
    'persistence errors release locks without becoming model failures',
    () async {
      final h = _Harness(ReadAloudAutoCast());
      h.onSave = (_) async => throw StateError('storage failure');
      await expectLater(h.assign(), throwsStateError);
      h.onSave = null;
      expect((await h.assign()).assigned, 1);
      expect(h.requests, 2);
    },
  );

  test(
    'ordinary role saves survive an automatic response in persisted storage',
    () async {
      final coordinator = ReadAloudAutoCast();
      final initial = _roles(names: ['林雨', '苏雨']);
      await initial.save();
      Future<NarrationRoles> reload() async {
        final roles = _roles(names: ['林雨', '苏雨']);
        await roles.load();
        return roles;
      }

      final entered = Completer<ReadAloudCastingRequest>();
      final reply = Completer<_Choices>();
      final pending = coordinator.assignMissing(
        scope: (bookId: 'book', engine: 'engine', model: 'provider/model'),
        enabled: true,
        canSend: () => true,
        reload: reload,
        voices: () => {'auto': '中文 多语'},
        request: (request) {
          entered.complete(request);
          return reply.future;
        },
      );
      final request = await entered.future;
      final manual = await reload();
      manual.bindVoice('林雨', 'manual');
      manual.profiles['手动人物'] = '手动资料';
      await manual.save();
      reply.complete(_Harness.choices(request));
      expect((await pending).assigned, 1);
      final persisted = await reload();
      expect(persisted.voices['林雨'], 'manual');
      expect(persisted.automatic('林雨'), isFalse);
      expect(persisted.voices['苏雨'], 'auto');
      expect(persisted.automatic('苏雨'), isTrue);
      expect(persisted.profiles['手动人物'], '手动资料');
    },
  );

  test('the shared persistence lock permits an awaited nested save', () async {
    final roles = _roles();
    await NarrationRoles.withBookLock(roles.bookId, () async {
      roles.bindVoice('林雨', 'manual');
      await NarrationRoles.withBookLock(roles.bookId, () => roles.save());
    }).timeout(const Duration(seconds: 2));
    final persisted = _roles();
    await persisted.load();
    expect(persisted.voices['林雨'], 'manual');
  });

  test(
    'ordinary saves wait for an existing read merge save operation',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      final operation = NarrationRoles.withBookLock('book', () async {
        entered.complete();
        await release.future;
      });
      await entered.future;
      final roles = _roles()..bindVoice('林雨', 'manual');
      var saved = false;
      final save = roles.save().then((_) => saved = true);
      await Future<void>.delayed(Duration.zero);
      expect(saved, isFalse);
      release.complete();
      await operation;
      await save;
      final persisted = _roles();
      await persisted.load();
      expect(persisted.voices['林雨'], 'manual');
    },
  );

  test('a failed persistence action releases the shared book lock', () async {
    await expectLater(
      NarrationRoles.withBookLock<void>(
        'book',
        () => throw StateError('failed'),
      ),
      throwsStateError,
    );
    final roles = _roles()..bindVoice('林雨', 'manual');
    await roles.save().timeout(const Duration(seconds: 2));
    final persisted = _roles();
    await persisted.load();
    expect(persisted.voices['林雨'], 'manual');
  });
}
