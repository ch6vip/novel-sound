import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/read_aloud_background.dart';
import 'read_aloud_surface.dart';

/// Data-only NG controls. The parent owns the platform view and its lifecycle.
/// Importing a package or changing parameters never authorizes running code.
class ReadAloudEffectOptions extends StatefulWidget {
  const ReadAloudEffectOptions({
    super.key,
    required this.store,
    required this.package,
    required this.eink,
  });

  final ReadAloudBackgroundStore store;
  final ReadAloudEffectPackage package;
  final bool eink;

  @override
  State<ReadAloudEffectOptions> createState() => _ReadAloudEffectOptionsState();
}

class _ReadAloudEffectOptionsState extends State<ReadAloudEffectOptions> {
  final _colors = <String, TextEditingController>{};
  final _errors = <String, String>{};
  late Map<String, String> _values;
  late int _intensity, _savedIntensity;
  ReadAloudBackgroundSettings? _lastIntensityPreview;
  bool _dirty = false, _saving = false, _approving = false;
  bool _checking = true, _available = false;
  int _runtimeSerial = 0;
  String? _message;

  ReadAloudEffectPackage? get _current => widget.store.packages
      .where(
        (package) =>
            package.id == widget.package.id &&
            package.sha256 == widget.package.sha256 &&
            package.archivePath == widget.package.archivePath,
      )
      .firstOrNull;
  bool get _editable => !_saving && _current != null;

  @override
  void initState() {
    super.initState();
    _initialize();
    widget.store.addListener(_changed);
    unawaited(_checkRuntime());
  }

  void _initialize() {
    _values = Map.of(widget.package.values);
    _intensity = _savedIntensity =
        widget.store.value.packageIntensities[widget.package.id] ?? 100;
    for (final parameter in widget.package.parameters.where(
      (parameter) => parameter.type == 'color',
    )) {
      _colors[parameter.key] = TextEditingController(
        text: _values[parameter.key],
      );
    }
  }

