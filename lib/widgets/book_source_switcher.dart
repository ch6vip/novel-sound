import 'package:material_ui/material_ui.dart';

import '../pages/legado_book_pages.dart';
import '../pages/legado_source_manager_page.dart';
import '../pages/plugin_manager_page.dart';
import '../pages/plugin_store_page.dart';
import '../services/legado_source_store.dart';
import '../services/plugin_manager.dart';

/// Compact first-class book source switcher chip for the home top bar,
/// switching cleanly between Built-in Fanqie, WASM Plugin Sources, and
/// Legado JSON Book Sources side-by-side.
class BookSourceSwitcherChip extends StatelessWidget {
  const BookSourceSwitcherChip({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        PluginManager.instance,
        LegadoSourceStore.instance,
      ]),
      builder: (context, _) {
        final activePlugin = PluginManager.instance.activePlugin;
        final activeLegado = LegadoSourceStore.instance.activeSource;
        final cs = Theme.of(context).colorScheme;

        final isLegado = activeLegado != null;
        final isPlugin = !isLegado && activePlugin != null;
        final label = isLegado
            ? activeLegado.bookSourceName
            : (isPlugin ? activePlugin.name : '默认书源');

        final bgColor = isLegado
            ? cs.secondaryContainer
            : (isPlugin
                  ? cs.primaryContainer
                  : cs.surfaceContainerHighest.withValues(alpha: 0.72));
        final fgColor = isLegado
            ? cs.onSecondaryContainer
            : (isPlugin ? cs.onPrimaryContainer : cs.onSurfaceVariant);

        return Material(
          color: bgColor,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => showBookSourceSwitcherSheet(context),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isLegado
                        ? Icons.code
                        : (isPlugin
                              ? (activePlugin.isOfficial
                                    ? Icons.verified_outlined
                                    : Icons.extension_outlined)
                              : Icons.menu_book_outlined),
                    size: 14,
                    color: fgColor,
                  ),
                  const SizedBox(width: 4),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 128),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: fgColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(Icons.keyboard_arrow_down, size: 15, color: fgColor),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Modal bottom sheet allowing first-class switching between Built-in Fanqie,
/// WASM Plugin Book Sources, and Legado JSON Book Sources side-by-side.
Future<void> showBookSourceSwitcherSheet(BuildContext context) async {
  await Future.wait([
    PluginManager.instance.init(),
    LegadoSourceStore.instance.init(),
  ]);
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetCtx) {
      return ListenableBuilder(
        listenable: Listenable.merge([
          PluginManager.instance,
          LegadoSourceStore.instance,
        ]),
        builder: (ctx, _) {
          final activePlugin = PluginManager.instance.activePlugin;
          final activeLegado = LegadoSourceStore.instance.activeSource;
          final enabledPlugins = PluginManager.instance.plugins
              .where((p) => p.enabled && !p.isRevoked)
              .toList(growable: false);
          final enabledLegado = LegadoSourceStore.instance.enabledSources;
          final isDefault = activePlugin == null && activeLegado == null;
          final cs = Theme.of(ctx).colorScheme;

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * 0.78,
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          Text(
                            '切换书源',
                            style: Theme.of(ctx).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.bold),
                          ),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              TextButton.icon(
                                onPressed: () {
                                  Navigator.pop(sheetCtx);
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute<void>(
                                      builder: (_) =>
                                          const LegadoSourceManagerPage(),
                                    ),
                                  );
                                },
                                icon: const Icon(Icons.code, size: 17),
                                label: const Text('Legado 书源'),
                              ),
                              TextButton.icon(
                                onPressed: () {
                                  Navigator.pop(sheetCtx);
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute<void>(
                                      builder: (_) => PluginStorePage(
                                        onInstallZip: (zipPath) async {
                                          await PluginManager.instance
                                              .installZip(zipPath);
                                        },
                                      ),
                                    ),
                                  );
                                },
                                icon: const Icon(
                                  Icons.storefront_outlined,
                                  size: 17,
                                ),
                                label: const Text('插件商店'),
                              ),
                              TextButton.icon(
                                onPressed: () {
                                  Navigator.pop(sheetCtx);
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute<void>(
                                      builder: (_) => const PluginManagerPage(),
                                    ),
                                  );
                                },
                                icon: const Icon(Icons.tune, size: 17),
                                label: const Text('插件管理'),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        tileColor: isDefault
                            ? cs.primaryContainer.withValues(alpha: 0.45)
                            : null,
                        leading: const Icon(Icons.menu_book_outlined),
                        title: const Text('内置默认（番茄）'),
                        subtitle: const Text('首页 / 搜索 / 分类 / 榜单 / 详情 / 评论'),
                        trailing: isDefault
                            ? Icon(Icons.check_circle, color: cs.primary)
                            : null,
                        onTap: () async {
                          await PluginManager.instance.setActiveSource(null);
                          await LegadoSourceStore.instance.setActiveSource(
                            null,
                          );
                          if (sheetCtx.mounted) Navigator.pop(sheetCtx);
                        },
                      ),
                      const Padding(
                        padding: EdgeInsets.fromLTRB(4, 12, 4, 4),
                        child: Text(
                          'Legado JSON 书源（社区规则）',
                          style: TextStyle(fontSize: 12, color: Colors.grey),
                        ),
                      ),
                      if (enabledLegado.isEmpty)
                        ListTile(
                          dense: true,
                          leading: const Icon(Icons.add_circle_outline),
                          title: const Text('导入社区 Legado JSON 书源'),
                          subtitle: const Text('支持文件 / 剪贴板 / URL / 二维码图片'),
                          onTap: () {
                            Navigator.pop(sheetCtx);
                            Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                builder: (_) => const LegadoSourceManagerPage(),
                              ),
                            );
                          },
                        )
                      else ...[
                        for (final src in enabledLegado)
                          ListTile(
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            tileColor:
                                activeLegado?.bookSourceUrl == src.bookSourceUrl
                                ? cs.secondaryContainer.withValues(alpha: 0.5)
                                : null,
                            leading: const Icon(Icons.code),
                            title: Text(src.bookSourceName),
                            subtitle: Text(
                              [
                                'Legado',
                                if (src.supportsSearch) '搜索',
                                if (src.supportsExplore) '发现',
                                if (src.bookSourceGroup.isNotEmpty)
                                  src.bookSourceGroup,
                              ].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing:
                                activeLegado?.bookSourceUrl == src.bookSourceUrl
                                ? Icon(Icons.check_circle, color: cs.secondary)
                                : null,
                            onTap: () async {
                              await PluginManager.instance.setActiveSource(
                                null,
                              );
                              await LegadoSourceStore.instance.setActiveSource(
                                src.bookSourceUrl,
                              );
                              if (sheetCtx.mounted) Navigator.pop(sheetCtx);
                            },
                          ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            onPressed: () {
                              Navigator.pop(sheetCtx);
                              Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                  builder: (_) => const LegadoSearchPage(),
                                ),
                              );
                            },
                            icon: const Icon(Icons.manage_search, size: 18),
                            label: const Text('Legado 全源聚合搜索'),
                          ),
                        ),
                      ],
                      const Padding(
                        padding: EdgeInsets.fromLTRB(4, 12, 4, 4),
                        child: Text(
                          'WASM 书源插件（并列切换）',
                          style: TextStyle(fontSize: 12, color: Colors.grey),
                        ),
                      ),
                      if (enabledPlugins.isNotEmpty)
                        for (final plugin in enabledPlugins)
                          ListTile(
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            tileColor:
                                activeLegado == null &&
                                    activePlugin?.id == plugin.id
                                ? cs.primaryContainer.withValues(alpha: 0.45)
                                : null,
                            leading: Icon(
                              plugin.isOfficial
                                  ? Icons.verified_outlined
                                  : Icons.extension_outlined,
                            ),
                            title: Text(
                              '${plugin.name} (${plugin.isOfficial ? '官方签名' : '第三方'})',
                            ),
                            subtitle: Text(
                              'v${plugin.version} · ${plugin.capabilityLabels.isEmpty ? '未声明能力' : plugin.capabilityLabels.join(' / ')}',
                            ),
                            trailing:
                                activeLegado == null &&
                                    activePlugin?.id == plugin.id
                                ? Icon(Icons.check_circle, color: cs.primary)
                                : null,
                            onTap: () async {
                              await LegadoSourceStore.instance.setActiveSource(
                                null,
                              );
                              await PluginManager.instance.setActiveSource(
                                plugin.id,
                              );
                              if (sheetCtx.mounted) Navigator.pop(sheetCtx);
                            },
                          )
                      else
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Text(
                            '暂无已启用的 WASM 书源插件，可从「插件商店」安装或「插件管理」手动导入 ZIP。',
                            style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      );
    },
  );
}
