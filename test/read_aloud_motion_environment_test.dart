import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/audio_read_aloud_art.dart';
import 'package:fqapp/services/read_aloud_background.dart';
import 'package:fqapp/services/read_aloud_motion_environment.dart';
import 'package:fqapp/services/read_aloud_soft_light.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('system events stop and restore motion with one subscription', () async {
    var listens = 0, cancels = 0;
    final events = StreamController<bool>.broadcast(
      sync: true,
      onListen: () => listens++,
      onCancel: () => cancels++,
    );
    final environment = ReadAloudMotionEnvironment(events: events.stream);
    var changes = 0;
    environment.addListener(() => changes++);
    environment.start();
    environment.start();
    expect(listens, 1);
    events.add(false);
    expect(environment.allowed, isFalse);
    events.add(false);
    expect(changes, 1);
    events.add(true);
    expect(environment.allowed, isTrue);
    expect(changes, 2);
    environment.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(cancels, 1);
    await events.close();
  });

  test(
    'an environment read failure keeps a static background and can recover',
    () async {
      final events = StreamController<bool>.broadcast(sync: true);
      final environment = ReadAloudMotionEnvironment(events: events.stream);
      environment.start();
      events.addError(StateError('system settings unavailable'));
      expect(environment.allowed, isFalse);
      expect(environment.error, isStateError);
      events.add(true);
      expect(environment.allowed, isTrue);
      expect(environment.error, isNull);
      environment.dispose();
      await events.close();
    },
  );

  test(
    'a late preview immediately inherits the current system policy',
    () async {
      final events = StreamController<bool>.broadcast(sync: true);
      final stream = events.stream;
      final player = ReadAloudMotionEnvironment(events: stream)..start();
      events.add(false);
      final preview = ReadAloudMotionEnvironment(events: stream)..start();
      expect(player.allowed, isFalse);
      expect(preview.allowed, isFalse);
      final other = ReadAloudMotionEnvironment(events: events.stream)..start();
      expect(other.allowed, isFalse);
      other.dispose();
      events.add(true);
      expect(player.allowed, isTrue);
      expect(preview.allowed, isTrue);
      player.dispose();
      events.add(false);
      expect(preview.allowed, isFalse);
      preview.dispose();
      await events.close();
    },
  );

  test('a late preview inherits a read failure and then recovers', () async {
    final events = StreamController<bool>.broadcast(sync: true);
    final stream = events.stream;
    final player = ReadAloudMotionEnvironment(events: stream)..start();
    events.addError(StateError('system settings unavailable'));
    final preview = ReadAloudMotionEnvironment(events: stream)..start();
    expect(preview.allowed, isFalse);
    expect(preview.error, isStateError);
    events.add(true);
    expect(preview.allowed, isTrue);
    expect(preview.error, isNull);
    player.dispose();
    preview.dispose();
    await events.close();
  });

  testWidgets(
    'system policy changes actually stop and restore the selected backdrop',
    (tester) async {
      final events = StreamController<bool>.broadcast(sync: true);
      final environment = ReadAloudMotionEnvironment(events: events.stream);
      final store = ReadAloudBackgroundStore();
      await store.update(
        store.value.copyWith(kind: ReadAloudBackgroundKind.motion),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReadAloudBackdrop(
              eink: false,
              oled: false,
              store: store,
              motionEnvironment: environment,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('read-aloud-background-animated')),
        findsOneWidget,
      );
      events.add(false);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('read-aloud-background-still')),
        findsOneWidget,
      );
      final preview = ReadAloudMotionEnvironment(events: events.stream);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                for (final policy in [environment, preview])
                  Expanded(
                    child: ReadAloudBackdrop(
                      eink: false,
                      oled: false,
                      store: store,
                      motionEnvironment: policy,
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('read-aloud-background-still')),
        findsNWidgets(2),
      );
      expect(
        find.byKey(const ValueKey('read-aloud-background-animated')),
        findsNothing,
      );
      await tester.pump(const Duration(seconds: 1));
      events.add(true);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('read-aloud-background-animated')),
        findsNWidgets(2),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      environment.dispose();
      preview.dispose();
      store.dispose();
      await events.close();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('soft light uses the NG painter and e-ink remains opaque white', (
    tester,
  ) async {
    final store = ReadAloudBackgroundStore();
    addTearDown(store.dispose);
    await store.load();
    Future<void> mount(bool eink) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReadAloudBackdrop(eink: eink, oled: false, store: store),
        ),
      ),
    );
    final painter = find.byWidgetPredicate(
      (widget) =>
          widget is CustomPaint && widget.painter is ReadAloudSoftLightPainter,
    );
    await mount(false);
    await tester.pumpAndSettle();
    expect(painter, findsOneWidget);
    expect(
      (tester.widget<CustomPaint>(painter).painter!
              as ReadAloudSoftLightPainter)
          .palette,
      ReadAloudSoftLightPalette.neutral,
    );
    await mount(true);
    await tester.pumpAndSettle();
    expect(painter, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