  Future<void> _checkRuntime() async {
    final serial = ++_runtimeSerial;
    var available = false;
    try {
      available = await widget.store.effectRuntimeAvailable();
    } catch (_) {}
    if (mounted && serial == _runtimeSerial) {
      setState(() {
        _available = available;
        _checking = false;
      });
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(ReadAloudEffectOptions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store == widget.store &&
        oldWidget.package.sha256 == widget.package.sha256 &&
        oldWidget.package.id == widget.package.id) {
      return;
    }
    oldWidget.store.removeListener(_changed);
    _discardAfterFrame(oldWidget.store, oldWidget.package);
    for (final controller in _colors.values) {
      controller.dispose();
    }
    _colors.clear();
    _errors.clear();
    _dirty = false;
    _lastIntensityPreview = null;
    _initialize();
    widget.store.addListener(_changed);
    _checking = true;
    unawaited(_checkRuntime());
  }

  void _discard(
    ReadAloudBackgroundStore store,
    ReadAloudEffectPackage package,
  ) {
    if (!_dirty) return;
    store.discardPackagePreview(package, expectedValues: _values);
    if (identical(store.value, _lastIntensityPreview)) {
      store.preview(
        store.value.copyWith(packageIntensities: {package.id: _savedIntensity}),
      );
    }
  }

  void _discardAfterFrame(
    ReadAloudBackgroundStore store,
    ReadAloudEffectPackage package,
  ) {
    if (!_dirty) return;
    final values = Map<String, String>.of(_values);
    final preview = _lastIntensityPreview, savedIntensity = _savedIntensity;
    scheduleMicrotask(() {
      store.discardPackagePreview(package, expectedValues: values);
      if (identical(store.value, preview)) {
        store.preview(
          store.value.copyWith(
            packageIntensities: {package.id: savedIntensity},
          ),
        );
      }
    });
  }

  @override
  void dispose() {
    widget.store.removeListener(_changed);
    // Defer notifications until the removing frame finishes. Newer previews
    // are protected by their value snapshot and settings object identity.
    _discardAfterFrame(widget.store, widget.package);
    for (final controller in _colors.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _preview() {
    if (!_editable) return;
    try {
      widget.store.previewPackageValues(widget.package, _values);
      _lastIntensityPreview = widget.store.value.copyWith(
        packageIntensities: {widget.package.id: _intensity},
      );
      widget.store.preview(_lastIntensityPreview!);
      setState(() {
        _dirty = true;
        _message = '参数已预览，点击保存后保留。';
      });
    } catch (_) {
      if (mounted) setState(() => _message = '特效包已变化，请重新打开设置。');
    }
  }

  void _change(ReadAloudEffectParameter parameter, String value) {
    if (!_editable) return;
    if (!parameter.accepts(value)) {
      setState(() => _errors[parameter.key] = '请输入 #RRGGBB 或 #AARRGGBB 颜色');
      return;
    }
    _errors.remove(parameter.key);
    _values[parameter.key] = value;
    _preview();
  }

  void _reset() {
    _values = Map.of(widget.package.defaultValues);
    _intensity = 100;
    _errors.clear();
    for (final entry in _colors.entries) {
      entry.value.text = _values[entry.key]!;
    }
    _preview();
  }

  void _restore() {
    _discard(widget.store, widget.package);
    final current = _current;
    if (current == null) return;
    setState(() {
      _values = Map.of(current.values);
      _intensity = _savedIntensity;
      _lastIntensityPreview = null;
      _dirty = false;
      _errors.clear();
      _message = '已还原未保存的修改。';
      for (final entry in _colors.entries) {
        entry.value.text = _values[entry.key]!;
      }
    });
  }

  Future<void> _save() async {
    if (!_editable || _errors.isNotEmpty) return;
    setState(() => _saving = true);
    try {
      await widget.store.savePackageValues(
        widget.package,
        _values,
        intensity: _intensity,
      );
      if (mounted) {
        setState(() {
          _dirty = false;
          _savedIntensity = _intensity;
          _lastIntensityPreview = null;
          _message = '特效参数与强度已保存。运行授权单独管理。';
        });
      }
    } catch (_) {
      if (mounted) setState(() => _message = '参数保存失败，请重试或还原未保存修改。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _approve(bool approved) async {
    if (_approving || !_editable || approved && (!_available || widget.eink)) {
      return;
    }
    final expected = widget.package;
    try {
      if (approved) {
        final route = DialogRoute<bool>(
          context: context,
          themes: InheritedTheme.capture(
            from: context,
            to: Navigator.of(context).context,
          ),
          builder: (dialogContext) => ReadAloudDialog(
            title: const Text('允许运行这个特效包'),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '「${expected.name}」包含外部代码。默认只显示静态备用图。确认后，仅此 ZIP 的 SHA-256 摘要获得运行授权。替换包需要重新确认。',
                ),
                const SizedBox(height: 12),
                const Text(
                  '仅支持 Android API 30+ 隔离渲染。暂停或停止、进入后台、减少动态、墨水屏、不支持设备及运行失败时，显示静态备用图。',
                ),
                const SizedBox(height: 12),
                SelectableText(
                  expected.sha256,
                  style: const TextStyle(fontSize: 11),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('保持静态'),
              ),
              TextButton(
                key: const ValueKey('read-aloud-effect-approve-confirm'),
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('同意运行此摘要的包'),
              ),
            ],
          ),
        );
        final accepted = await Navigator.of(context).push(route);
        // Let the modal release its focus and semantics subtree before
        // updating the controls and the platform view underneath.
        await route.completed;
        if (!mounted ||
            accepted != true ||
            _current?.sha256 != expected.sha256 ||
            _current?.archivePath != expected.archivePath) {
          return;
        }
      }
      setState(() => _approving = true);
      await widget.store.setPackageRunApproved(expected, approved: approved);
      if (mounted) {
        setState(
          () => _message = approved
              ? '已同意此包运行，实际播放与设备条件由隔离渲染器检查。'
              : '已撤销运行授权，使用静态备用图。',
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _message = approved
              ? '未能启用特效运行，继续使用静态备用图。'
              : '已停止使用外部特效，授权撤销未完成，请重试。',
        );
      }
    } finally {
      if (mounted && _approving) setState(() => _approving = false);
    }
  }

  Widget _parameter(
    ReadAloudEffectParameter parameter,
    Color ink,
    Color muted,
  ) {
    final current = _values[parameter.key]!;
    switch (parameter.type) {
      case 'range':
        final min = parameter.minimum!, max = parameter.maximum!;
        if (min == max) {
          return ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(parameter.label),
            subtitle: Text('固定值 $current'),
          );
        }
        final steps = parameter.step == null
            ? null
            : (max - min) / parameter.step!;
        final divisions =
            steps != null &&
                steps.isFinite &&
                steps >= 1 &&
                steps <= 10000 &&
                (steps - steps.round()).abs() < .000001
            ? steps.round()
            : null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${parameter.label}  $current', style: TextStyle(color: ink)),
            Slider(
              key: ValueKey('read-aloud-effect-range-${parameter.key}'),
              min: min,
              max: max,
              divisions: divisions,
              value: double.parse(current),
              label: current,
              onChanged: !_editable
                  ? null
                  : (value) => _change(parameter, parameter.snap(value)),
            ),
          ],
        );
      case 'choice':
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: parameter.label,
              border: const OutlineInputBorder(),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                key: ValueKey('read-aloud-effect-choice-${parameter.key}'),
                value: current,
                isExpanded: true,
                isDense: true,
                items: [
                  for (final option in parameter.options)
                    DropdownMenuItem(
                      value: option.value,
                      child: Text(
                        option.label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: !_editable
                    ? null
                    : (value) {
                        if (value != null) _change(parameter, value);
                      },
              ),
            ),
          ),
        );
      case 'boolean':
        return SwitchListTile(
          key: ValueKey('read-aloud-effect-boolean-${parameter.key}'),
          contentPadding: EdgeInsets.zero,
          title: Text(parameter.label, style: TextStyle(color: ink)),
          value: current == 'true',
          onChanged: !_editable
              ? null
              : (value) => _change(parameter, '$value'),
        );
      case 'color':
        final color =
            int.parse(current.substring(1), radix: 16) |
            (current.length == 7 ? 0xff000000 : 0);
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: TextField(
            key: ValueKey('read-aloud-effect-color-${parameter.key}'),
            controller: _colors[parameter.key],
            enabled: _editable,
            maxLength: 9,
            style: TextStyle(color: ink),
            decoration: InputDecoration(
              labelText: parameter.label,
              hintText: '#RRGGBB 或 #AARRGGBB',
              errorText: _errors[parameter.key],
              suffixIcon: Padding(
                padding: const EdgeInsets.all(12),
                child: Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    color: Color(color),
                    border: Border.all(color: muted),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
            ),
            onChanged: (value) =>
                _change(parameter, value.trim().toUpperCase()),
          ),
        );
      default:
        throw StateError(
          'Unsupported parameter was not rejected during import',
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final ink = widget.eink ? Colors.black : colors.onSurface;
    final muted = widget.eink ? Colors.black : colors.onSurfaceVariant;
    final package = _current;
    final approved = package?.runApproved ?? false;
    return Column(
      key: const ValueKey('read-aloud-effect-options'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.package.name,
          style: TextStyle(
            color: ink,
            fontSize: 17,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '默认静态备用图。参数编辑不会执行包内代码，运行需单独同意当前 ZIP 摘要。',
          style: TextStyle(color: muted, fontSize: 12, height: 1.5),
        ),
        SwitchListTile(
          key: const ValueKey('read-aloud-effect-run-approved'),
          contentPadding: EdgeInsets.zero,
          title: Text('允许运行此包', style: TextStyle(color: ink)),
          subtitle: Text(
            widget.eink
                ? '墨水屏只使用静态备用图。'
                : _checking
                ? '正在检查隔离运行支持。'
                : _available
                ? '仅 Android API 30+ 隔离渲染。停止时使用备用图。'
                : '当前设备不支持隔离运行，继续显示静态备用图。',
            style: TextStyle(color: muted, fontSize: 12),
          ),
          value: approved,
          onChanged:
              _editable &&
                  !_approving &&
                  !_checking &&
                  (approved || _available && !widget.eink)
              ? _approve
              : null,
        ),
        Text('特效强度  $_intensity%', style: TextStyle(color: ink)),
        Slider(
          key: const ValueKey('read-aloud-effect-intensity'),
          min: 0,
          max: 100,
          divisions: 100,
          value: _intensity.toDouble(),
          label: '$_intensity%',
          onChanged: !_editable
              ? null
              : (value) {
                  _intensity = value.round();
                  _preview();
                },
        ),
        for (final parameter in widget.package.parameters)
          _parameter(parameter, ink, muted),
        if (widget.package.parameters.isEmpty)
          Text('此包没有声明可调整的参数。', style: TextStyle(color: muted, fontSize: 12)),
        if (package == null)
          Text('特效包已替换或删除，请重新打开设置。', style: TextStyle(color: ink)),
        if (_message != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_message!, style: TextStyle(color: ink, fontSize: 12)),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            TextButton(
              key: const ValueKey('read-aloud-effect-reset'),
              onPressed: _editable ? _reset : null,
              child: const Text('恢复默认参数'),
            ),
            TextButton(
              key: const ValueKey('read-aloud-effect-restore'),
              onPressed: _editable && (_dirty || _errors.isNotEmpty)
                  ? _restore
                  : null,
              child: const Text('还原未保存修改'),
            ),
            FilledButton(
              key: const ValueKey('read-aloud-effect-save'),
              onPressed: _editable && _dirty && _errors.isEmpty ? _save : null,
              child: Text(_saving ? '保存中' : '保存参数'),
            ),
          ],
        ),
      ],
    );
  }
}
