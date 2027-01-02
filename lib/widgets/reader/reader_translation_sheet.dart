import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/ai_reading/ai_client.dart';
import '../../services/reader_ai_features.dart';
import '../ai_reading/ai_ui.dart' show showAiBudgetDialog;

typedef ReaderTranslationCallback =
    Future<String> Function(
      ReaderTranslationMode mode,
      ReaderAiRequestCancellation cancellation,
      bool confirmedOverBudget,
    );

/// Returns a translation only when the reader explicitly saves it as a note.
Future<String?> showReaderTranslationSheet(
  BuildContext context, {
  required String selectedText,
  required ReaderTranslationCallback translate,
  required String? aiProvider,
  ProcessTextService? processTextService,
}) => showModalBottomSheet<String>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (context) => _ReaderTranslationSheet(
    selectedText: selectedText,
    translate: translate,
    aiProvider: aiProvider,
    processTextService: processTextService,
  ),
);

class _ReaderTranslationSheet extends StatefulWidget {
  const _ReaderTranslationSheet({
    required this.selectedText,
    required this.translate,
    required this.aiProvider,
    this.processTextService,
  });

  final String selectedText;
  final ReaderTranslationCallback translate;
  final String? aiProvider;
  final ProcessTextService? processTextService;

  @override
  State<_ReaderTranslationSheet> createState() =>
      _ReaderTranslationSheetState();
}

class _ReaderTranslationSheetState extends State<_ReaderTranslationSheet> {
  static const _modes = <ReaderTranslationMode, String>{
    ReaderTranslationMode.chinese: '简体中文',
    ReaderTranslationMode.plainChinese: '文言转白话',
    ReaderTranslationMode.english: '英文',
    ReaderTranslationMode.japanese: '日文',
    ReaderTranslationMode.explain: '词语释义',
  };

  ReaderTranslationMode _mode = ReaderTranslationMode.chinese;
  ReaderAiRequestCancellation? _cancellation;
  String? _result;
  String? _error;
  String? _message;
  bool _busy = false;
  bool _systemBusy = false;

  bool get _hasAi => widget.aiProvider?.trim().isNotEmpty == true;
  bool get _supportsSystem =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  void dispose() {
    _cancellation?.cancel();
    super.dispose();
  }

  void _selectMode(ReaderTranslationMode mode) {
    if (_mode == mode) return;
    _cancellation?.cancel();
    _cancellation = null;
    setState(() {
      _mode = mode;
      _busy = false;
      _result = null;
      _error = null;
      _message = null;
    });
  }

  void _cancel() {
    _cancellation?.cancel();
    _cancellation = null;
    setState(() {
      _busy = false;
      _message = '已取消翻译';
    });
  }

