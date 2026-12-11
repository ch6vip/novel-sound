import 'package:material_ui/material_ui.dart';

import '../services/plugin_manager.dart';

/// 通用插件小说搜索页：由已启用的小说书源插件 `search` 接口提供真实上游搜索结果。
class PluginNovelSearchPage extends StatefulWidget {
  const PluginNovelSearchPage({super.key, required this.plugin});

  final InstalledPlugin plugin;

  @override
  State<PluginNovelSearchPage> createState() => _PluginNovelSearchPageState();
}

class _PluginNovelSearchPageState extends State<PluginNovelSearchPage> {
  final _controller = TextEditingController();
  List<PluginDiscoverItem> _results = const [];
  String? _error;
  bool _loading = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final q = _controller.text.trim();
    if (q.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await PluginManager.instance.search(widget.plugin, q);
      if (!mounted) return;
      setState(() {
        _results = items;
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
    return Scaffold(
      appBar: AppBar(title: Text('${widget.plugin.name} · 搜索')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _search(),
                    decoration: const InputDecoration(
                      hintText: '输入书名或作者关键词',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _loading ? null : _search,
                  child: const Text('搜索'),
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Center(child: Text('搜索失败：$_error'))
                : _results.isEmpty
                ? const Center(child: Text('输入关键词搜索小说'))
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: _results.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (ctx, i) {
                      final item = _results[i];
                      return Card(
                        child: ListTile(
                          title: Text(item.title),
                          subtitle: Text(
                            '${item.author} · ${item.category}\n${item.intro}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          isThreeLine: true,
                          onTap: () {
                            Navigator.of(ctx).push(
                              MaterialPageRoute<void>(
                                builder: (_) => PluginNovelDetailPage(
                                  plugin: widget.plugin,
                                  bookId: item.bookId,
                                  initialTitle: item.title,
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

/// 通用插件小说详情与目录页：由插件 `detail` 与 `chapters` 接口喂数据。
class PluginNovelDetailPage extends StatefulWidget {
  const PluginNovelDetailPage({
    super.key,
    required this.plugin,
    required this.bookId,
    this.initialTitle = '',
  });

  final InstalledPlugin plugin;
  final String bookId;
  final String initialTitle;

  @override
  State<PluginNovelDetailPage> createState() => _PluginNovelDetailPageState();
}

class _PluginNovelDetailPageState extends State<PluginNovelDetailPage> {
  PluginBookDetail? _detail;
  List<PluginChapterItem> _chapters = const [];
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await PluginManager.instance.detail(
        widget.plugin,
        widget.bookId,
      );
      final ch = await PluginManager.instance.chapters(
        widget.plugin,
        widget.bookId,
      );
      if (!mounted) return;
      setState(() {
        _detail = d;
        _chapters = ch;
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

  void _openChapter(int index) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PluginNovelReaderPage(
          plugin: widget.plugin,
          bookId: widget.bookId,
          bookTitle: _detail?.title ?? widget.initialTitle,
          chapters: _chapters,
          initialIndex: index,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_detail?.title ?? widget.initialTitle)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Text('加载详情失败：$_error'))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _detail!.title,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${_detail!.author} · ${_detail!.category} · ${_chapters.length} 章',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _detail!.intro,
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 12),
                      if (_chapters.isNotEmpty)
                        FilledButton(
                          onPressed: () => _openChapter(0),
                          child: const Text('开始阅读'),
                        ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    itemCount: _chapters.length,
                    itemBuilder: (ctx, i) {
                      final c = _chapters[i];
                      return ListTile(
                        dense: true,
                        title: Text(c.title),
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

/// 通用插件阅读器：由插件 `content` 接口提供段落正文，支持翻章与字号调节。
class PluginNovelReaderPage extends StatefulWidget {
  const PluginNovelReaderPage({
    super.key,
    required this.plugin,
    required this.bookId,
    required this.bookTitle,
    required this.chapters,
    required this.initialIndex,
  });

  final InstalledPlugin plugin;
  final String bookId;
  final String bookTitle;
  final List<PluginChapterItem> chapters;
  final int initialIndex;

  @override
  State<PluginNovelReaderPage> createState() => _PluginNovelReaderPageState();
}

class _PluginNovelReaderPageState extends State<PluginNovelReaderPage> {
  late int _index = widget.initialIndex;
  PluginChapterContent? _content;
  String? _error;
  bool _loading = true;
  double _fontSize = 18;

  @override
  void initState() {
    super.initState();
    _loadChapter();
  }

  Future<void> _loadChapter() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final ch = widget.chapters[_index];
      final res = await PluginManager.instance.content(
        widget.plugin,
        widget.bookId,
        ch.chapterId,
      );
      if (!mounted) return;
      setState(() {
        _content = res;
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
    final current = widget.chapters[_index];
    return Scaffold(
      appBar: AppBar(
        title: Text(current.title),
        actions: [
          IconButton(
            tooltip: '减小字号',
            icon: const Icon(Icons.text_decrease),
            onPressed: () =>
                setState(() => _fontSize = (_fontSize - 2).clamp(14, 28)),
          ),
          IconButton(
            tooltip: '增大字号',
            icon: const Icon(Icons.text_increase),
            onPressed: () =>
                setState(() => _fontSize = (_fontSize + 2).clamp(14, 28)),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Text('加载正文失败：$_error'))
          : ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              itemCount: (_content?.paragraphs.length ?? 0) + 1,
              itemBuilder: (ctx, i) {
                if (i == 0) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(
                      _content!.title.isNotEmpty
                          ? _content!.title
                          : current.title,
                      style: TextStyle(
                        fontSize: _fontSize + 4,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  );
                }
                return Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Text(
                    '　　${_content!.paragraphs[i - 1]}',
                    style: TextStyle(fontSize: _fontSize, height: 1.8),
                  ),
                );
              },
            ),
      bottomNavigationBar: BottomAppBar(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TextButton(
              onPressed: _index > 0
                  ? () {
                      setState(() => _index--);
                      _loadChapter();
                    }
                  : null,
              child: const Text('上一章'),
            ),
            Text('${_index + 1} / ${widget.chapters.length}'),
            TextButton(
              onPressed: _index + 1 < widget.chapters.length
                  ? () {
                      setState(() => _index++);
                      _loadChapter();
                    }
                  : null,
              child: const Text('下一章'),
            ),
          ],
        ),
      ),
    );
  }
}
