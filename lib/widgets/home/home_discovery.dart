// 分页榜单与简介瀑布流源自小爱同学的 mod41、43–48，适配可变字号和惰性布局。
import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';

import '../../models/book_detail.dart' show formatCounter;
import '../../models/media_item.dart';
import '../../models/rank.dart';
import 'home_design.dart';
import 'home_media_card.dart';
import 'home_shelf.dart';

Future<List<MediaItem>> loadDiscoveryRank(
  Future<RankBoard> Function(int) fetch,
) async {
  final result = <MediaItem>[];
  final seen = <String>{};
  var offset = 0;
  for (var page = 0; page < 3; page++) {
    final RankBoard board;
    try {
      board = await fetch(offset);
    } catch (_) {
      if (result.isEmpty) rethrow;
      break;
    }
    final before = result.length;
    for (final entry in board.entries) {
      if (entry.id.isEmpty || !seen.add(entry.id)) continue;
      result.add(entry.toMediaItem());
      if (result.length == 24) return result;
    }
    if (!board.hasMore || result.length == before) break;
    offset += board.entries.length;
  }
  return result;
}

String _tag(MediaItem book) =>
    book.categories.firstOrNull ??
    book.rankTags.firstOrNull ??
    book.badge.trim();

String _detail(MediaItem book) {
  final count = formatCounter(book.readCount);
  return count.isEmpty ? book.author : '$count人在读';
}

// 小爱同学 mod45–48 的标签样式。忽略书源下发的低对比度颜色。
class _DiscoveryChip extends StatelessWidget {
  const _DiscoveryChip(this.label, {this.rank = false});

  final String label;
  final bool rank;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final (background, foreground) = switch ((
      palette.eink,
      palette.dark,
      rank,
    )) {
      (true, _, _) => (palette.soft, palette.ink),
      (_, true, _) => (const Color(0xff3b3026), const Color(0xfff0c99a)),
      (_, _, true) => (const Color(0xfffbf0dc), const Color(0xff86530c)),
      _ => (const Color(0xfffbeedf), const Color(0xff924c16)),
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11, height: 1.3, color: foreground),
        ),
      ),
    );
  }
}

