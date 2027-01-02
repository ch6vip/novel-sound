part of 'mine_recent_activity.dart';

typedef _HistoryKey = ({String source, String kind, String contentId});

_HistoryKey _keyOf(Map<String, dynamic> entry) => (
  source: historySource(entry),
  kind: entry['kind']?.toString() ?? 'book',
  contentId: historyContentId(entry),
);

Future<bool> _removeRecords(
  BuildContext context,
  List<Map<String, dynamic>> records, {
  bool fromPreview = false,
}) async {
  if (records.isEmpty) return false;
  final label = records.length == 1
      ? '《${mineHistoryItem(records.single).title}》'
      : '所选 ${records.length} 条记录';
  final confirmed = await showSettingsConfirmDialog(
    context: context,
    title: records.length == 1 ? '删除这条历史记录？' : '删除所选记录？',
    message: '将删除$label的本地进度，保留书架、缓存和已记录的时长。',
    destructive: true,
    confirmLabel: '删除',
  );
  if (!confirmed || !context.mounted) return false;
  final messenger = ScaffoldMessenger.of(context);
  final accessible = MediaQuery.accessibleNavigationOf(context);
  // On the home shell both the notice and the 50 dp player sit above the
  // navigation dock. Leave room for the player and its bottom spacing.
  final abovePlayer =
      fromPreview && AudioPlaybackScope.homePlayer(context)?.value == true;
  final store = LibraryStore.instance;
  final guard = ReadingDataWriteGuard(store);
  try {
    final removed = await store.takeHistoryEntries(records.map(_keyOf));
    if (removed.isEmpty || !messenger.mounted) return true;
    messenger
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          margin: abovePlayer ? const EdgeInsets.fromLTRB(15, 5, 15, 88) : null,
          duration: Duration(seconds: accessible ? 10 : 5),
          persist: false,
          showCloseIcon: true,
          content: Text('已删除 ${removed.map(_keyOf).toSet().length} 条历史记录'),
          action: SnackBarAction(
            key: const Key('mine-history-undo'),
            label: '撤销',
            onPressed: () async {
              if (!guard.canWriteHistory) return;
              try {
                await store.restoreHistoryEntries(removed);
              } catch (_) {
                if (messenger.mounted) {
                  messenger.showSnackBar(
                    const SnackBar(content: Text('恢复记录失败，请重试')),
                  );
                }
              }
            },
          ),
        ),
      );
    return true;
  } catch (_) {
    if (messenger.mounted) {
      messenger.showSnackBar(const SnackBar(content: Text('删除失败，请重试')));
    }
    return false;
  }
}

class _AllRecent extends StatefulWidget {
  const _AllRecent({required this.initial});
  final _Filter initial;

  @override
  State<_AllRecent> createState() => _AllRecentState();
}

class _AllRecentState extends State<_AllRecent> {
  final _store = LibraryStore.instance;
  late final Listenable _changes;
  Timer? _refresh;
  bool _pageVisible = false;
  bool _storeDirty = true;
  late _Filter _filter = widget.initial;
  ReadingRankSort _sort = ReadingRankSort.recent;
  String _query = '';
  bool _editing = false;
  final _selected = <_HistoryKey>{};
  List<ReadingRankItem> _items = const [];
  List<ReadingRankItem> _visible = const [];

  @override
  void initState() {
    super.initState();
    _changes = Listenable.merge([
      _store.historyListenable,
      _store.readTimeListenable,
      _store.estimateMissingReadTimeListenable,
      DramaFeaturePreferences.visibility,
    ])..addListener(_reload);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Opaque reader routes disable tickers below them. Defer store reads until
    // this route is visible again, while retaining its filters and selection.
    _pageVisible = TickerMode.valuesOf(context).enabled;
    if (!_pageVisible) {
      _refresh?.cancel();
      _refresh = null;
    } else if (_storeDirty) {
      _refresh?.cancel();
      _refresh = null;
      _readSnapshots();
    }
  }

  @override
  void dispose() {
    _refresh?.cancel();
    _changes.removeListener(_reload);
    super.dispose();
  }

  // Hive emits one change per key in a bulk delete or undo.
  void _reload() {
    _storeDirty = true;
    if (!_pageVisible) return;
    _refresh ??= Timer(Duration.zero, () {
      _refresh = null;
      if (!mounted || !_pageVisible) return;
      setState(_readSnapshots);
    });
  }

