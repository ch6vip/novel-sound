import 'package:material_ui/material_ui.dart';

import '../../models/reading_stats.dart';

/// Search and sort the full reading history.
class ReadingRankControls extends StatefulWidget {
  const ReadingRankControls({
    super.key,
    required this.query,
    required this.sort,
    required this.resultCount,
    required this.onQueryChanged,
    required this.onSortChanged,
    this.padding = const EdgeInsets.symmetric(vertical: 12),
  });

  final String query;
  final ReadingRankSort sort;
  final int resultCount;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<ReadingRankSort> onSortChanged;
  final EdgeInsetsGeometry padding;

  @override
  State<ReadingRankControls> createState() => _ReadingRankControlsState();
}

class _ReadingRankControlsState extends State<ReadingRankControls> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.query);
  }

  @override
  void didUpdateWidget(ReadingRankControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query && _controller.text != widget.query) {
      _controller.value = TextEditingValue(
        text: widget.query,
        selection: TextSelection.collapsed(offset: widget.query.length),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: widget.padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('reading-rank-search'),
            controller: _controller,
            textInputAction: TextInputAction.search,
            onChanged: widget.onQueryChanged,
            decoration: InputDecoration(
              hintText: '搜索书名、作者或来源',
              prefixIcon: const Icon(Icons.search, size: 19),
              suffixIcon: widget.query.isEmpty
                  ? null
                  : IconButton(
                      key: const ValueKey('reading-rank-search-clear'),
                      tooltip: '清除搜索',
                      onPressed: () {
                        _controller.clear();
                        widget.onQueryChanged('');
                      },
                      icon: const Icon(Icons.close, size: 18),
                    ),
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 2,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '排序',
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 4),
                  DropdownButtonHideUnderline(
                    child: DropdownButton<ReadingRankSort>(
                      key: const ValueKey('reading-rank-sort'),
                      value: widget.sort,
                      itemHeight: null,
                      borderRadius: BorderRadius.circular(10),
                      items: [
                        for (final option in ReadingRankSort.values)
                          DropdownMenuItem(
                            key: ValueKey(
                              'reading-rank-sort-option-${option.value}',
                            ),
                            value: option,
                            child: Text(option.label),
                          ),
                      ],
                      onChanged: (value) {
                        if (value != null) widget.onSortChanged(value);
                      },
                    ),
                  ),
                ],
              ),
              Text(
                widget.query.isEmpty
                    ? '共 ${widget.resultCount} 条'
                    : '匹配 ${widget.resultCount} 条',
                style: TextStyle(
                  fontSize: 12,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
