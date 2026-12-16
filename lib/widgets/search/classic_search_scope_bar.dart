import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../home/home_design.dart';
import '../home/home_shelf.dart';
import 'classic_search_source_switch.dart';

/// 经典搜索页的范围条：轻量频道页签 + 固定的番茄/书旗来源切换。
///
/// 频道只占据自己的可横滚区域，来源切换始终固定在右侧；书旗态下频道降低
/// 透明度并停止响应，来源仍可直接切回番茄。
class ClassicSearchScopeBar extends StatelessWidget {
  static const double fadeWidth = 24;

  final List<String> categories;
  final int selectedIndex;
  final bool shuqi;
  final ValueChanged<int> onSelectCategory;
  final ValueChanged<bool> onSelectSource;

  const ClassicSearchScopeBar({
    super.key,
    required this.categories,
    required this.selectedIndex,
    required this.shuqi,
    required this.onSelectCategory,
    required this.onSelectSource,
  });

  /// 范围条高度：48dp 起，随字体缩放长大。
  static double heightFor(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    return math.max(48, scaler.scale(13) * 1.4 + 18);
  }

  @override
  Widget build(BuildContext context) {
    final height = heightFor(context);
    return SizedBox(
      key: const Key('search-category-tabs'),
      height: height,
      child: Row(
        children: [
          Expanded(
            child: _SearchChannelTabs(
              categories: categories,
              selectedIndex: selectedIndex,
              shuqi: shuqi,
              height: height,
              onSelected: onSelectCategory,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 6, right: homeGutter),
            child: ClassicSearchSourceSwitch(
              shuqi: shuqi,
              tapHeight: height,
              onChanged: onSelectSource,
            ),
          ),
        ],
      ),
    );
  }
}

class _SearchChannelTabs extends StatefulWidget {
  const _SearchChannelTabs({
    required this.categories,
    required this.selectedIndex,
    required this.shuqi,
    required this.height,
    required this.onSelected,
  });

  final List<String> categories;
  final int selectedIndex;
  final bool shuqi;
  final double height;
  final ValueChanged<int> onSelected;

  @override
  State<_SearchChannelTabs> createState() => _SearchChannelTabsState();
}

class _SearchChannelTabsState extends State<_SearchChannelTabs> {
  final ScrollController _scroll = ScrollController();
  late List<GlobalKey> _tabKeys = _buildTabKeys();
  bool _canScrollLeft = false;
  bool _canScrollRight = false;
  bool _revealScheduled = false;

  List<GlobalKey> _buildTabKeys() => [
    for (final _ in widget.categories) GlobalKey(),
  ];

  @override
  void initState() {
    super.initState();
    _scheduleRevealSelected();
  }

  @override
  void didUpdateWidget(covariant _SearchChannelTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.categories.length != widget.categories.length) {
      _tabKeys = _buildTabKeys();
    }
    if (oldWidget.selectedIndex != widget.selectedIndex ||
        oldWidget.categories.length != widget.categories.length ||
        oldWidget.shuqi != widget.shuqi) {
      _scheduleRevealSelected();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _scheduleRevealSelected() {
    if (_revealScheduled) return;
    _revealScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealScheduled = false;
      if (!mounted) return;
      _syncScrollEdges();
      if (widget.shuqi) return;
      final index = widget.selectedIndex;
      if (index < 0 || index >= _tabKeys.length) return;
      final target = _tabKeys[index].currentContext;
      if (target == null) return;
      final palette = HomePalette.of(context);
      final duration = palette.eink || MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 180);
      unawaited(
        Scrollable.ensureVisible(
          target,
          alignment: 0.5,
          duration: duration,
          curve: Curves.easeOutCubic,
        ),
      );
    });
  }

  void _syncScrollEdges([ScrollMetrics? metrics]) {
    final current = metrics ?? (_scroll.hasClients ? _scroll.position : null);
    if (current == null || !mounted) return;
    final canLeft = current.pixels > 0.5;
    final canRight = current.pixels < current.maxScrollExtent - 0.5;
    if (canLeft == _canScrollLeft && canRight == _canScrollRight) return;
    setState(() {
      _canScrollLeft = canLeft;
      _canScrollRight = canRight;
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final disabled = widget.shuqi;
    final tabs = NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        _syncScrollEdges(notification.metrics);
        return false;
      },
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (bounds) {
          if ((!_canScrollLeft && !_canScrollRight) ||
              bounds.width <= ClassicSearchScopeBar.fadeWidth * 2) {
            return const LinearGradient(
              colors: [Colors.black, Colors.black],
            ).createShader(bounds);
          }
          final fade = ClassicSearchScopeBar.fadeWidth / bounds.width;
          final gradient = switch ((_canScrollLeft, _canScrollRight)) {
            (true, true) => LinearGradient(
              colors: const [
                Colors.transparent,
                Colors.black,
                Colors.black,
                Colors.transparent,
              ],
              stops: [0, fade, 1 - fade, 1],
            ),
            (true, false) => LinearGradient(
              colors: const [Colors.transparent, Colors.black, Colors.black],
              stops: [0, fade, 1],
            ),
            (false, true) => LinearGradient(
              colors: const [Colors.black, Colors.black, Colors.transparent],
              stops: [0, 1 - fade, 1],
            ),
            _ => const LinearGradient(colors: [Colors.black, Colors.black]),
          };
          return gradient.createShader(bounds);
        },
        child: SingleChildScrollView(
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.only(
            left: homeGutter - 2,
            right: homeGutter - 2,
          ),
          child: Row(
            children: [
              for (var index = 0; index < widget.categories.length; index++)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: _tab(
                    context,
                    palette,
                    index,
                    widget.categories[index],
                    selected: !disabled && index == widget.selectedIndex,
                    enabled: !disabled,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return IgnorePointer(
      ignoring: disabled,
      child: Opacity(opacity: disabled ? 0.4 : 1, child: tabs),
    );
  }

  Widget _tab(
    BuildContext context,
    HomePalette palette,
    int index,
    String label, {
    required bool selected,
    required bool enabled,
  }) {
    final duration = palette.eink || MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      onTap: enabled ? () => widget.onSelected(index) : null,
      child: InkWell(
        key: _tabKeys[index],
        onTap: enabled ? () => widget.onSelected(index) : null,
        borderRadius: BorderRadius.circular(10),
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        hoverColor: Colors.transparent,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: 48, minHeight: widget.height),
          child: Center(
            child: AnimatedContainer(
              duration: duration,
              curve: Curves.easeOutCubic,
              constraints: const BoxConstraints(minHeight: 36),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: selected ? palette.soft : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: selected && palette.eink
                      ? palette.ink
                      : Colors.transparent,
                  width: 1,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedDefaultTextStyle(
                    duration: duration,
                    curve: Curves.easeOutCubic,
                    style: TextStyle(
                      fontSize: selected ? 16 : 14.5,
                      height: 1.1,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? palette.ink : palette.muted,
                    ),
                    child: Text(label, maxLines: 1),
                  ),
                  const SizedBox(height: 4),
                  AnimatedContainer(
                    duration: duration,
                    curve: Curves.easeOutCubic,
                    width: selected ? 16 : 0,
                    height: 2.5,
                    decoration: BoxDecoration(
                      color: selected ? palette.ink : Colors.transparent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
