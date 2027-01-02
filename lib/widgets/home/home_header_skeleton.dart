import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../services/app_style_tokens.dart';
import '../../services/desktop_platform.dart' show isWindowsDesktop;
import '../desktop_shell_scope.dart';
import 'classic_home_tab_bar.dart';
import 'home_archive.dart';
import 'home_design.dart';
import 'home_hero.dart';
import 'home_masthead.dart';
import 'home_skeleton.dart';
import 'home_tab_bar.dart';

/// 冷启动时占住首页固定顶栏。只绘制灰块，不读取书源或挂载交互控件。
class HomeHeaderSkeleton extends StatelessWidget {
  const HomeHeaderSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = AppStyleTokens.of(context);
    final palette = HomePalette.of(context);
    final classic = tokens.isClassic;
    final desktop = isWindowsDesktop && DesktopShellScope.hasFrameOf(context);
    final leadingHeight = palette.isMinimal ? 44.0 : 40.0;
    final brandHeight = _textHeight(
      context,
      HomeMasthead.brand,
      const TextStyle(
        fontSize: 20,
        height: 1.18,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.4,
      ),
    );
    final codeHeight = tokens.showDecorativeCodes
        ? 3 +
              _textHeight(
                context,
                HomeMasthead.brandCode,
                homeCodeStyle(palette, size: 8),
              )
        : 0.0;
    final heroHeight =
        palette.isExpressive && !palette.eink && !palette.builtInExpressive
        ? 56.0
        : HomeHero.searchBarHeight;
    final topHeight = classic
        ? heroHeight + HomeHero.searchBarVerticalInsets.vertical
        : math.max(leadingHeight, brandHeight + codeHeight) + 10;
    final label = Theme.of(context).textTheme.labelLarge;
    final tabTextHeight = _textHeight(
      context,
      '推荐',
      TextStyle(
        fontFamily: label?.fontFamily,
        fontFamilyFallback: label?.fontFamilyFallback,
        fontSize: classic
            ? palette.isExpressive || palette.isMinimal
                  ? 15
                  : ClassicHomeTabBar.selectedSize
            : HomeTabBar.selectedSize,
        fontWeight: classic && !palette.isMinimal
            ? FontWeight.w700
            : FontWeight.w600,
        height: classic ? 1 : 1.1,
      ),
    );
    final tabHeight = classic
        ? math.max(
                palette.isExpressive ? 48.0 : ClassicHomeTabBar.barHeight,
                tabTextHeight + 20,
              ) +
              ClassicHomeTabBar.bottomPadding
        : tabTextHeight + 24 + (desktop ? 0 : 1);

    return ExcludeSemantics(
      child: IgnorePointer(
        child: ColoredBox(
          color: palette.canvas,
          child: desktop
              ? SizedBox(
                  key: const ValueKey('home-header-skeleton-desktop'),
                  height: math.max(leadingHeight, tabHeight),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        HomeSkeletonBar(
                          width: 112,
                          height: leadingHeight,
                          radius: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(child: _tabs()),
                        const SizedBox(width: 8),
                        const HomeSkeletonBar(width: 70, height: 32, radius: 8),
                      ],
                    ),
                  ),
                )
              : Column(
                  children: [
                    SizedBox(
                      key: const ValueKey('home-header-skeleton-toolbar'),
                      height: topHeight,
                      child: Padding(
                        padding: classic
                            ? HomeHero.searchBarVerticalInsets.copyWith(
                                left: 16,
                                right: 16,
                              )
                            : const EdgeInsets.fromLTRB(16, 6, 16, 4),
                        child: Row(
                          children: [
                            if (!classic) ...[
                              const HomeSkeletonBar(
                                width: 96,
                                height: 40,
                                radius: 20,
                              ),
                              const SizedBox(width: 8),
                            ],
                            Expanded(
                              child: HomeSkeletonBar(
                                height: classic ? double.infinity : 20,
                                radius: classic ? HomeHero.searchBarRadius : 4,
                              ),
                            ),
                            const SizedBox(width: 12),
                            if (!classic) ...[
                              const HomeSkeletonBar(
                                width: 36,
                                height: 36,
                                radius: 18,
                              ),
                              const SizedBox(width: 8),
                            ],
                            HomeSkeletonBar(
                              width: classic ? heroHeight : 36,
                              height: classic ? double.infinity : 36,
                              radius: classic ? HomeHero.searchBarRadius : 18,
                            ),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(
                      key: const ValueKey('home-header-skeleton-tabs'),
                      height: tabHeight,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: _tabs(),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _tabs() => ClipRect(
    child: OverflowBox(
      alignment: Alignment.centerLeft,
      maxWidth: double.infinity,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < homeCategories.length; i++) ...[
            if (i > 0) const SizedBox(width: 22),
            const HomeSkeletonBar(width: 30, height: 12, radius: 4),
          ],
        ],
      ),
    ),
  );

  double _textHeight(BuildContext context, String text, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: Directionality.of(context),
      maxLines: 1,
    )..layout();
    final height = painter.height;
    painter.dispose();
    return height;
  }
}
