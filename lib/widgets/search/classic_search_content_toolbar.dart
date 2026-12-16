import 'dart:math' as math;

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../home/home_design.dart';
import '../home/home_shelf.dart';

/// 经典搜索内容区第一行：单一筛选入口、当前条件摘要与视图切换。
///
/// 评分、状态、字数和分类词都收进筛选面板；这里只保留一个低干扰入口，
/// 有筛选时显示数量和摘要，不再把多个下拉框横铺在页面上。
class ClassicSearchContentToolbar extends StatelessWidget {
  static const double height = 44;

  final bool shuqi;
  final bool filtersEnabled;
  final int activeFilterCount;
  final String? filterSummary;
  final VoidCallback? onOpenFilters;
  final bool listView;
  final VoidCallback onToggleLayout;

  const ClassicSearchContentToolbar({
    super.key,
    required this.shuqi,
    required this.filtersEnabled,
    required this.activeFilterCount,
    required this.filterSummary,
    required this.onOpenFilters,
    required this.listView,
    required this.onToggleLayout,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final rowHeight = math.max(
      height,
      MediaQuery.textScalerOf(context).scale(13) * 1.4 + 18,
    );
    return Padding(
      padding: const EdgeInsets.only(
        left: homeGutter - 10,
        right: homeGutter - 8,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: rowHeight),
        child: Row(
          children: [
            if (shuqi)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 10),
                  child: Text(
                    '书旗来源暂不提供评分',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.3,
                      color: palette.muted,
                    ),
                  ),
                ),
              )
            else if (filtersEnabled) ...[
              _filterButton(palette),
              if (filterSummary != null && filterSummary!.isNotEmpty)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(
                      filterSummary!,
                      key: const Key('search-filter-summary'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.3,
                        color: palette.muted,
                      ),
                    ),
                  ),
                )
              else
                const Spacer(),
            ] else
              const Spacer(),
            IconButton(
              key: const Key('search-layout-toggle'),
              tooltip: listView ? '切换为封面视图' : '切换为无封面列表',
              onPressed: onToggleLayout,
              padding: EdgeInsets.zero,
              iconSize: 19,
              color: palette.ink,
              style: IconButton.styleFrom(
                minimumSize: const Size(height, height),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: Icon(listView ? LucideIcons.layout_grid : LucideIcons.list),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filterButton(HomePalette palette) {
    final active = activeFilterCount > 0;
    final foreground = active ? palette.accentText : palette.ink;
    final label = active ? '筛选，已选 $activeFilterCount 项' : '筛选';
    return Semantics(
      button: true,
      enabled: onOpenFilters != null,
      label: label,
      onTap: onOpenFilters,
      excludeSemantics: true,
      child: InkWell(
        key: const Key('search-filter-button'),
        onTap: onOpenFilters,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: height,
            minHeight: height,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  LucideIcons.sliders_horizontal,
                  size: 15,
                  color: foreground,
                ),
                const SizedBox(width: 6),
                Text(
                  '筛选',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                    color: foreground,
                  ),
                ),
                if (active) ...[
                  const SizedBox(width: 6),
                  Container(
                    key: const Key('search-filter-count'),
                    constraints: const BoxConstraints(
                      minWidth: 18,
                      minHeight: 18,
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: palette.accentFill,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Text(
                      '$activeFilterCount',
                      style: TextStyle(
                        fontSize: 10.5,
                        height: 1.1,
                        fontWeight: FontWeight.w700,
                        color: palette.onAccent,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 按作品 ID 查找命中后的提示行；只在结果态出现，随内容一起滚动。
class ClassicSearchIdLookupHint extends StatelessWidget {
  /// 「按关键词搜索」要用输入框里的当前文字，调用方直接传入当前文本。
  final VoidCallback onKeywordSearch;

  const ClassicSearchIdLookupHint({super.key, required this.onKeywordSearch});

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(homeGutter, 2, homeGutter, 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '按作品 ID 查找',
              style: TextStyle(fontSize: 12, height: 1.2, color: palette.muted),
            ),
          ),
          TextButton(
            onPressed: onKeywordSearch,
            style: TextButton.styleFrom(
              foregroundColor: palette.accentText,
              minimumSize: Size.zero,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              '按关键词搜索',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}
