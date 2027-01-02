import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/playlet_comment.dart';
import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/models/video_fit.dart';
import 'package:fqapp/pages/player_page.dart';
import 'package:fqapp/services/player_panel_preferences.dart';
import 'package:fqapp/services/player_style_config.dart';
import 'package:fqapp/widgets/player/video_fit_row.dart';
import 'package:fqapp/widgets/video_player_chrome.dart';

import 'support/controlled_player.dart';

void main() {
  late VideoFit previousPortrait;
  late VideoFit previousLandscape;
  setUp(() {
    previousPortrait = PlayerPanelPreferences.videoFit.value;
    previousLandscape = PlayerPanelPreferences.landscapeVideoFit.value;
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() {
    PlayerPanelPreferences.videoFit.value = previousPortrait;
    PlayerPanelPreferences.landscapeVideoFit.value = previousLandscape;
  });

  test('旧竖屏铺满选择不迁移到横屏，横屏默认为完整显示', () async {
    for (final legacy in [true, false]) {
      SharedPreferences.setMockInitialValues({'is_fill_screen': legacy});
      PlayerPanelPreferences.loadVideoFit(
        await SharedPreferences.getInstance(),
      );
      expect(
        PlayerPanelPreferences.videoFit.value,
        legacy ? VideoFit.fillFrame : VideoFit.contain,
      );
      expect(PlayerPanelPreferences.landscapeVideoFit.value, VideoFit.contain);
    }
  });

  test('横竖屏画幅分别保存并在重新读取后恢复', () async {
    expect(
      await PlayerPanelPreferences.saveVideoFit(VideoFit.adaptive),
      isTrue,
    );
    expect(
      await PlayerPanelPreferences.saveVideoFit(
        VideoFit.fillFrame,
        landscape: true,
      ),
      isTrue,
    );
    final preferences = await SharedPreferences.getInstance();
    expect(
      preferences.getString(PlayerPanelPreferences.videoFitKey),
      VideoFit.adaptive.storageName,
    );
    expect(
      preferences.getString(PlayerPanelPreferences.landscapeVideoFitKey),
      VideoFit.fillFrame.storageName,
    );
    PlayerPanelPreferences.videoFit.value = VideoFit.fillFrame;
    PlayerPanelPreferences.landscapeVideoFit.value = VideoFit.contain;
    await preferences.reload();
    PlayerPanelPreferences.loadVideoFit(preferences);
    expect(PlayerPanelPreferences.videoFit.value, VideoFit.adaptive);
    expect(PlayerPanelPreferences.landscapeVideoFit.value, VideoFit.fillFrame);
    await PlayerPanelPreferences.saveVideoFit(
      VideoFit.contain,
      landscape: true,
    );
    expect(PlayerPanelPreferences.videoFit.value, VideoFit.adaptive);
  });

  test('横屏自动档和未知存档都回到完整显示', () async {
    for (final stored in ['auto', 'unknown', 1]) {
      SharedPreferences.setMockInitialValues({
        PlayerPanelPreferences.landscapeVideoFitKey: stored,
      });
      PlayerPanelPreferences.loadVideoFit(
        await SharedPreferences.getInstance(),
      );
      expect(PlayerPanelPreferences.landscapeVideoFit.value, VideoFit.contain);
    }
    expect(
      await PlayerPanelPreferences.saveVideoFit(
        VideoFit.adaptive,
        landscape: true,
      ),
      isTrue,
    );
    final preferences = await SharedPreferences.getInstance();
    expect(
      preferences.getString(PlayerPanelPreferences.landscapeVideoFitKey),
      VideoFit.contain.storageName,
    );
  });

  for (final size in [const Size(800, 600), const Size(900, 420)]) {
    testWidgets('画幅菜单按可用窗口保留选项 $size', (tester) async {
      await _window(tester, size);
      final changes = <VideoFit>[];
      final tablet = size.height >= 480;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.8)),
            child: child!,
          ),
          home: Scaffold(
            body: VideoFitRow(
              landscape: tablet,
              initialFit: VideoFit.contain,
              onChanged: changes.add,
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('player-more-video-fit-row')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('video-fit-auto')),
        tablet ? findsNothing : findsOneWidget,
      );
      if (tablet) {
        expect(find.text('横屏画幅'), findsOneWidget);
        expect(find.textContaining('竖剧横放'), findsOneWidget);
      }
      final fill = find.byKey(const ValueKey('video-fit-cover'));
      await tester.ensureVisible(fill);
      await tester.tap(fill);
      await tester.pumpAndSettle();
      expect(changes, [VideoFit.fillFrame]);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  testWidgets('画幅对话框打开后旋转仍写回原方向', (tester) async {
    await _window(tester, const Size(800, 600));
    final portrait = <VideoFit>[];
    final landscape = <VideoFit>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth > constraints.maxHeight;
              return VideoFitRow(
                landscape: wide,
                initialFit: wide ? VideoFit.contain : VideoFit.adaptive,
                onChanged: wide ? landscape.add : portrait.add,
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('player-more-video-fit-row')));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(420, 900);
    await tester.binding.setSurfaceSize(const Size(420, 900));
    await tester.pumpAndSettle();
    expect(find.text('横屏画幅'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('video-fit-cover')));
    await tester.pumpAndSettle();
    expect(landscape, [VideoFit.fillFrame]);
    expect(portrait, isEmpty);
    expect(find.text(VideoFit.adaptive.label), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('播放页旋转与窄窗读取各自偏好，旧回调不写错方向', (tester) async {
    await _window(tester, const Size(420, 900));
    final style = PlayerStyleConfig.instance;
    PlayerStyleConfig.instance = const PlayerStyleConfig(
      useNewPlayerBottomStyle: true,
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('fqapp/native_player');
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() {
      PlayerStyleConfig.instance = style;
      messenger.setMockMethodCallHandler(channel, null);
    });
    await PlayerPanelPreferences.saveVideoFit(VideoFit.adaptive);
    await PlayerPanelPreferences.saveVideoFit(
      VideoFit.contain,
      landscape: true,
    );
    final player = ControlledNativePlayer();
    await tester.pumpWidget(
      MaterialApp(
        home: PlayerPage(
          bookId: 'fit-book',
          title: '画幅偏好测试',
          eps: [Chapter(itemId: '1', title: '第1集', volumeName: '')],
          startIndex: 0,
          shortSeries: true,
          historyStore: ControlledReaderStore(),
          seriesLoader: (_) async => SeriesDetail.empty,
          danmakuFetcher: (_) async => const PlayletCommentPage(),
          contentLoader: (_) async => {
            'video_url': 'https://example.invalid/1.mp4',
          },
          playerFactory: () => player,
        ),
      ),
    );
    await _flush(tester);
    await _flush(tester);
    VideoPlayerChrome chrome() =>
        tester.widget<VideoPlayerChrome>(find.byType(VideoPlayerChrome));
    expect(chrome().videoFit, VideoFit.adaptive);
    final portraitChange = chrome().onVideoFitChanged!;
    tester.view.physicalSize = const Size(800, 600);
    await tester.binding.setSurfaceSize(const Size(800, 600));
    await _flush(tester);
    expect(chrome().videoFit, VideoFit.contain);
    chrome().onVideoFitChanged!(VideoFit.fillFrame);
    await _flush(tester);
    expect(chrome().videoFit, VideoFit.fillFrame);
    expect(PlayerPanelPreferences.videoFit.value, VideoFit.adaptive);

    portraitChange(VideoFit.contain);
    await _flush(tester);
    expect(PlayerPanelPreferences.videoFit.value, VideoFit.contain);
    expect(chrome().videoFit, VideoFit.fillFrame);

    tester.view.physicalSize = const Size(900, 420);
    await tester.binding.setSurfaceSize(const Size(900, 420));
    await _flush(tester);
    expect(chrome().videoFit, VideoFit.contain);
    chrome().onVideoFitChanged!(VideoFit.adaptive);
    await _flush(tester);
    expect(PlayerPanelPreferences.videoFit.value, VideoFit.adaptive);
    expect(PlayerPanelPreferences.landscapeVideoFit.value, VideoFit.fillFrame);
    expect(
      player.calls.where((call) => call.startsWith('create:')),
      hasLength(1),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await _flush(tester);
    expect(player.disposed, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

Future<void> _window(WidgetTester tester, Size size) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  await tester.binding.setSurfaceSize(size);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await _flush(tester);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    await tester.binding.setSurfaceSize(null);
  });
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}
