import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/narration_scheduler.dart';

void main() {
  test('throwing recovery callbacks leave both queues usable', () async {
    final s = NarrationScheduler();
    Future<void> broken() async => throw StateError('engine');
    Never recover(Object _) => throw StateError('focus release');
    s.schedule(0, broken, recover);
    s.notify(0, broken, recover);
    await Future.wait([s.drained, s.notificationReady]);
    expect(s.phase, NarrationPhase.failed);
    final token = s.invalidate();
    final results = <String>[];
    s.schedule(token, () async => results.add('pump'), recover);
    s.notify(token, () async => results.add('notice'), recover);
    await Future.wait([s.drained, s.notificationReady]);
    expect(results, unorderedEquals(['pump', 'notice']));
  });
  test('a new chapter records preparation even while loading', () {
    final s = NarrationScheduler();
    s.transition(NarrationPhase.preparing);
    s.invalidate();
    s.transition(NarrationPhase.preparing);
    s.transition(NarrationPhase.preparing);
    expect(s.events.map((e) => e.generation), [0, 1]);
  });
  test('old pump and foreground replies cannot fail the new chapter', () async {
    final s = NarrationScheduler();
    final old = s.invalidate();
    final gate = Completer<void>();
    final results = <String>[];
    Future<void> blocked() async {
      await gate.future;
      throw StateError('old');
    }

    Future<void> failed(Object _) async => results.add('error');
    s.schedule(old, blocked, failed);
    s.notify(old, blocked, failed);
    await Future<void>.delayed(Duration.zero);
    final token = s.invalidate();
    s.schedule(old, () async => results.add('stale'), failed);
    s.notify(token, () async => results.add('notification'), failed);
    s.schedule(token, () async => results.add('pump'), failed);
    gate.complete();
    await Future.wait([s.drained, s.notificationReady]);
    expect(results, unorderedEquals(['notification', 'pump']));
  });
  test(
    'a stalled decoder cannot prevent retry or reorder engine stop',
    () async {
      final s = NarrationScheduler();
      final stuck = Completer<void>();
      final stopping = Completer<void>();
      final result = <String>[];
      s.schedule(0, () => stuck.future, (_) async => fail('late reply'));
      final stop = s.engine(() async {
        await stopping.future;
        result.add('stop');
      });
      await Future<void>.delayed(Duration.zero);
      s.retirePreparation();
      final token = s.invalidate();
      s.schedule(
        token,
        () async => result.add('pump'),
        (_) async => fail('pump'),
      );
      final speak = s.engine(() async => result.add('speak'));
      await s.drained;
      expect(result, ['pump']);
      stopping.complete();
      await Future.wait([stop, speak]);
      expect(result, ['pump', 'stop', 'speak']);
      stuck.completeError(StateError('stale'));
      await Future<void>.delayed(Duration.zero);
    },
  );
  test(
    'closed sessions reject callbacks and retain bounded anonymous events',
    () async {
      final s = NarrationScheduler();
      for (int i = 0; i < 30; i++) {
        s.invalidate();
        s.publish(
          failed: false,
          completed: false,
          loading: true,
          wantPlay: true,
        );
        s.publish(
          failed: false,
          completed: false,
          loading: false,
          wantPlay: true,
        );
      }
      expect(s.phase, NarrationPhase.playing);
      s.publish(
        failed: true,
        completed: false,
        loading: false,
        wantPlay: false,
      );
      expect(s.phase, NarrationPhase.failed);
      s.close();
      s.transition(NarrationPhase.playing);
      s.schedule(
        s.generation,
        () async => fail('closed'),
        (_) async => fail('error'),
      );
      await s.drained;
      expect(s.events, hasLength(24));
      expect(s.events.last.phase, NarrationPhase.closed);
    },
  );
}
