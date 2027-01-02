import 'package:material_ui/material_ui.dart';

import '../services/portrait_styles.dart';
import '../widgets/ai_reading/ai_ui.dart';
import 'read_aloud_surface.dart';

Future<void> showPortraitStyleManager(BuildContext context) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const _PortraitStyleManager(),
  );
}

class _PortraitStyleManager extends StatefulWidget {
  const _PortraitStyleManager();
  @override
  State<_PortraitStyleManager> createState() => _PortraitStyleManagerState();
}

class _PortraitStyleManagerState extends State<_PortraitStyleManager> {
  final store = PortraitStyleStore.instance;
  bool busy = true;
  String? error;
  @override
  void initState() {
    super.initState();
    _run(store.load);
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } on FormatException catch (e) {
      if (mounted) setState(() => error = e.message);
    } catch (_) {
      if (mounted) setState(() => error = '画风未能读取或保存，请检查本机存储。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _edit([String? id]) async {
    final value = store.all[id];
    final template = portraitTemplates.containsKey(id);
    final label = TextEditingController(text: value?.label);
    final prompt = TextEditingController(text: value?.prompt);
    String? warning;
    final next = await showDialog<ReaderAiSceneStyle>(
      context: context,
      builder: (dialog) => AiDialogHost(
        onDispose: () {
          label.dispose();
          prompt.dispose();
        },
        builder: (context, update) => ReadAloudDialog(
          title: Text(
            template
                ? '从内置画风创建副本'
                : id == null
                ? '新建画风'
                : '编辑画风',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('portrait-style-label'),
                controller: label,
                maxLength: 64,
                decoration: const InputDecoration(labelText: '画风名称'),
              ),
              TextField(
                key: const ValueKey('portrait-style-prompt'),
                controller: prompt,
                minLines: 3,
                maxLines: 7,
                maxLength: 4000,
                decoration: const InputDecoration(labelText: '绘画提示词'),
              ),
              if (warning != null)
                Text(
                  warning!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                if (label.text.trim().isEmpty || prompt.text.trim().isEmpty) {
                  update(() => warning = '请填写名称和提示词');
                  return;
                }
                Navigator.pop(
                  dialog,
                  ReaderAiSceneStyle(label.text.trim(), prompt.text.trim()),
                );
              },
              child: Text(template ? '保存副本' : '保存'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || next == null) return;
    await _run(
      () => store.save(
        id: template ? null : id,
        label: next.label,
        prompt: next.prompt,
      ),
    );
  }

  Future<void> _delete(String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => ReadAloudDialog(
        title: const Text('删除画风？'),
        content: Text('删除“${store.all[id]!.label}”后，已保存的立绘和生成记录会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true) await _run(() => store.delete({id}));
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final all = store.all;
    final enabled = store.enabled;
    final ids = all.keys.toList();
    final compact = MediaQuery.sizeOf(context).height < 400;
    return FractionallySizedBox(
      heightFactor: compact ? 1 : .88,
      child: ReadAloudSurface(
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: '关闭画风管理',
                      icon: const Icon(Icons.close),
                      onPressed: busy ? null : () => Navigator.pop(context),
                    ),
                    Expanded(
                      child: Text(
                        '立绘画风',
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    IconButton(
                      tooltip: '新建画风',
                      icon: const Icon(Icons.add),
                      onPressed: busy ? null : () => _edit(),
                    ),
                  ],
                ),
              ),
              if (busy) const LinearProgressIndicator(),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(
                    error!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: colors.error),
                  ),
                ),
              Expanded(
                child: ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  header: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
                    child: Text(
                      '拖动左侧手柄排序。启用的画风可供所有书籍使用，每本书单独记住最近一次生成所用的画风。',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  padding: const EdgeInsets.only(bottom: 24),
                  onReorderItem: (from, to) {
                    if (busy || from == to) return;
                    final order = ids.toList();
                    order.insert(to, order.removeAt(from));
                    _run(() => store.reorder(order));
                  },
                  itemCount: ids.length,
                  itemBuilder: (context, i) {
                    final id = ids[i];
                    final style = all[id]!;
                    final builtin = portraitTemplates.containsKey(id);
                    return Material(
                      key: ValueKey('portrait-style-$id'),
                      type: MaterialType.transparency,
                      child: Row(
                        children: [
                          ReorderableDragStartListener(
                            index: i,
                            enabled: !busy,
                            child: const SizedBox(
                              width: 38,
                              height: 56,
                              child: Icon(Icons.drag_indicator, size: 21),
                            ),
                          ),
                          Expanded(
                            child: InkWell(
                              onTap: busy ? null : () => _edit(id),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 12,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      style.label,
                                      style: Theme.of(
                                        context,
                                      ).textTheme.titleSmall,
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      style.prompt,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(
                                        context,
                                      ).textTheme.bodySmall,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          Semantics(
                            label: '启用${style.label}',
                            child: Switch(
                              value: enabled.containsKey(id),
                              onChanged: busy
                                  ? null
                                  : (v) =>
                                        _run(() => store.setEnabled({id}, v)),
                            ),
                          ),
                          PopupMenuButton<String>(
                            enabled: !busy,
                            tooltip: '管理${style.label}',
                            onSelected: (action) =>
                                action == 'delete' ? _delete(id) : _edit(id),
                            itemBuilder: (_) => [
                              PopupMenuItem(
                                value: 'edit',
                                child: Text(builtin ? '创建副本' : '编辑'),
                              ),
                              if (!builtin)
                                const PopupMenuItem(
                                  value: 'delete',
                                  child: Text('删除'),
                                ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
