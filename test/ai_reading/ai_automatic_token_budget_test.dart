import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_reading/ai_budget.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:hive_ce/hive.dart';

/// Serialized projection copies exercise the same JSON shape as Hive. The
/// injected failure is confined to persistence and never fabricates a result.
class _ProjectionStore implements AiStore {
  final values = <String, AiBudgetProjection>{};
  final requestRows = <String, AiRequestRecord>{};
  final runRows = <String, AiRunRecord>{};
  var writes = 0;
  void Function(AiBudgetProjection projection, int write)? beforeWrite;

  @override
  bool get isAvailable => true;
  @override
  Future<void> recoverInterruptedRuns() async {}
  @override
  Future<List<AiBudgetProjection>> projections() async =>
      values.values.toList();
  @override
  Future<AiBudgetProjection?> projection(String day, String? bookId) async =>
      values[AiBudgetService.encodeKey(day, bookId)];
  @override
  Future<void> putProjection(AiBudgetProjection projection) async {
    writes++;
    beforeWrite?.call(projection, writes);
    values[projection.key] = AiBudgetProjection.fromJson(projection.toJson())!;
  }

  @override
  Future<AiRequestRecord?> request(String id) async => requestRows[id];
  @override
  Future<void> putRequest(AiRequestRecord request) async {
    requestRows[request.requestId] = request;
  }