  Future<void> _translate() async {
    if (!_hasAi || _busy || _systemBusy) return;
    _cancellation?.cancel();
    final cancellation = _cancellation = ReaderAiRequestCancellation();
    final mode = _mode;
    setState(() {
      _busy = true;
      _result = null;
      _error = null;
      _message = null;
    });
    try {
      String result;
      try {
        result = await widget.translate(mode, cancellation, false);
      } on AiNetworkException catch (error) {
        if (error.code != 'BUDGET_CONFIRM') rethrow;
        if (!mounted ||
            cancellation.isCancelled ||
            ModalRoute.of(context)?.isCurrent != true) {
          return;
        }
        final confirmed = await showAiBudgetDialog(context, error.message);
        if (!confirmed ||
            !mounted ||
            cancellation.isCancelled ||
            ModalRoute.of(context)?.isCurrent != true) {
          return;
        }
        result = await widget.translate(mode, cancellation, true);
      }
      if (!mounted ||
          cancellation.isCancelled ||
          !identical(_cancellation, cancellation)) {
        return;
      }
      setState(() {
        if (result.trim().isEmpty) {
          _error = '没有收到翻译结果，请重试';
        } else {
          _result = result.trim();
        }
      });
    } on AiNetworkException catch (error) {
      if (mounted &&
          !cancellation.isCancelled &&
          identical(_cancellation, cancellation)) {
        setState(() => _error = error.message);
      }
    } catch (_) {
      if (mounted &&
          !cancellation.isCancelled &&
          identical(_cancellation, cancellation)) {
        setState(() => _error = '翻译失败，请检查 AI 设置或稍后重试');
      }
    } finally {
      if (mounted && identical(_cancellation, cancellation)) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _copy() async {
    final result = _result;
    if (result == null) return;
    try {
      await Clipboard.setData(ClipboardData(text: result));
      if (mounted) setState(() => _message = '译文已复制');
    } catch (_) {
      if (mounted) setState(() => _error = '复制失败，请重试');
    }
  }

  Future<void> _openSystem() async {
    if (!_supportsSystem || _systemBusy || _busy) return;
    setState(() {
      _systemBusy = true;
      _error = null;
      _message = null;
    });
    try {
      final service = widget.processTextService ?? DefaultProcessTextService();
      final actions = await service.queryTextActions();
      if (!mounted) return;
      if (actions.isEmpty) {
        setState(() => _message = '未找到可用的系统文本工具，请先安装翻译或词典应用');
        return;
      }
      final action = await showDialog<ProcessTextAction>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('选择系统文本工具'),
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 0, 24, 12),
              child: Text('选中的文字会交给你选择的应用处理，阅读正文保持原样。'),
            ),
            for (final action in actions)
              SimpleDialogOption(
                key: ValueKey('reader-translation-system-${action.id}'),
                onPressed: () => Navigator.of(context).pop(action),
                child: Text(action.label),
              ),
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
          ],
        ),
      );
      if (action == null || !mounted) return;
      // The returned text is deliberately ignored. Translation never edits
      // the source text or silently changes reading position.
      await service.processTextAction(action.id, widget.selectedText, true);
    } catch (_) {
      if (mounted) {
        setState(() => _error = '无法打开系统文本工具，请确认应用仍可用后重试');
      }
    } finally {
      if (mounted) setState(() => _systemBusy = false);
    }
  }

  Widget _notice(String text, {bool error = false}) => Semantics(
    liveRegion: true,
    child: Text(
      text,
      key: ValueKey(
        error ? 'reader-translation-error' : 'reader-translation-status',
      ),
      style: error
          ? TextStyle(color: Theme.of(context).colorScheme.error)
          : Theme.of(context).textTheme.bodySmall,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope<String>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _cancellation?.cancel();
      },
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .88,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 8, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text('翻译', style: theme.textTheme.titleLarge),
                    ),
                    IconButton(
                      key: const ValueKey('reader-translation-close'),
                      tooltip: '关闭翻译',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  key: const ValueKey('reader-translation-scroll'),
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('原文', style: theme.textTheme.titleSmall),
                      const SizedBox(height: 8),
                      SelectableText(widget.selectedText),
                      const SizedBox(height: 20),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final entry in _modes.entries)
                            ChoiceChip(
                              key: ValueKey(
                                'reader-translation-mode-${entry.key.name}',
                              ),
                              label: Text(entry.value),
                              selected: _mode == entry.key,
                              onSelected: _systemBusy
                                  ? null
                                  : (_) => _selectMode(entry.key),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        _hasAi
                            ? '点击 AI 翻译后，仅将选中的文字发送给${widget.aiProvider}。'
                            : '使用 AI 翻译前，请在 AI 设置中配置提供商与模型，并完成发送文字的授权。',
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            key: const ValueKey('reader-translation-ai'),
                            onPressed: _hasAi && !_busy && !_systemBusy
                                ? _translate
                                : null,
                            icon: const Icon(Icons.translate),
                            label: Text(_error == null ? 'AI 翻译' : '重试 AI 翻译'),
                          ),
                          if (_busy)
                            OutlinedButton(
                              key: const ValueKey('reader-translation-cancel'),
                              onPressed: _cancel,
                              child: const Text('取消翻译'),
                            ),
                          if (_supportsSystem)
                            OutlinedButton.icon(
                              key: const ValueKey('reader-translation-system'),
                              onPressed: _busy || _systemBusy
                                  ? null
                                  : _openSystem,
                              icon: const Icon(Icons.open_in_new),
                              label: const Text('系统翻译 / 词典'),
                            ),
                        ],
                      ),
                      if (_busy || _systemBusy) ...[
                        const SizedBox(height: 16),
                        _notice(_busy ? '正在翻译…' : '正在打开系统工具…'),
                      ],
                      if (_error case final error?) ...[
                        const SizedBox(height: 16),
                        _notice(error, error: true),
                      ],
                      if (_message case final message?) ...[
                        const SizedBox(height: 12),
                        _notice(message),
                      ],
                      if (_result case final result?) ...[
                        const Divider(height: 32),
                        Text('译文', style: theme.textTheme.titleSmall),
                        const SizedBox(height: 8),
                        SelectableText(
                          result,
                          key: const ValueKey('reader-translation-result'),
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            TextButton.icon(
                              key: const ValueKey('reader-translation-copy'),
                              onPressed: _copy,
                              icon: const Icon(Icons.copy),
                              label: const Text('复制译文'),
                            ),
                            FilledButton.tonalIcon(
                              key: const ValueKey('reader-translation-save'),
                              onPressed: () =>
                                  Navigator.of(context).pop(result),
                              icon: const Icon(Icons.note_add_outlined),
                              label: const Text('存为笔记'),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
