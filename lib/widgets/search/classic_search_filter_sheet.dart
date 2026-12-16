import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/search_filters.dart';
import '../home/home_chip.dart';
import '../home/home_design.dart';
import '../home/home_sheet.dart';

const classicSearchScoreLabels = <int, String>{
  0: '评分不限',
  8: '8 分及以上',
  9: '9 分及以上',
};

const classicSearchStatusLabels = <int, String>{
  -1: '状态不限',
  0: '已完结',
  1: '连载中',
  4: '已停更',
};

const classicSearchWordCountLabels = <int, String>{
  0: '字数不限',
  1: '30 万字以下',
  2: '30–100 万字',
  3: '100–300 万字',
  4: '300 万字以上',
};

class ClassicSearchFilterSelection {
  const ClassicSearchFilterSelection({
    required this.minimumScore,
    required this.filters,
  });

  final double minimumScore;
  final SearchFilters filters;
}

Future<ClassicSearchFilterSelection?> showClassicSearchFilterSheet(
  BuildContext context, {
  required double minimumScore,
  required SearchFilters filters,
}) => showHomeSheet<ClassicSearchFilterSelection>(
  context: context,
  title: '筛选',
  scrollKey: const Key('search-filter-sheet'),
  children: [
    ClassicSearchFilterSheet(minimumScore: minimumScore, filters: filters),
  ],
);

class ClassicSearchFilterSheet extends StatefulWidget {
  const ClassicSearchFilterSheet({
    super.key,
    required this.minimumScore,
    required this.filters,
  });

  final double minimumScore;
  final SearchFilters filters;

  @override
  State<ClassicSearchFilterSheet> createState() =>
      _ClassicSearchFilterSheetState();
}

class _ClassicSearchFilterSheetState extends State<ClassicSearchFilterSheet> {
  late double _minimumScore = widget.minimumScore;
  late int _status = widget.filters.status;
  late int _wordCount = widget.filters.wordCount;
  late String? _tag = widget.filters.tag;

  int get _activeCount =>
      (_minimumScore > 0 ? 1 : 0) +
      (_status >= 0 ? 1 : 0) +
      (_wordCount > 0 ? 1 : 0) +
      (_tag != null && _tag!.isNotEmpty ? 1 : 0);

  void _reset() {
    setState(() {
      _minimumScore = 0;
      _status = -1;
      _wordCount = 0;
      _tag = null;
    });
  }

  void _removeTag() {
    setState(() => _tag = null);
  }

  void _apply() {
    Navigator.of(context).pop(
      ClassicSearchFilterSelection(
        minimumScore: _minimumScore,
        filters: SearchFilters(
          status: _status,
          wordCount: _wordCount,
          tag: _tag,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _sectionHeader(palette, '评分'),
        const SizedBox(height: 8),
        _choices(
          values: classicSearchScoreLabels,
          current: _minimumScore.toInt(),
          keyPrefix: 'search-filter-score',
          onSelected: (value) =>
              setState(() => _minimumScore = value.toDouble()),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            '仅筛选已加载结果，未评分作品不计入；可继续加载更多。',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.35,
              color: palette.muted,
            ),
          ),
        ),
        if (_tag != null && _tag!.isNotEmpty) ...[
          const SizedBox(height: 20),
          _sectionHeader(palette, '分类词'),
          const SizedBox(height: 8),
          Align(alignment: Alignment.centerLeft, child: _tagChip(palette)),
        ],
        const SizedBox(height: 20),
        _sectionHeader(palette, '状态'),
        const SizedBox(height: 8),
        _choices(
          values: classicSearchStatusLabels,
          current: _status,
          keyPrefix: 'search-filter-status',
          onSelected: (value) => setState(() => _status = value),
        ),
        const SizedBox(height: 20),
        _sectionHeader(palette, '字数'),
        const SizedBox(height: 8),
        _choices(
          values: classicSearchWordCountLabels,
          current: _wordCount,
          keyPrefix: 'search-filter-word-count',
          onSelected: (value) => setState(() => _wordCount = value),
        ),
        const SizedBox(height: 24),
        Row(
          children: [
            OutlinedButton(
              key: const Key('search-filter-reset'),
              onPressed: _reset,
              style: OutlinedButton.styleFrom(
                foregroundColor: palette.ink,
                side: BorderSide(color: palette.line),
                minimumSize: const Size(0, 44),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text('重置'),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                key: const Key('search-filter-apply'),
                onPressed: _apply,
                style: FilledButton.styleFrom(
                  backgroundColor: palette.ink,
                  foregroundColor: palette.canvas,
                  minimumSize: const Size(0, 44),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(_activeCount == 0 ? '应用筛选' : '应用筛选（$_activeCount）'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _sectionHeader(HomePalette palette, String title) => Text(
    title,
    style: TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: palette.ink,
    ),
  );

  Widget _tagChip(HomePalette palette) {
    final side = palette.eink
        ? const BorderSide(color: Colors.black)
        : BorderSide.none;
    return Semantics(
      button: true,
      label: '移除分类词：$_tag',
      onTap: _removeTag,
      excludeSemantics: true,
      child: TextButton(
        key: const Key('search-filter-tag'),
        onPressed: _removeTag,
        style: TextButton.styleFrom(
          minimumSize: const Size(HomeChip.minTapTarget, HomeChip.height),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          tapTargetSize: MaterialTapTargetSize.padded,
          visualDensity: VisualDensity.standard,
          backgroundColor: palette.soft,
          foregroundColor: palette.ink,
          shape: const StadiumBorder(),
          textStyle: const TextStyle(
            fontSize: 13,
            height: 1.2,
            fontWeight: FontWeight.w600,
          ),
        ).copyWith(side: WidgetStatePropertyAll(side)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('分类：$_tag', maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(width: 6),
            Icon(LucideIcons.x, size: 13, color: palette.muted),
          ],
        ),
      ),
    );
  }

  Widget _choices({
    required Map<int, String> values,
    required int current,
    required String keyPrefix,
    required ValueChanged<int> onSelected,
  }) => Wrap(
    spacing: 8,
    runSpacing: 4,
    children: [
      for (final entry in values.entries)
        HomeChip(
          key: ValueKey('$keyPrefix-${entry.key}'),
          label: entry.value,
          selected: entry.key == current,
          onTap: () => onSelected(entry.key),
        ),
    ],
  );
}