  @override
  Future<AiRunRecord?> run(String id) async => runRows[id];
  @override
  Future<void> putRun(AiRunRecord run) async {
    runRows[run.runId] = run;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

AiRequestRecord _request(String id, {int? tokens}) => AiRequestRecord(
  requestId: id,
  runId: 'run-$id',
  attemptNo: 1,
  providerId: 'fixture',
  endpoint: 'https://fixture.invalid/v1/chat/completions',
  model: 'fixture',
  mode: AiOutputMode.jsonObject,
  usage: tokens == null
      ? const AiUsage()
      : AiUsage(totalTokens: tokens, status: AiUsageStatus.known),
  startedAt: DateTime(2026),
  latencyMs: 1,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AiSettingsStore settings;
  late _ProjectionStore store;
  late AiBudgetService budget;

  setUpAll(() async {
    final root = await Directory.systemTemp.createTemp('ai-auto-token-budget-');
    Hive.init(root.path);
    settings = AiSettingsStore.instance;
    await settings.init();
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
  });
  setUp(() async {
    store = _ProjectionStore();
    budget = AiBudgetService(store: store, settings: settings);
    await settings.saveGlobal(
      const AiGlobalSettings(
        enabled: true,
        dailyTokenLimit: 1000,
        bookTokenLimit: 1000,
      ),
    );
    await settings.saveDevice(const AiDeviceSettings(cloudConsent: true));
  });

  Future<AiBudgetDecision> reserve(
    String id, {
    String book = 'book',
    int? estimate = 600,
    bool automatic = true,
  }) => budget.reserve(
    bookId: book,
    automatic: automatic,
    countTask: true,
    requestId: id,
    runId: 'run-$id',
    estimatedTokens: estimate,
  );

  Future<AiBudgetProjection> projection([String? book]) async =>
      (await store.projection(AiBudgetService.dayKey(), book))!;

  test('concurrent books cannot both reserve the last global tokens', () async {
    final decisions = await Future.wait([
      reserve('first', book: 'first'),
      reserve('second', book: 'second'),
    ]);
    expect(decisions.where((d) => d.allowed), hasLength(1));
    expect(decisions.where((d) => d.reservation != null), hasLength(1));
    expect((await projection()).reservedTokenSum, 600);
    expect((await projection()).tokenSum, 0);
    expect((await projection()).totalRequestCount, 1);
  });

  test('same-book requests include its token reservations', () async {
    await settings.saveGlobal(settings.global.copyWith(dailyTokenLimit: 10000));
    expect((await reserve('first')).allowed, isTrue);
    expect((await reserve('second')).allowed, isFalse);
    expect((await reserve('other', book: 'other')).allowed, isTrue);
    expect((await projection('book')).reservedTokenSum, 600);
    expect((await projection()).reservedTokenSum, 1200);
  });

  test('oversized automatic estimate is rejected without a write', () async {
    final result = await reserve('large', estimate: 1001);
    expect(result.allowed, isFalse);
    expect(result.reservation, isNull);
    expect(store.values, isEmpty);
  });

  test('cancellation before send releases tokens once', () async {
    final first = (await reserve('first')).reservation!;
    await budget.release(first);
    expect((await projection()).reservedTokenSum, 0);
    expect((await projection('book')).reservedTokenSum, 0);
    final second = (await reserve('second')).reservation!;
    await budget.release(first);
    expect((await projection()).reservedRequestIds, ['second']);
    expect((await projection()).totalRequestCount, 1);
    expect((await projection()).reservedTokenSum, 600);
    await budget.release(second);
  });

  test('settlement exchanges the estimate for actual tokens once', () async {
    final first = (await reserve('first')).reservation!;
    await budget.settle(
      reservation: first,
      request: _request('first', tokens: 200),
    );
    await budget.settle(
      reservation: first,
      request: _request('first', tokens: 200),
    );
    final current = await projection();
    expect(current.tokenSum, 200);
    expect(current.reservedTokenSum, 0);
    expect(current.requestCount, 1);
    expect((await reserve('second', estimate: 700)).allowed, isTrue);
    expect((await reserve('third', estimate: 200)).allowed, isFalse);
  });

  test(
    'cancelled sent request retains its estimate with unknown usage',
    () async {
      final first = (await reserve('first')).reservation!;
      await budget.settle(reservation: first, request: _request('first'));
      expect((await projection()).tokenSum, 600);
      expect((await projection()).reservedTokenSum, 0);
      expect((await projection()).unknownUsageCount, 1);
      expect((await reserve('second')).allowed, isFalse);
    },
  );

  test(
    'manual and default automatic admission preserve their existing policy',
    () async {
      await reserve('automatic');
      final manual = await reserve('manual', automatic: false, estimate: 10000);
      final legacy = await reserve('legacy', estimate: null);
      expect(manual.allowed, isTrue);
      expect(legacy.allowed, isTrue);
      expect((await projection()).reservedTokenEstimates, {'automatic': 600});
      await budget.settle(
        reservation: manual.reservation!,
        request: _request('manual'),
      );
      expect((await projection()).tokenSum, 0);
    },
  );

  test('reservation write failure restores both token projections', () async {
    store.beforeWrite = (_, write) {
      if (write == 2) throw StateError('injected book write failure');
    };
    final result = await reserve('failed');
    expect(result.code, 'BUDGET_WRITE_FAILED');
    expect((await projection()).reservedTokenSum, 0);
    expect((await projection('book')).reservedTokenSum, 0);
    store.beforeWrite = null;
    expect((await reserve('retry')).allowed, isTrue);
  });

  for (final operation in ['release', 'settle']) {
    test(
      '$operation write failure retains its reservation and retry is safe',
      () async {
        final first = (await reserve('first')).reservation!;
        store.writes = 0;
        store.beforeWrite = (_, write) {
          if (write == 2) throw StateError('injected book write failure');
        };
        Future<void> finish() => operation == 'release'
            ? budget.release(first)
            : budget.settle(
                reservation: first,
                request: _request('first', tokens: 100),
              );
        await expectLater(finish(), throwsStateError);
        expect((await projection()).reservedTokenSum, 600);
        expect((await projection('book')).reservedTokenSum, 600);
        expect((await reserve('blocked')).allowed, isFalse);
        store.beforeWrite = null;
        await finish();
        expect((await projection()).reservedTokenSum, 0);
        expect((await projection()).tokenSum, operation == 'release' ? 0 : 100);
        expect((await reserve('retry')).allowed, isTrue);
      },
    );
  }

  test(
    'failed compensation stops later estimated automatic admission',
    () async {
      final first = (await reserve('first')).reservation!;
      store.writes = 0;
      store.beforeWrite = (_, write) {
        if (write == 2 || write == 3) {
          throw StateError('injected storage failure');
        }
      };
      await expectLater(budget.release(first), throwsStateError);
      store.beforeWrite = null;
      final blocked = await reserve('other', book: 'other', estimate: 1);
      expect(blocked.allowed, isFalse);
      expect(blocked.code, 'BUDGET_WRITE_FAILED');
    },
  );

  test(
    'restart recovers persisted automatic estimates conservatively',
    () async {
      await reserve('interrupted');
      final recovered = AiBudgetService(store: store, settings: settings);
      await recovered.ensureRecovered();
      expect(store.requestRows['interrupted']?.errorCode, 'CRASH_RECOVERED');
      expect((await projection()).reservedTokenSum, 0);
      expect((await projection()).tokenSum, 600);
      expect((await projection('book')).tokenSum, 600);
      await recovered.recoverOrphanedReservations();
      expect((await projection()).tokenSum, 600);
      expect(store.requestRows, hasLength(1));
    },
  );

  test(
    'usage restore preserves local estimates and discards imported ones',
    () async {
      await reserve('local');
      final imported = (await projection()).copyWith(
        reservedRequestIds: ['remote'],
        reservedTokenEstimates: {'remote': 9999},
      );
      await budget.mergeUsage(imported);
      expect((await projection()).reservedTokenEstimates, {'local': 600});
      final other = imported.toJson()..['bookId'] = 'import-only';
      await budget.mergeUsage(AiBudgetProjection.fromJson(other)!);
      expect((await projection('import-only')).reservedTokenEstimates, isEmpty);
      expect((await projection('import-only')).reservedTokenSum, 0);
    },
  );

  test(
    'projection decoding only retains positive estimates for reserved IDs',
    () async {
      await reserve('local');
      final json = (await projection()).toJson()
        ..['reservedRequestIds'] = ['local', 'negative', 'invalid']
        ..['reservedTokenEstimates'] = {
          'local': 600,
          'unreserved': 9999,
          'negative': -3,
          'invalid': 'invalid',
        };
      final decoded = AiBudgetProjection.fromJson(json)!;
      expect(decoded.reservedTokenEstimates, {'local': 600});
      expect(decoded.reservedTokenSum, 600);
      json.remove('reservedTokenEstimates');
      expect(AiBudgetProjection.fromJson(json)!.reservedTokenSum, 0);
    },
  );
}
