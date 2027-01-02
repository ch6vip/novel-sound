import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/player_layout_preferences.dart';
import 'package:fqapp/widgets/player/player_video_layout.dart';
import 'package:fqapp/widgets/video_player_chrome.dart';

import 'support/fakes.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  PlayerVideoLayout layout({
    Size window = const Size(1280, 800),
    Size source = const Size(1920, 1080),
    VideoFit fit = VideoFit.fillFrame,
    bool compact = false,
    bool windowed = false,
    double panel = 0,
  }) => PlayerVideoLayout.calculate(
    window: window,
    insets: EdgeInsets.zero,
    videoSize: source,
    fit: fit,
    shortSeries: true,
    fullScreen: true,
    compact: compact,
    windowed: windowed,
    panelFraction: panel,
  );

  test('横屏平板手动铺满只等比裁切同向片源', () {
    final zoom = layout();
    expect(zoom.video.size, const Size(800 * 16 / 9, 800));
    expect(zoom.video.center, zoom.viewport.center);
    expect(zoom.video.width, greaterThan(zoom.viewport.width));
    for (final fit in [VideoFit.contain, VideoFit.adaptive]) {
      final complete = layout(fit: fit);
      expect(complete.video.size, const Size(1280, 720));
    }
  });

  test('竖剧横放、展开侧栏、抽屉、小窗和手机保持完整显示', () {
    for (final result in [
      layout(source: const Size(1080, 1920)),
      layout(compact: true),
      layout(windowed: true),
      layout(panel: .33),
      layout(window: const Size(900, 420)),
    ]) {
      expect(
        result.video.width,
        lessThanOrEqualTo(result.viewport.width + .01),
      );
      expect(
        result.video.height,
        lessThanOrEqualTo(result.viewport.height + .01),
      );
      expect(
        (result.video.center - result.viewport.center).distance,
        lessThan(1e-9),
      );
    }
    expect(
      layout(source: const Size(1080, 1920)).video.size,
      const Size(450, 800),
    );
  });

  testWidgets('两指松开才切画幅，不触发快进或切集，单指拖动随后恢复', (tester) async {
    final session = await _mount(tester);
    final player = session.player;
    player.calls.clear();
    await _pinch(
      tester,
      outward: true,
      beforeLastUp: () {
        expect(session.changes, isEmpty);
      },
    );
    expect(session.changes, [VideoFit.fillFrame]);
    expect(
      tester.getSize(find.byKey(const ValueKey('video-frame'))).aspectRatio,
      closeTo(16 / 9, .0001),
    );
    expect(
      player.calls.where(
        (call) => call.startsWith('seek:') || call == 'pause' || call == 'play',
      ),
      isEmpty,
    );
    expect(session.selected, isEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    final surface = tester.getRect(find.byKey(const ValueKey('video-surface')));
    final drag = await tester.startGesture(surface.center);
    await drag.moveBy(const Offset(60, 0));
    await tester.pump();
    await drag.moveBy(const Offset(80, 0));
    await tester.pump();
    await drag.up();
    await tester.pump();
    expect(player.currentPosition.inSeconds, greaterThan(20));
    expect(
      player.calls.where((call) => call.startsWith('seek:')),
      hasLength(1),
    );
    await _pinch(tester, outward: false);
    expect(session.changes, [VideoFit.fillFrame, VideoFit.contain]);
    expect(
      tester.getSize(find.byKey(const ValueKey('video-frame'))),
      const Size(1280, 720),
    );
    await tester.pump(const Duration(seconds: 4));
    expect(find.byKey(const ValueKey('player-top-bar')), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('自动布局收栏时支持铺满，展开侧栏后退回完整显示', (tester) async {
    final session = await _mount(tester, auto: true);
    Size frame() => tester.getSize(find.byKey(const ValueKey('video-frame')));
    expect(frame(), const Size(1280, 720));
    await _pinch(tester, outward: true);
    expect(session.changes, [VideoFit.fillFrame]);
    expect(frame().width, closeTo(800 * 16 / 9, .001));
    expect(frame().height, 800);
    await tester.tap(find.byKey(const ValueKey('player-split-expand')));
    await tester.pumpAndSettle();
    final stage = tester.getSize(
      find.byKey(const ValueKey('player-split-stage')),
    );
    expect(frame().width, closeTo(stage.width, .001));
    expect(frame().height, lessThan(stage.height));
    await tester.tap(find.byKey(const ValueKey('tablet-collapse')));
    await tester.pumpAndSettle();
    expect(frame().width, closeTo(800 * 16 / 9, .001));
    await _pinch(tester, outward: false);
    expect(frame(), const Size(1280, 720));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('竖剧横放时张开双指也保留人物比例', (tester) async {
    final session = await _mount(tester, source: const Size(1080, 1920));
    session.player.calls.clear();
    await _pinch(tester, outward: true);
    expect(session.changes, isEmpty);
    expect(
      tester.getSize(find.byKey(const ValueKey('video-frame'))),
      const Size(450, 800),
    );
    expect(
      session.player.calls.where((call) => call.startsWith('seek:')),
      isEmpty,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('平板小窗双指不会快进或改写画幅', (tester) async {
    final session = await _mount(tester, display: const Size(2400, 1800));
    session.player.calls.clear();
    await _pinch(tester, outward: true);
    expect(session.changes, isEmpty);
    expect(
      session.player.calls.where((call) => call.startsWith('seek:')),
      isEmpty,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('双指尚未松开时切集，旧手势不能改变下一集画幅', (tester) async {
    final session = await _mount(tester, auto: true);
    final center = tester.getCenter(
      find.byKey(const ValueKey('video-surface')),
    );
    final left = await tester.startGesture(center - const Offset(100, 0));
    final right = await tester.startGesture(center + const Offset(100, 0));
    await tester.pump();
    await right.moveBy(const Offset(65, 0));
    await tester.pump();
    session.changeEpisode(1);
    await tester.pump();
    await left.up();
    await right.up();
    await tester.pump(const Duration(milliseconds: 400));
    expect(session.changes, isEmpty);
    expect(
      tester.getSize(find.byKey(const ValueKey('video-frame'))),
      const Size(1280, 720),
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('取消双指和锁屏都不会切换画幅', (tester) async {
    final session = await _mount(tester);
    await _pinch(tester, outward: true, cancel: true);
    expect(session.changes, isEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('landscape-lock')));
    await tester.pump();
    await _pinch(tester, outward: true);
    expect(session.changes, isEmpty);
    expect(find.byKey(const ValueKey('landscape-play')), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('短横屏手机不增加画幅捏合动作', (tester) async {
    final session = await _mount(tester, window: const Size(900, 420));
    await _pinch(tester, outward: true);
    expect(session.changes, isEmpty);
    expect(
      tester.getSize(find.byKey(const ValueKey('video-frame'))).aspectRatio,
      closeTo(16 / 9, .0001),
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

Future<void> _pinch(
  WidgetTester tester, {
  required bool outward,
  bool cancel = false,
  VoidCallback? beforeLastUp,
}) async {
  final center = tester.getCenter(find.byKey(const ValueKey('video-surface')));
  final left = await tester.startGesture(
    center - const Offset(100, 0),
    pointer: 1,
  );
  final right = await tester.startGesture(
    center + const Offset(100, 0),
    pointer: 2,
  );
  await tester.pump();
  final delta = outward ? 45.0 : -45.0;
  await left.moveBy(Offset(-delta, 0));
  await right.moveBy(Offset(delta, 0));
  await tester.pump();
  if (cancel) {
    await left.cancel();
  } else {
    await left.up();
  }
  beforeLastUp?.call();
  await right.up();
  await tester.pump(const Duration(milliseconds: 50));
}

class _Session {
  _Session(this.player);
  final FakeNativePlayer player;
  final changes = <VideoFit>[];
  final selected = <int>[];
  late ValueChanged<int> changeEpisode;
}

Future<_Session> _mount(
  WidgetTester tester, {
  bool auto = false,
  Size? display,
  Size window = const Size(1280, 800),
  Size source = const Size(1920, 1080),
}) async {
  tester.view.physicalSize = window;
  tester.view.display.size = display ?? window;
  addTearDown(tester.view.display.resetSize);
  tester.view.devicePixelRatio = 1;
  await tester.binding.setSurfaceSize(window);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final session = _Session(
    FakeNativePlayer(width: source.width.toInt(), height: source.height.toInt())
      ..isPlaying = true,
  );
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('fqapp/native_player'),
    (call) async {
      if (call.method == 'gestureLevels') {
        return {'brightness': .5, 'volume': .5};
      }
      return null;
    },
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await session.player.dispose();
    messenger.setMockMethodCallHandler(
      const MethodChannel('fqapp/native_player'),
      null,
    );
    await tester.binding.setSurfaceSize(null);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  var fit = VideoFit.contain;
  var episode = 0;
  await tester.pumpWidget(
    MaterialApp(
      home: StatefulBuilder(
        builder: (context, setState) {
          session.changeEpisode = (index) => setState(() => episode = index);
          return VideoPlayerChrome(
            player: session.player,
            title: '画幅手势',
            episodes: List.generate(
              3,
              (i) => Chapter(itemId: '$i', title: '第${i + 1}集', volumeName: ''),
            ),
            currentIndex: episode,
            duration: session.player.duration,
            playing: true,
            shortSeries: true,
            newPlayerBottomStyle: true,
            openFullScreen: !auto,
            layoutMode: auto
                ? PlayerLayoutMode.auto
                : PlayerLayoutMode.immersive,
            splitPanel: auto ? const SizedBox.expand() : null,
            landscapeLockEnabled: true,
            videoFit: fit,
            onVideoFitChanged: (next) {
              session.changes.add(next);
              setState(() => fit = next);
            },
            onSelectEpisode: (index) async => session.selected.add(index),
            onError: (error) => fail('$error'),
            child: const ColoredBox(color: Colors.black),
          );
        },
      ),
    ),
  );
  await tester.pumpAndSettle();
  return session;
}
