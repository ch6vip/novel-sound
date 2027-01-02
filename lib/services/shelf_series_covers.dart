import '../models/media_item.dart';
import 'cover_url_expiry.dart';
import 'plugin_manager.dart';
import 'series_detail_cache.dart';
import 'shelf_store.dart';

/// Share the shelf update cadence and fetch at most one series batch per pass.
class ShelfSeriesCovers {
  ShelfSeriesCovers({SeriesDetailCache? cache})
    : _cache = cache ?? SeriesDetailCache.instance;

  final SeriesDetailCache _cache;
  static final _seriesId = RegExp(r'^[0-9]+$');
  int _cursor = 0;

  String? _candidate(ShelfRecord record) {
    final item = record.item;
    if (!isVideoKind(item.kind) ||
        record.editedFields.contains('cover') ||
        !PluginManager.instance.usesCore(item.source)) {
      return null;
    }
    final id = (item.seriesId ?? item.id).trim();
    if (id == item.episodeId || !_seriesId.hasMatch(id)) return null;
    return item.cover.trim().isEmpty || isCoverUrlExpiredOrExpiring(item.cover)
        ? id
        : null;
  }

  Future<void> refresh(
    List<ShelfRecord> records, {
    required Future<bool> Function() canFetch,
  }) async {
    final batch = <String, List<ShelfRecord>>{};
    var index = _cursor;
    for (var count = 0; count < records.length; count++) {
      final record = records[index++ % records.length];
      final id = _candidate(record);
      if (id == null) continue;
      (batch[id] ??= []).add(record);
      if (batch.length >= _cache.batchSize) break;
    }
    if (batch.isEmpty || !await canFetch()) return;
    // A broken first row must not starve the rest of the shelf.
    _cursor = index % records.length;
    await _cache.warm(batch.keys);
    final shelf = ShelfStore.instance;
    final updates = <MediaItem>[];
    for (final entry in batch.entries) {
      final cover = _cache.peek(entry.key)?.cover.trim() ?? '';
      if (!isRemoteCoverUrl(cover) ||
          (Uri.tryParse(cover)?.host.isEmpty ?? true) ||
          isCoverUrlExpiredOrExpiring(cover, refreshWindow: Duration.zero)) {
        continue;
      }
      for (final record in entry.value) {
        final current = shelf.recordOf(record.item);
        if (current == null ||
            current.addedAt != record.addedAt ||
            current.item.cover != record.item.cover ||
            current.editedFields.contains('cover')) {
          continue;
        }
        updates.add(current.item.copyWith(cover: cover, creationStatus: -1));
      }
    }
    if (updates.isNotEmpty) await shelf.backfillMetadataBatch(updates);
  }
}
