import 'package:material_ui/material_ui.dart';

import '../../services/drama_ambient.dart';
import 'player_toast.dart';

/// 直接选档，让面板外露出的画面同步反馈亮度。
class DramaAmbientRow extends StatelessWidget {
  const DramaAmbientRow({super.key, this.dark = true});

  final bool dark;

  @override
  Widget build(BuildContext context) {
    final ink = dark ? Colors.white : Theme.of(context).colorScheme.onSurface;
    return Padding(
      key: const ValueKey('player-more-ambient'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        children: [
          Row(
            children: [
              Icon(Icons.wb_twilight_rounded, size: 22, color: ink),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '竖剧环境光',
                  style: TextStyle(color: ink, fontSize: 15),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ValueListenableBuilder<DramaAmbient>(
            valueListenable: DramaAmbient.current,
            builder: (context, current, _) => Row(
              children: [
                for (final level in DramaAmbient.values)
                  Expanded(
                    child: Semantics(
                      selected: level == current,
                      button: true,
                      child: InkWell(
                        key: ValueKey('ambient-${level.name}'),
                        borderRadius: BorderRadius.circular(10),
                        onTap: () async {
                          if (!await DramaAmbient.save(level) &&
                              context.mounted) {
                            PlayerToast.show(context, '环境光已调整，但未能保存设置');
                          }
                        },
                        child: Container(
                          height: 48,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: level == current
                                ? const Color(0x33fa6725)
                                : null,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              level.label,
                              style: TextStyle(
                                color: ink,
                                fontSize: 15,
                                fontWeight: level == current
                                    ? FontWeight.bold
                                    : FontWeight.normal,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
