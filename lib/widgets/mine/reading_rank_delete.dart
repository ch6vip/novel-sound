import 'package:material_ui/material_ui.dart';

import '../../models/reading_stats.dart';
import '../../services/library_store.dart';
import '../../services/media_history_store.dart';

/// 基于小爱同学 mod40，预览和全部排行共用相同的选择范围与确认流程。
String readingRankItemKey(ReadingRankItem item) =>
    historyStatisticsId(item.entry);

/// 确认框（单个/批量共用）。返回是否确认删除。
Future<bool> confirmDeleteReadingRank(
  BuildContext context, {
  required int count,
  String? title,
}) async {
  final label = count == 1 ? '这条阅读记录' : '选中的 $count 条阅读记录';
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title == null ? '删除$label？' : '删除《$title》的阅读记录？'),
      scrollable: true,
      content: const Text('将删除这些书的本地阅读进度与阅读时长统计，保留书架和缓存。'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('删除'),
        ),
      ],
    ),
  );
  return ok ?? false;
}

class ReadingRankActions extends StatefulWidget {
  const ReadingRankActions({
    super.key,
    required this.items,
    required this.rowBuilder,
    this.closeAfterDelete = false,
  });
  final List<ReadingRankItem> items;
  final Widget Function(BuildContext, int, ReadingRankItem) rowBuilder;
  final bool closeAfterDelete;
  @override
  State<ReadingRankActions> createState() => _ReadingRankActionsState();
}

class _ReadingRankActionsState extends State<ReadingRankActions> {
  final selected = <String>{};
  bool editing = false;
  bool busy = false;

  @override
  void didUpdateWidget(ReadingRankActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    selected.retainAll(widget.items.map(readingRankItemKey).toSet());
  }

  void toggle(String id) => setState(() {
    editing = true;
    if (!selected.add(id)) selected.remove(id);
  });

  Future<void> remove(List<ReadingRankItem> items) async {
    if (busy || items.isEmpty) return;
    setState(() => busy = true);
    try {
      if (!await confirmDeleteReadingRank(
            context,
            count: items.length,
            title: items.length == 1 ? items.single.title : null,
          ) ||
          !mounted) {
        return;
      }
      await LibraryStore.instance.removeReadingRankEntries(
        items.map((item) => item.entry),
      );
      if (!mounted) return;
      selected.clear();
      editing = false;
      if (widget.closeAfterDelete &&
          ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(const SnackBar(content: Text('删除失败，请重试')));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final all = selected.length == items.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.end,
          children: [
            if (editing) ...[
              TextButton(
                onPressed: busy
                    ? null
                    : () => setState(() {
                        selected.clear();
                        if (!all) {
                          selected.addAll(items.map(readingRankItemKey));
                        }
                      }),
                child: Text(all ? '取消全选' : '全选'),
              ),
              TextButton(
                onPressed: busy || selected.isEmpty
                    ? null
                    : () => remove(
                        items
                            .where(
                              (item) =>
                                  selected.contains(readingRankItemKey(item)),
                            )
                            .toList(),
                      ),
                child: Text('删除(${selected.length})'),
              ),
            ],
            TextButton(
              onPressed: busy
                  ? null
                  : () => setState(() {
                      editing = !editing;
                      selected.clear();
                    }),
              child: Text(editing ? '完成' : '选择'),
            ),
          ],
        ),
        for (final (index, item) in items.indexed) _row(context, index, item),
      ],
    );
  }

  Widget _row(BuildContext context, int index, ReadingRankItem item) {
    final id = readingRankItemKey(item);
    return Row(
      children: [
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onLongPress: busy ? null : () => toggle(id),
            onTap: editing && !busy ? () => toggle(id) : null,
            child: IgnorePointer(
              ignoring: editing || busy,
              child: widget.rowBuilder(context, index + 1, item),
            ),
          ),
        ),
        if (editing)
          Checkbox(
            value: selected.contains(id),
            onChanged: busy ? null : (_) => toggle(id),
          )
        else
          IconButton(
            tooltip: '删除阅读记录',
            onPressed: busy ? null : () => remove([item]),
            icon: const Icon(Icons.delete_outline),
          ),
      ],
    );
  }
}