  // Keep Hive reads out of search, sorting and individual checkbox changes.
  void _readSnapshots() {
    _storeDirty = false;
    _filter = _visibleFilter(_filter);
    _items = readingHistoryItems(
      history: _store.historySnapshot(),
      readTime: _store.readTimeSnapshot(),
      estimateMissingReadTime: _store.estimateMissingReadTime,
    );
    _project();
  }

  void _project() {
    _visible = filterAndSortReadingRank(
      _items.where((item) => _filter.accepts(item.entry)),
      query: _query,
      sort: _sort,
    );
    if (_selected.isNotEmpty) {
      _selected.retainAll(_visible.map((item) => _keyOf(item.entry)));
    }
  }

  void _toggleEditing() {
    FocusScope.of(context).unfocus();
    setState(() {
      _editing = !_editing;
      _selected.clear();
    });
  }

  Future<void> _deleteSelection({bool includeTime = false}) async {
    final records = _visible
        .map((item) => item.entry)
        .where((entry) => _selected.contains(_keyOf(entry)))
        .toList();
    if (records.isEmpty) return;
    if (includeTime) {
      if (!await confirmDeleteReadingRank(context, count: records.length) ||
          !mounted) {
        return;
      }
      try {
        await _store.removeReadingRankEntries(records);
        if (mounted && _editing) _toggleEditing();
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('删除阅读记录与时长失败，请重试')));
        }
      }
      return;
    }
    if (await _removeRecords(context, records) && mounted && _editing) {
      _toggleEditing();
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = _visible.isNotEmpty && _selected.length == _visible.length;
    return PopScope(
      canPop: !_editing,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _editing) _toggleEditing();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            _editing ? '已选 ${_selected.length} 条' : '阅读记录',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            TextButton(
              onPressed: _toggleEditing,
              child: Text(_editing ? '取消' : '管理'),
            ),
          ],
        ),
        bottomNavigationBar: !_editing
            ? null
            : SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      TextButton(
                        onPressed: _visible.isEmpty
                            ? null
                            : () => setState(() {
                                if (all) {
                                  _selected.clear();
                                } else {
                                  _selected.addAll(
                                    _visible.map((item) => _keyOf(item.entry)),
                                  );
                                }
                              }),
                        child: Text(all ? '取消全选' : '全选'),
                      ),
                      TextButton(
                        key: const Key('mine-history-delete-with-time'),
                        onPressed: _selected.isEmpty
                            ? null
                            : () => _deleteSelection(includeTime: true),
                        child: const Text('连同时长删除'),
                      ),
                      TextButton.icon(
                        key: const Key('mine-history-delete'),
                        onPressed: _selected.isEmpty ? null : _deleteSelection,
                        style: TextButton.styleFrom(
                          foregroundColor: Theme.of(context).colorScheme.error,
                        ),
                        icon: const Icon(Icons.delete_outline),
                        label: const Text('删除'),
                      ),
                    ],
                  ),
                ),
              ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: CustomScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _Filters(
                            selected: _filter,
                            onSelect: (value) => setState(() {
                              _filter = value;
                              _project();
                            }),
                          ),
                          ReadingRankControls(
                            query: _query,
                            sort: _sort,
                            resultCount: _visible.length,
                            onQueryChanged: (value) => setState(() {
                              _query = value;
                              _project();
                            }),
                            onSortChanged: (value) => setState(() {
                              _sort = value;
                              _project();
                            }),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_visible.isEmpty)
                    SliverToBoxAdapter(
                      child: _query.trim().isEmpty
                          ? const _NoRecords()
                          : const Center(
                              child: Text(
                                '没有匹配的阅读记录',
                                key: ValueKey('reading-rank-no-match'),
                              ),
                            ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      sliver: SliverList.builder(
                        itemCount: _visible.length,
                        itemBuilder: (_, i) {
                          final item = _visible[i];
                          final id = _keyOf(item.entry);
                          return _RecentRow(
                            key: ValueKey(id),
                            entry: item.entry,
                            duration: item.minutes <= 0
                                ? null
                                : '${item.estimated ? "约" : ""}${formatReadingDuration(item.minutes)}',
                            selected: _editing ? _selected.contains(id) : null,
                            onSelect: () => setState(() {
                              if (!_selected.remove(id)) _selected.add(id);
                            }),
                          );
                        },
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
