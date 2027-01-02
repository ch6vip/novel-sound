import 'package:material_ui/material_ui.dart';

import '../services/volume_paging_preferences.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/wenku/wenku_ui.dart';
import '../widgets/settings/settings_presentation.dart' show SettingsItemId;
import 'reader_preferences_page.dart';
import 'settings_category_page.dart';

class VolumePagingSettingsPage extends StatefulWidget {
  const VolumePagingSettingsPage({super.key});

  @override
  State<VolumePagingSettingsPage> createState() =>
      _VolumePagingSettingsPageState();
}

class _VolumePagingSettingsPageState extends State<VolumePagingSettingsPage> {
  bool _saving = false;

  Future<void> _save(VolumePagingPreferences value) async {
    if (_saving) return;
    setState(() => _saving = true);
    final saved = await value.save();
    if (!mounted) return;
    setState(() => _saving = false);
    if (!saved) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(value.validationError ?? '设置未能保存，请重试')),
      );
    }
  }

  Future<void> _editKeys(bool previous) async {
    final value = VolumePagingPreferences.current.value;
    final controller = TextEditingController(
      text: (previous ? value.previousKeys : value.nextKeys).join(', '),
    );
    String? error;
    final route = DialogRoute<List<int>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            title: Text(previous ? '上一屏按键' : '下一屏按键'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '填写 Android 键码，多个用逗号分隔，留空可取消额外按键。PageUp 为 92，PageDown 为 93。音量键由主开关管理。',
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const ValueKey('volume-paging-key-input'),
                    controller: controller,
                    autofocus: true,
                    keyboardType: TextInputType.text,
                    decoration: InputDecoration(
                      labelText: 'Android 键码',
                      errorText: error,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () {
                  final input = controller.text.trim();
                  final parts = input.isEmpty
                      ? <String>[]
                      : input.split(RegExp(r'[,，\s]+'));
                  final parsed = parts.map(int.tryParse).toList();
                  if (parsed.any((key) => key == null)) {
                    setDialogState(() => error = '请使用整数键码，多个用逗号分隔');
                    return;
                  }
                  final keys = parsed.cast<int>().toSet().toList();
                  final next = previous
                      ? value.copyWith(previousKeys: keys)
                      : value.copyWith(nextKeys: keys);
                  final validation = next.validationError;
                  if (validation != null) {
                    setDialogState(() => error = validation);
                    return;
                  }
                  Navigator.pop(context, keys);
                },
                child: const Text('保存'),
              ),
            ],
          );
        },
      ),
    );
    final keys = await Navigator.of(context).push(route);
    await route.completed;
    controller.dispose();
    if (keys != null && mounted) {
      final current = VolumePagingPreferences.current.value;
      await _save(
        previous
            ? current.copyWith(previousKeys: keys)
            : current.copyWith(nextKeys: keys),
      );
    }
  }

  SettingsItem _toggle({
    required SettingsItemId id,
    required String title,
    required String description,
    required bool value,
    required void Function(bool) change,
    IconData icon = Icons.keyboard,
  }) => SettingsItem(
    id: id,
    icon: icon,
    title: title,
    rowBuilder: (_) => SettingsToggleRow(
      key: ValueKey(id.name),
      icon: icon,
      title: title,
      description: description,
      value: value,
      optimistic: false,
      onChanged: _saving ? null : change,
    ),
  );

  static String _keyLabel(List<int> keys) => keys.isEmpty
      ? '未设置'
      : keys
            .map(
              (key) => switch (key) {
                92 => 'PageUp (92)',
                93 => 'PageDown (93)',
                _ => '$key',
              },
            )
            .join('、');

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<VolumePagingPreferences>(
        valueListenable: VolumePagingPreferences.current,
        builder: (context, value, _) => SettingsCategoryPage(
          title: '实体按键翻页',
          code: 'SYSTEM / PHYSICAL KEYS',
          sections: [
            SettingsCategorySection(
              title: '首页、书架与列表',
              items: [
                _toggle(
                  id: SettingsItemId.volumePaging,
                  title: '音量键翻屏',
                  description: '默认关闭。开启后使用音量键和下方自定义按键翻动阅读器以外的列表。关闭时不拦截任何按键。',
                  value: value.enabled,
                  change: (enabled) => _save(value.copyWith(enabled: enabled)),
                  icon: Icons.volume_up_outlined,
                ),
                SettingsItem(
                  id: SettingsItemId.volumePagingFraction,
                  icon: Icons.height,
                  title: '翻屏距离',
                  rowBuilder: (_) => GlassSettingMenu<double>(
                    icon: Icons.height,
                    label: '翻屏距离',
                    value: value.fraction,
                    options: {
                      for (final fraction in <double>{
                        .5,
                        .7,
                        .85,
                        1,
                        value.fraction,
                      })
                        fraction: '${(fraction * 100).round()}%',
                    },
                    reduceMotion: MediaQuery.disableAnimationsOf(context),
                    onChanged: (fraction) =>
                        _save(value.copyWith(fraction: fraction)),
                  ),
                ),
                _toggle(
                  id: SettingsItemId.volumePagingReverse,
                  title: '反转翻屏方向',
                  description: '交换音量加减键及自定义上一屏、下一屏按键的方向',
                  value: value.reverse,
                  change: (reverse) => _save(value.copyWith(reverse: reverse)),
                  icon: Icons.swap_vert,
                ),
                _toggle(
                  id: SettingsItemId.volumePagingLongPress,
                  title: '长按连续翻屏',
                  description: '开启后持续按住按键可连续翻屏',
                  value: value.longPress,
                  change: (longPress) =>
                      _save(value.copyWith(longPress: longPress)),
                ),
                _toggle(
                  id: SettingsItemId.volumePagingPreferMedia,
                  title: '媒体播放时优先调节音量',
                  description: '默认开启。播放听书、朗读或视频时，音量键继续调节音量',
                  value: value.preferMedia,
                  change: (preferMedia) =>
                      _save(value.copyWith(preferMedia: preferMedia)),
                  icon: Icons.headphones,
                ),
                SettingsItem(
                  id: SettingsItemId.volumePagingPrevious,
                  icon: Icons.keyboard_arrow_up,
                  title: '自定义上一屏按键',
                  subtitle: _keyLabel(value.previousKeys),
                  onTap: _saving ? null : (_, _) => _editKeys(true),
                ),
                SettingsItem(
                  id: SettingsItemId.volumePagingNext,
                  icon: Icons.keyboard_arrow_down,
                  title: '自定义下一屏按键',
                  subtitle: _keyLabel(value.nextKeys),
                  onTap: _saving ? null : (_, _) => _editKeys(false),
                ),
              ],
            ),
            SettingsCategorySection(
              title: '小说阅读器',
              items: [
                SettingsItem(
                  id: SettingsItemId.reader,
                  icon: Icons.menu_book,
                  title: '阅读器音量键翻页',
                  subtitle: '与上方列表翻屏设置独立。前往小说阅读器设置中的「音量键翻页」调整，不会同步修改原有开关。',
                  onTap: (context, _) => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const ReaderPreferencesPage(),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
}
