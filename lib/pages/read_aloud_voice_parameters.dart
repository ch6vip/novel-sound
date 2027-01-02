import 'package:material_ui/material_ui.dart';

import '../widgets/home/home_design.dart';
import 'audio_read_aloud_background.dart';
import 'read_aloud_voice_selection.dart';

/// A null result dismisses editing. A result with null parameters restores
/// this voice's parameter defaults without selecting it for narration.
Future<({ReadAloudVoiceParameters? parameters})?> showReadAloudVoiceParameters(
  BuildContext context, {
  required String title,
  required ReadAloudVoiceParameters initial,
  required bool supportsPitch,
  bool supportsGain = false,
  required bool liquid,
  required Future<void> Function(ReadAloudVoiceParameters) onPreview,
  required Future<void> Function() onStopPreview,
}) => showModalBottomSheet<({ReadAloudVoiceParameters? parameters})>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: Colors.transparent,
  builder: (sheetContext) => readAloudDrawerScope(
    sheetContext,
    eink: HomePalette.of(sheetContext).eink,
    builder: (_) => _VoiceParameterSheet(
      title: title,
      initial: initial,
      supportsPitch: supportsPitch,
      supportsGain: supportsGain,
      liquid: liquid,
      onPreview: onPreview,
      onStopPreview: onStopPreview,
    ),
  ),
).whenComplete(onStopPreview);

class _VoiceParameterSheet extends StatefulWidget {
  const _VoiceParameterSheet({
    required this.title,
    required this.initial,
    required this.supportsPitch,
    required this.supportsGain,
    required this.liquid,
    required this.onPreview,
    required this.onStopPreview,
  });

  final String title;
  final ReadAloudVoiceParameters initial;
  final bool supportsPitch, supportsGain, liquid;
  final Future<void> Function(ReadAloudVoiceParameters) onPreview;
  final Future<void> Function() onStopPreview;

  @override
  State<_VoiceParameterSheet> createState() => _VoiceParameterSheetState();
}

class _VoiceParameterSheetState extends State<_VoiceParameterSheet> {
  late double _rate = widget.initial.safeRate;
  late double _pitch = widget.initial.safePitch;
  late double _gain = widget.initial.safeGain;
  bool _previewing = false;

  ReadAloudVoiceParameters get _value =>
      ReadAloudVoiceParameters(rate: _rate, pitch: _pitch, gain: _gain);

  Future<void> _preview() async {
    if (_previewing) return;
    setState(() => _previewing = true);
    try {
      await widget.onPreview(_value);
    } finally {
      if (mounted) setState(() => _previewing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = HomePalette.of(context);
    Widget slider(
      String label,
      String key,
      double value,
      double minimum,
      double maximum,
      ValueChanged<double> update,
    ) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$label  ${value.toStringAsFixed(2)}×',
          style: TextStyle(color: p.ink),
        ),
        Slider(
          key: ValueKey(key),
          min: minimum,
          max: maximum,
          divisions: ((maximum - minimum) * 10).round(),
          value: value,
          label: value.toStringAsFixed(2),
          activeColor: p.accentFill,
          onChanged: (next) => setState(() => update(next)),
        ),
      ],
    );
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .86,
      ),
      child: ReadAloudGlassSurface(
        eink: p.eink,
        liquid: widget.liquid,
        radius: 24,
        child: Material(
          color: Colors.transparent,
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              20,
              18,
              20,
              20 + MediaQuery.paddingOf(context).bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '发音人参数',
                  style: TextStyle(
                    color: p.ink,
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Text(widget.title, style: TextStyle(color: p.muted)),
                const SizedBox(height: 20),
                slider(
                  '语速',
                  'read-aloud-voice-parameter-rate',
                  _rate,
                  .5,
                  5,
                  (value) => _rate = value,
                ),
                if (widget.supportsPitch)
                  slider(
                    '音调',
                    'read-aloud-voice-parameter-pitch',
                    _pitch,
                    .5,
                    2,
                    (value) => _pitch = value,
                  ),
                if (widget.supportsGain)
                  slider(
                    '音量增益',
                    'read-aloud-voice-parameter-gain',
                    _gain,
                    .1,
                    2,
                    (value) => _gain = value,
                  ),
                const SizedBox(height: 4),
                Text(
                  '参数仅属于这个引擎和发音人。保存后，选用该发音人时生效。试听只使用示例句。',
                  style: TextStyle(color: p.muted, fontSize: 12, height: 1.5),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    TextButton(
                      key: const ValueKey('read-aloud-voice-parameter-preview'),
                      onPressed: _previewing ? null : _preview,
                      child: const Text('试听参数'),
                    ),
                    TextButton(
                      onPressed: widget.onStopPreview,
                      child: const Text('停止试听'),
                    ),
                    TextButton(
                      key: const ValueKey('read-aloud-voice-parameter-reset'),
                      onPressed: () =>
                          Navigator.pop(context, (parameters: null)),
                      child: const Text('恢复参数默认'),
                    ),
                    TextButton(
                      key: const ValueKey('read-aloud-voice-parameter-save'),
                      onPressed: () =>
                          Navigator.pop(context, (parameters: _value)),
                      child: const Text('保存参数'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
