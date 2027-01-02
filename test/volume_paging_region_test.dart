import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fqapp/services/volume_key.dart';
import 'package:fqapp/services/volume_paging_preferences.dart';
import 'package:fqapp/widgets/volume_paging_region.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('fqapp/volume-key');
  const active = VolumePagingPreferences(enabled: true);
  final current = VolumePagingPreferences.current;
  final calls = <Map>[];
  Future<void> press(int direction) async {
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('volumeKey', direction),
      ),
      (_) {},
    );
  }

  setUp(() {
    calls.clear();
    current.value = const VolumePagingPreferences();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.arguments as Map);
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    current.value = const VolumePagingPreferences();
  });

  Widget list(ScrollController c, {int count = 60}) => VolumePagingRegion(
    controller: c,
    obscuredExtent: 40,
    child: ListView.builder(
      controller: c,
      itemExtent: 100,
      itemCount: count,
      itemBuilder: (_, i) => Text('row $i'),
    ),
  );

  testWidgets(
    'short and disabled lists pass through, usable viewport, reverse and clamp',
    (t) async {
      final c = ScrollController();
      addTearDown(c.dispose);
      Future<void> show(int n) async {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(body: list(c, count: n)),
          ),
        );
        await t.pumpAndSettle();
      }

      await show(60);
      expect(calls, isEmpty);
      current.value = active;
      expect(calls.last['preferMedia'], true);
      expect(calls.last['previousKeys'], [92]);
      await press(1);
      expect(c.offset, closeTo((c.position.viewportDimension - 40) * .85, .01));
      await press(-1);
      expect(c.offset, 0);
      current.value = active.copyWith(reverse: true, longPress: true);
      expect(calls.last['longPress'], true);
      await press(-1);
      expect(c.offset, greaterThan(0));
      c.jumpTo(c.position.maxScrollExtent - 1);
      await press(-1);
      expect(c.offset, c.position.maxScrollExtent);
      await show(1);
      expect(calls.last['enabled'], false);
      await show(60);
      expect(calls.last['enabled'], true);
      current.value = const VolumePagingPreferences();
      expect(calls.last['enabled'], false);
    },
  );

  testWidgets(
    'only current tab responds, even after outgoing reader disposal',
    (t) async {
      current.value = active;
      final a = ScrollController(), b = ScrollController();
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      Future<void> show(int index) async {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: IndexedStack(
                index: index,
                children: [
                  TickerMode(enabled: index == 0, child: list(a)),
                  TickerMode(enabled: index == 1, child: list(b)),
                ],
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
      }

      await show(0);
      await press(1);
      final first = a.offset;
      expect(first, greaterThan(0));
      expect(b.offset, 0);
      final owner = Object();
      await VolumeKeyService.instance.setEnabled(
        true,
        owner: owner,
        onPage: (_) => fail('stale callback'),
      );
      expect(calls.last['preferMedia'], false);
      await show(1);
      await VolumeKeyService.instance.release(owner);
      expect(calls.last['enabled'], true);
      await press(1);
      expect(a.offset, first);
      expect(b.offset, greaterThan(0));
    },
  );

  testWidgets(
    'dialog, text focus and background release keys and resume restores them',
    (t) async {
      current.value = active;
      final c = ScrollController();
      addTearDown(c.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                const TextField(),
                Expanded(child: list(c)),
              ],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(calls.last['enabled'], true);
      await t.tap(find.byType(TextField));
      await t.pumpAndSettle();
      expect(calls.last['enabled'], false);
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      expect(calls.last['enabled'], true);
      final context = t.element(find.byType(Scaffold));
      showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(title: Text('modal')),
      );
      await t.pumpAndSettle();
      expect(calls.last['enabled'], false);
      await press(1);
      expect(c.offset, 0);
      Navigator.pop(context);
      await t.pumpAndSettle();
      expect(calls.last['enabled'], true);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      expect(calls.last['enabled'], false);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      expect(calls.last['enabled'], true);
    },
  );
}