class DiscoveryRank extends StatelessWidget {
  const DiscoveryRank({
    super.key,
    required this.books,
    required this.loading,
    required this.onOpen,
  });
  final List<MediaItem> books;
  final bool loading;
  final ValueChanged<MediaItem> onOpen;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: homeGutter),
    child: LayoutBuilder(
      builder: (context, bounds) {
        final scaler = MediaQuery.textScalerOf(context);
        final width = bounds.maxWidth;
        final minimum = 80 + 5 * scaler.scale(14);
        final columns = width >= 4 * minimum + 36
            ? 4
            : width >= minimum * 2 + 12
            ? 2
            : 1;
        final rows = columns == 4 ? 2 : 4;
        final size = columns * rows;
        // 窄屏下分类和在读人数可分行，预留两行元数据高度，翻页不跳动。
        final height = math.max(
          80.0,
          (scaler.scale(14) * 2.8 + scaler.scale(11) * 2.8).ceil() + 16.0,
        );
        final count = (books.length.clamp(0, 24) / size).ceil();
        final palette = HomePalette.of(context);
        return SizedBox(
          height: height * rows + 24,
          child: loading
              ? const Center(child: CircularProgressIndicator())
              : PageView.builder(
                  key: ValueKey((size, count, books.firstOrNull?.id)),
                  itemCount: count,
                  itemBuilder: (context, page) => Column(
                    children: [
                      Expanded(
                        child: GridView.builder(
                          primary: false,
                          padding: EdgeInsets.zero,
                          physics: const NeverScrollableScrollPhysics(),
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: columns,
                                crossAxisSpacing: 12,
                                mainAxisExtent: height,
                              ),
                          itemCount: math.min(size, books.length - page * size),
                          itemBuilder: (context, i) {
                            final index = page * size + i;
                            final item = books[index];
                            final tag = item.badge.trim().isEmpty
                                ? _tag(item)
                                : item.badge.trim();
                            final detail = _detail(item);
                            return HomePressable(
                              onTap: () => onOpen(item),
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 24,
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        '${index + 1}',
                                        style: TextStyle(
                                          color: index < 3
                                              ? palette.accentText
                                              : palette.muted,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (width / columns >= 140) ...[
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(6),
                                      child: SizedBox(
                                        width: 44,
                                        height: 62,
                                        child: StoryCover(
                                          item: item,
                                          cacheWidth: 144,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                  ],
                                  Expanded(
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Flexible(
                                          child: Text(
                                            item.title,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 14,
                                              height: 1.3,
                                              fontWeight: FontWeight.w600,
                                              color: palette.ink,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Wrap(
                                          spacing: 4,
                                          runSpacing: 2,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          children: [
                                            if (tag.isNotEmpty)
                                              _DiscoveryChip(tag, rank: true),
                                            if (detail.isNotEmpty)
                                              Text(
                                                detail,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  height: 1.3,
                                                  color: palette.muted,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                      SizedBox(
                        height: 24,
                        child: count <= 1
                            ? null
                            : Semantics(
                                label: '第${page + 1}页，共$count页',
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    for (var dot = 0; dot < count; dot++)
                                      Container(
                                        margin: const EdgeInsets.symmetric(
                                          horizontal: 3,
                                        ),
                                        height: 5,
                                        width: dot == page ? 16 : 5,
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                          color: dot == page
                                              ? palette.accentText
                                              : palette.muted.withValues(
                                                  alpha: .45,
                                                ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
        );
      },
    ),
  );
}

class DiscoveryMasonry extends StatelessWidget {
  const DiscoveryMasonry({
    super.key,
    required this.items,
    required this.width,
    required this.onOpen,
  });
  final List<MediaItem> items;
  final double width;
  final void Function(MediaItem, Object) onOpen;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final n =
        ((width + homeGridGap) /
                (math.max(128.0, scaler.scale(14) * 8) + homeGridGap))
            .floor()
            .clamp(1, homeShelfColumns(context, width));
    final cardWidth = (width + homeGridGap) / n - homeGridGap;
    final columns = List.generate(n, (_) => <int>[]);
    final heights = List.filled(n, 0.0);
    // 估算只用于分配列，实际高度由文本排版决定。追加数据不重排已有卡片。
    for (var i = 0; i < items.length; i++) {
      final col = heights.indexOf(heights.reduce(math.min));
      final item = items[i];
      columns[col].add(i);
      final lines =
          (item.intro.length * scaler.scale(12) / math.max(1, cardWidth))
              .ceil()
              .clamp(0, 4);
      heights[col] += cardWidth * 1.4 + 60 + lines * scaler.scale(12) * 1.4;
    }
    final palette = HomePalette.of(context);
    return SliverPadding(
      padding: const EdgeInsets.symmetric(
        horizontal: homeGutter - homeGridGap / 2,
      ),
      sliver: SliverCrossAxisGroup(
        slivers: [
          for (final column in columns)
            SliverCrossAxisExpanded(
              flex: 1,
              sliver: SliverList.builder(
                itemCount: column.length,
                itemBuilder: (context, row) {
                  final index = column[row];
                  final item = items[index];
                  final tag = (
                    identityHashCode(context),
                    item.kind,
                    item.id,
                    index,
                  );
                  final category = _tag(item);
                  final reasons = item.recTags
                      .map((tag) => tag.text.trim())
                      .where((text) => text.isNotEmpty && text != category)
                      .toSet()
                      .take(2);
                  final detail = _detail(item);
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(
                      homeGridGap / 2,
                      0,
                      homeGridGap / 2,
                      18,
                    ),
                    child: HomePressable(
                      onTap: () => onOpen(item, tag),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Hero(
                            tag: tag,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: AspectRatio(
                                aspectRatio: 5 / 7,
                                child: StoryCover(
                                  item: item,
                                  cacheWidth:
                                      (cardWidth *
                                              MediaQuery.devicePixelRatioOf(
                                                context,
                                              ))
                                          .round()
                                          .clamp(1, 1024),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            item.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.ink,
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          if (item.intro.trim().isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                item.intro.trim(),
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.4,
                                  color: palette.muted,
                                ),
                              ),
                            ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (category.isNotEmpty) _DiscoveryChip(category),
                              for (final reason in reasons)
                                _DiscoveryChip(reason),
                              if (detail.isNotEmpty)
                                Text(
                                  detail,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: palette.muted,
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
