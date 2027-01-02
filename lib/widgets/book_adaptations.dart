import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../models/related_series.dart';
import '../services/book_adaptations.dart';
import '../services/drama_feature_preferences.dart';
import '../services/platform_capabilities.dart';
import 'home/home_media_card.dart';

/// Optional detail-page rail. Do not reserve space until the original book
/// has been verified for at least one other playable series.
class BookAdaptationsSection extends StatelessWidget {
  const BookAdaptationsSection({
    super.key,
    required this.bookId,
    required this.onOpen,
    this.currentSeriesId,
    this.loader,
  });

  final String bookId;
  final String? currentSeriesId;
  final ValueChanged<RelatedSeries> onOpen;
  final Future<BookAdaptationsResult> Function(String)? loader;

  @override
  Widget build(BuildContext context) {
    if (!supportsVideoPlayback ||
        !RegExp(r'^[1-9][0-9]{0,19}$').hasMatch(bookId)) {
      return const SizedBox.shrink();
    }
    return ValueListenableBuilder<bool>(
      valueListenable: DramaFeaturePreferences.visibility,
      builder: (context, visible, _) => visible
          ? _AdaptationsRail(
              key: ValueKey((bookId, currentSeriesId)),
              section: this,
            )
          : const SizedBox.shrink(),
    );
  }
}

class _AdaptationsRail extends StatefulWidget {
  const _AdaptationsRail({required super.key, required this.section});
  final BookAdaptationsSection section;

  @override
  State<_AdaptationsRail> createState() => _AdaptationsRailState();
}

class _AdaptationsRailState extends State<_AdaptationsRail> {
  late final _result = _load();

  Future<BookAdaptationsResult?> _load() async {
    final section = widget.section;
    final loader = section.loader;
    final service = BookAdaptationsService.instance;
    final result = await (loader ?? service.load)(section.bookId);
    final current = section.currentSeriesId;
    // The detail page may have found its book in a fallback record. Do
    // not show other works without verifying the current series as well.
    if (current != null &&
        result.items.isNotEmpty &&
        !result.items.any((item) => item.id == current)) {
      if (!mounted ||
          loader != null ||
          (await service.verifyAdditional(section.bookId, [current])).isEmpty) {
        return null;
      }
    }
    return result;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<BookAdaptationsResult?>(
    future: _result,
    builder: (context, snapshot) {
      final section = widget.section;
      final items = snapshot.data?.items
          .where(
            (item) => !item.unavailable && item.id != section.currentSeriesId,
          )
          .toList();
      if (items == null || items.isEmpty) return const SizedBox.shrink();
      final theme = Theme.of(context);
      final title = section.currentSeriesId == null ? '本书改编' : '同原著改编';
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(title, style: theme.textTheme.titleMedium),
                ),
                TextButton(
                  onPressed: () async {
                    final item = await showBookAdaptations(
                      context,
                      items,
                      title: title,
                    );
                    if (mounted &&
                        item != null &&
                        DramaFeaturePreferences.visible) {
                      widget.section.onOpen(item);
                    }
                  },
                  child: Text('查看 ${items.length} 部 ›'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final item in items)
                    Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: SizedBox(
                        width: 108,
                        child: Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            key: ValueKey('book-adaptation-${item.id}'),
                            borderRadius: BorderRadius.circular(10),
                            onTap: () => section.onOpen(item),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _cover(item, 108),
                                const SizedBox(height: 7),
                                Text(
                                  item.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium,
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  _caption(item),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}

String _caption(RelatedSeries item) => [
  item.kind == 'manju' ? '漫剧' : '短剧',
  if (item.season != null) '第${item.season}季',
  if (item.episodeCount > 0) '${item.episodeCount}集',
].join(' · ');

Widget _cover(RelatedSeries item, double width) => ClipRRect(
  borderRadius: BorderRadius.circular(9),
  child: SizedBox(
    width: width,
    height: width * 1.4,
    child: StoryCover(
      item: MediaItem(
        id: item.id,
        title: item.title,
        cover: item.cover,
        kind: item.kind,
        author: '',
        ep: '',
        badge: '',
      ),
      cacheWidth: (width * 3).round(),
    ),
  ),
);

Future<RelatedSeries?> showBookAdaptations(
  BuildContext context,
  List<RelatedSeries> items, {
  String title = '选择改编作品',
  Set<String> matchedSeriesIds = const {},
}) => showModalBottomSheet<RelatedSeries>(
  context: context,
  useSafeArea: true,
  isScrollControlled: true,
  builder: (context) => SafeArea(
    top: false,
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .75,
      ),
      child: ListView.builder(
        shrinkWrap: true,
        itemCount: items.length + 1,
        padding: const EdgeInsets.symmetric(vertical: 12),
        itemBuilder: (context, index) {
          if (index == 0) {
            return ListTile(
              title: Text(title, style: Theme.of(context).textTheme.titleLarge),
              trailing: CloseButton(onPressed: () => Navigator.pop(context)),
            );
          }
          final item = items[index - 1];
          return ListTile(
            key: ValueKey('choose-adaptation-${item.id}'),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 20,
              vertical: 5,
            ),
            leading: _cover(item, 40),
            title: Text(item.title),
            subtitle: Text(
              [
                _caption(item),
                if (matchedSeriesIds.contains(item.id)) '匹配当前章节',
              ].join(' · '),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.pop(context, item),
          );
        },
      ),
    ),
  ),
);
