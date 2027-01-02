import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/main.dart';
import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/widgets/home/classic_home_skeleton.dart';
import 'package:fqapp/widgets/home/home_header_skeleton.dart';
import 'package:fqapp/widgets/home/home_skeleton.dart';
import 'package:fqapp/widgets/home/home_tab_bar.dart';
import 'package:fqapp/widgets/desktop_shell_scope.dart';

import 'support/pump_until.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final style in AppThemeStyle.values) {
    for (final mode in [
      (desktop: false, large: false),
      (desktop: false, large: true),
      (desktop: true, large: false),
      (desktop: true, large: true),
    ]) {
      final large = mode.large;
      testWidgets(
        '启动顶栏与首页内容对齐 ${style.name} $mode',
        (tester) async {
          await tester.binding.setSurfaceSize(
            mode.desktop
                ? const Size(1000, 720)
                : large
                ? const Size(320, 610)
                : const Size(390, 800),
          );
          addTearDown(() => tester.binding.setSurfaceSize(null));
          final ready = Completer<void>();
          final feed = Completer<HomepagePage>();
          final semantics = tester.ensureSemantics();
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                homeProvider.overrideWith(
                  () => HomeNotifier(
                    homepageLoader:
                        ({
                          int tabType = 2,
                          int offset = 0,
                          String? sessionId,
                        }) => feed.future,
                    searchLoader: (query, {int page = 1}) async => [],
                  ),
                ),
              ],
              child: MaterialApp(
                theme: AppTheme.createTheme(
                  large ? Brightness.dark : Brightness.light,
                  style: style,
                ),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    padding: const EdgeInsets.only(top: 24, bottom: 34),
                    textScaler: TextScaler.linear(large ? 1.65 : 1),
                    disableAnimations: true,
                  ),
                  child: DesktopShellScope(
                    hasFrame: mode.desktop,
                    child: child!,
                  ),
                ),
                home: AppBootstrap(
                  initializer: () => ready.future,
                  child: const HomePage(),
                ),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 400));
          final placeholder = find.byType(HomeHeaderSkeleton);
          final header = tester.getRect(placeholder);
          expect(header.top, 24);
          final contentTop = header.bottom;
          final skeleton = style == AppThemeStyle.archive
              ? find.byType(HomeSkeleton)
              : find.byType(ClassicHomeSkeleton);
          expect(tester.getTopLeft(skeleton).dy, contentTop);
          expect(find.byType(HomeTabBar), findsNothing);
          expect(find.bySemanticsLabel('搜索'), findsNothing);
          expect(find.bySemanticsLabel('正在读取本地数据…'), findsOneWidget);
          semantics.dispose();
          expect(tester.takeException(), isNull);

          // 只滚动 feed。固定顶栏不能随内容向上消失。
          await tester.dragFrom(
            Offset(180, contentTop + 160),
            const Offset(0, -100),
          );
          await tester.pump(const Duration(milliseconds: 300));
          expect(tester.getRect(placeholder), header);

          ready.complete();
          await pumpUntilFound(tester, find.byType(HomeTabBar));
          expect(find.byType(HomeHeaderSkeleton), findsNothing);
          final realHeaderBottom = tester.getTopLeft(skeleton).dy;
          expect(realHeaderBottom, closeTo(contentTop, 0.1));
          expect(find.byType(HomeTabBar), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: TargetPlatformVariant({
          mode.desktop ? TargetPlatform.windows : TargetPlatform.android,
        }),
      );
    }
  }
}
