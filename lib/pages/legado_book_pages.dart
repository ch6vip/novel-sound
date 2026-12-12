import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/legado_book_source.dart';
import '../services/legado_book_service.dart';
import '../services/legado_reader_bridge.dart';
import '../services/legado_source_store.dart';
import '../widgets/book_source_switcher.dart';
import 'legado_source_manager_page.dart';

/// Home body displayed when a Legado JSON book source is selected as the active
/// first-class book source. Shows explore channels (`exploreUrl`), quick search,
/// and explicit degradation when explore is unsupported or the source fails.
class LegadoSourceHomeBody extends StatefulWidget {
  const LegadoSourceHomeBody({super.key, required this.source});

  final LegadoBookSource source;

  @override
  State<LegadoSourceHomeBody> createState() => _LegadoSourceHomeBodyState();
}

class _LegadoSourceHomeBodyState extends State<LegadoSourceHomeBody> {
  List<LegadoExploreChannel> _channels = const [];
  int _selectedChannel = 0;
  List<LegadoBookItem> _books = const [];
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _initExplore();
  }

  @override
  void didUpdateWidget(covariant LegadoSourceHomeBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source.bookSourceUrl != widget.source.bookSourceUrl) {
      _channels = const [];
      _selectedChannel = 0;
      _books = const [];
      _error = null;
      _initExplore();
    }
  }

  Future<void> _initExplore() async {
    if (!widget.source.supportsExplore) {
      setState(() {
        _channels = const [];
        _books = const [];
        _loading = false;
        _error = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final ch = await LegadoBookService.instance.parseExploreChannels(
        widget.source,
      );
      if (!mounted) return;
      _channels = ch;
      if (ch.isEmpty) {
        setState(() => _loading = false);
        return;
      }
      await _loadChannel(0);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _loadChannel(int index) async {
    if (index < 0 || index >= _channels.length) return;
    setState(() {
      _selectedChannel = index;
      _loading = true;
      _error = null;
    });
    try {
      final list = await LegadoBookService.instance.explore(
        widget.source,
        _channels[index].url,
      );
      if (!mounted) return;
      setState(() {
        _books = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final src = widget.source;
    final check = LegadoSourceStore.instance.checkResultOf(src.bookSourceUrl);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: cs.secondaryContainer.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.code, size: 18, color: cs.secondary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Legado 书源：${src.bookSourceName}'
                        '${src.bookSourceGroup.isEmpty ? '' : ' · ${src.bookSourceGroup}'}',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    TextButton(
                      onPressed: () => showBookSourceSwitcherSheet(context),
                      child: const Text('切换'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    ActionChip(
                      avatar: const Icon(Icons.search, size: 16),
                      label: Text(src.supportsSearch ? '搜索本书源' : '搜索(未支持)'),
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                LegadoSearchPage(initialSource: src),
                          ),
                        );
                      },
                    ),
                    ActionChip(
                      avatar: const Icon(Icons.manage_search, size: 16),
                      label: const Text('聚合搜索'),
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => const LegadoSearchPage(),
                          ),
                        );
                      },
                    ),
                    ActionChip(
                      avatar: const Icon(Icons.tune, size: 16),
                      label: const Text('书源管理'),
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => const LegadoSourceManagerPage(),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (check != null && !check.ok)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.1),
                border: Border.all(color: Colors.red.withValues(alpha: 0.4)),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  const Icon(Icons.warning_amber, color: Colors.red, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '该书源最近校验失效（${check.stage}）：${check.message}',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.red.shade800,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (_channels.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: _channels.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (_, i) => ChoiceChip(
                label: Text(_channels[i].title),
                selected: _selectedChannel == i,
                onSelected: (_) => _loadChannel(i),
              ),
            ),
          ),
        Expanded(child: _buildBody(context, src)),
      ],
    );
  }

  Widget _buildBody(BuildContext context, LegadoBookSource src) {
    final cs = Theme.of(context).colorScheme;
    if (!src.supportsExplore ||
        (_channels.isEmpty && !_loading && _error == null)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 110),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.explore_off_outlined,
                size: 46,
                color: cs.onSurfaceVariant,
              ),
              const SizedBox(height: 10),
              Text(
                '当前 Legado 书源未配置「发现」频道',
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                '「${src.bookSourceName}」仅声明了${src.supportsSearch ? '搜索/目录/正文' : '部分'}规则，已明确降级。可直接使用关键词搜索或切换其他书源。',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (src.supportsSearch)
                    FilledButton.icon(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                LegadoSearchPage(initialSource: src),
                          ),
                        );
                      },
                      icon: const Icon(Icons.search),
                      label: const Text('搜索本书源'),
                    ),
                  OutlinedButton.icon(
                    onPressed: () =>
                        LegadoSourceStore.instance.setActiveSource(null),
                    icon: const Icon(Icons.restore),
                    label: const Text('切回默认书源'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    if (_loading && _books.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _books.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 110),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off, size: 44, color: Colors.red.shade400),
              const SizedBox(height: 10),
              Text(
                '书源「${src.bookSourceName}」加载失败（已降级）',
                style: Theme.of(context).textTheme.titleSmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                _error!,
                style: Theme.of(context).textTheme.bodySmall,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                children: [
                  FilledButton.tonal(
                    onPressed: () => _loadChannel(_selectedChannel),
                    child: const Text('重试'),
                  ),
                  OutlinedButton(
                    onPressed: () =>
                        LegadoSourceStore.instance.setActiveSource(null),
                    child: const Text('切回默认书源'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => _loadChannel(_selectedChannel),
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
        itemCount: _books.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (ctx, i) {
          final b = _books[i];
          return Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              title: Text(b.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                [
                  if (b.author.isNotEmpty) b.author,
                  if (b.kind.isNotEmpty) b.kind,
                  if (b.lastChapter.isNotEmpty) b.lastChapter,
                ].join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.push(
                  ctx,
                  MaterialPageRoute<void>(
                    builder: (_) => LegadoBookDetailPage(source: src, book: b),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

/// Search page for a specific Legado book source or aggregated search across
/// all enabled Legado sources, displaying explicit degradation notices for any
/// failing/invalid sources.
class LegadoSearchPage extends StatefulWidget {
  const LegadoSearchPage({super.key, this.initialSource});

  final LegadoBookSource? initialSource;

  @override
  State<LegadoSearchPage> createState() => _LegadoSearchPageState();
}

class _LegadoSearchPageState extends State<LegadoSearchPage> {
  final _ctrl = TextEditingController();
  final List<({LegadoBookSource source, LegadoBookItem book})> _results = [];
  final List<String> _degradedSources = [];
  bool _searching = false;
  bool _hasSearched = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _doSearch() async {
    final kw = _ctrl.text.trim();
    if (kw.isEmpty) return;

    final targets = widget.initialSource != null
        ? [widget.initialSource!]
        : LegadoSourceStore.instance.enabledSources
              .where((s) => s.supportsSearch)
              .toList(growable: false);

    setState(() {
      _searching = true;
      _hasSearched = true;
      _results.clear();
      _degradedSources.clear();
    });

    for (final src in targets) {
      if (!src.supportsSearch) {
        _degradedSources.add('${src.bookSourceName}：未配置搜索规则');
        continue;
      }
      try {
        final items = await LegadoBookService.instance
            .search(src, kw)
            .timeout(const Duration(seconds: 15));
        if (!mounted) return;
        setState(() {
          for (final b in items) {
            _results.add((source: src, book: b));
          }
        });
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _degradedSources.add('${src.bookSourceName}：$e');
        });
      }
    }

    if (mounted) {
      setState(() => _searching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.initialSource != null
        ? '${widget.initialSource!.bookSourceName} · 搜索'
        : 'Legado 聚合搜索';

    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _ctrl,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _doSearch(),
                    decoration: InputDecoration(
                      hintText: '输入书名或作者（如：凡人、修仙）',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _searching ? null : _doSearch,
                  child: const Text('搜索'),
                ),
              ],
            ),
          ),
          if (_searching) const LinearProgressIndicator(),
          if (_degradedSources.isNotEmpty)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.amber.shade700),
              ),
              child: Text(
                '部分书源失效或不可达（已跳过降级）：\n${_degradedSources.join('\n')}',
                style: const TextStyle(fontSize: 12),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          Expanded(
            child: _results.isEmpty
                ? Center(
                    child: Text(
                      !_hasSearched
                          ? '输入关键词开始搜索 Legado 书源'
                          : (_searching ? '正在解析书源搜索结果...' : '未搜索到匹配书籍'),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(12),
                    itemCount: _results.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (ctx, i) {
                      final entry = _results[i];
                      final b = entry.book;
                      return Card(
                        margin: EdgeInsets.zero,
                        child: ListTile(
                          title: Text(
                            b.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            [
                              entry.source.bookSourceName,
                              if (b.author.isNotEmpty) b.author,
                              if (b.kind.isNotEmpty) b.kind,
                              if (b.lastChapter.isNotEmpty) b.lastChapter,
                            ].join(' · '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () {
                            Navigator.push(
                              ctx,
                              MaterialPageRoute<void>(
                                builder: (_) => LegadoBookDetailPage(
                                  source: entry.source,
                                  book: b,
                                ),
                              ),
                            );
                          },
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

/// Book detail & paginated TOC page for a Legado book, wired directly into
/// main `ReaderPage`, `ShelfStore`, `LibraryStore` history, and chapter cache.
class LegadoBookDetailPage extends StatefulWidget {
  const LegadoBookDetailPage({
    super.key,
    required this.source,
    required this.book,
  });

  final LegadoBookSource source;
  final LegadoBookItem book;

  @override
  State<LegadoBookDetailPage> createState() => _LegadoBookDetailPageState();
}

class _LegadoBookDetailPageState extends State<LegadoBookDetailPage> {
  late LegadoBookItem _book;
  List<LegadoChapterItem> _chapters = const [];
  bool _loading = true;
  bool _inShelf = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _book = widget.book;
    _inShelf = LegadoReaderBridge.isInShelf(widget.source, _book);
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final info = await LegadoBookService.instance.bookInfo(
        widget.source,
        _book,
      );
      final ch = await LegadoBookService.instance.toc(widget.source, info);
      await LegadoReaderBridge.rememberBook(widget.source, info);
      if (!mounted) return;
      setState(() {
        _book = info;
        _chapters = ch;
        _inShelf = LegadoReaderBridge.isInShelf(widget.source, info);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _toggleShelf() async {
    final added = await LegadoReaderBridge.toggleShelf(widget.source, _book);
    if (!mounted) return;
    setState(() => _inShelf = added);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(added ? '已加入书架（支持离线重开）' : '已移出书架')));
  }

  Future<void> _openChapter(int index) async {
    await LegadoReaderBridge.openInMainReader(
      context,
      source: widget.source,
      book: _book,
      chapters: _chapters,
      startIndex: index,
    );
    if (mounted) {
      setState(() {
        _inShelf = LegadoReaderBridge.isInShelf(widget.source, _book);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_book.name)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null && _chapters.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('加载详情与目录失败：$_error', textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: _load,
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _book.name,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        [
                          '书源：${widget.source.bookSourceName}',
                          if (_book.author.isNotEmpty) '作者：${_book.author}',
                          if (_book.kind.isNotEmpty) _book.kind,
                          '共 ${_chapters.length} 章',
                        ].join(' · '),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      if (_book.intro.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          _book.intro,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 10,
                        children: [
                          if (_chapters.isNotEmpty)
                            FilledButton.icon(
                              onPressed: () => _openChapter(0),
                              icon: const Icon(Icons.menu_book),
                              label: const Text('开始阅读'),
                            ),
                          OutlinedButton.icon(
                            onPressed: _toggleShelf,
                            icon: Icon(
                              _inShelf ? Icons.bookmark : Icons.bookmark_border,
                            ),
                            label: Text(_inShelf ? '已在书架' : '加入书架'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    itemCount: _chapters.length,
                    itemBuilder: (_, i) {
                      final ch = _chapters[i];
                      return ListTile(
                        dense: true,
                        title: Text(
                          ch.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => _openChapter(i),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}
