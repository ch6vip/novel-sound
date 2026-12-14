import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

const retiredDiscoverId = 'org.fqapp.short_drama_discover';
const officialPublisher = 'official:org.fqapp';

class DiscoverMigration {
  DiscoverMigration(this.documents, this.destinationId);

  final Directory documents;
  final String destinationId;

  Directory get _pluginDirectory =>
      Directory(p.join(documents.path, 'plugins', retiredDiscoverId));

  File _store(String id) {
    final namespace = sha256.convert(utf8.encode('$id::$officialPublisher'));
    return File(
      p.join(
        documents.path,
        'plugin_isolated_storage',
        namespace.toString(),
        'private_store.json',
      ),
    );
  }

  Future<bool> hasLeftovers() async =>
      await _pluginDirectory.exists() ||
      await _store(retiredDiscoverId).parent.exists();

  Future<void> mergeStorage() async {
    final source = _store(retiredDiscoverId);
    if (!await source.exists()) return;
    final destination = _store(destinationId);
    final old = jsonDecode(await source.readAsString()) as Map<String, dynamic>;
    final current = await destination.exists()
        ? jsonDecode(await destination.readAsString()) as Map<String, dynamic>
        : <String, dynamic>{};
    for (final section in ['kv', 'session']) {
      final values = Map<String, String>.from(
        current[section] as Map? ?? const {},
      );
      final incoming = Map<String, String>.from(
        old[section] as Map? ?? const {},
      );
      for (final entry in incoming.entries) {
        var key = entry.key;
        if (values.containsKey(key) && values[key] != entry.value) {
          final prefixed = 'discover:${entry.key}';
          final base = utf8.encode(prefixed).length <= 120
              ? prefixed
              : 'discover:${sha256.convert(utf8.encode(entry.key))}';
          key = base;
          var suffix = 1;
          while (values.containsKey(key) && values[key] != entry.value) {
            key = '$base:${suffix++}';
          }
        }
        values[key] = entry.value;
      }
      current[section] = values;
    }
    await destination.parent.create(recursive: true);
    final staged = File('${destination.path}.migrating');
    try {
      await staged.writeAsString(jsonEncode(current), flush: true);
      await staged.rename(destination.path);
    } finally {
      if (await staged.exists()) await staged.delete();
    }
  }

  Future<void> cleanUp() async {
    final source = _store(retiredDiscoverId);
    final zip = File(p.join(_pluginDirectory.path, 'plugin.zip'));
    for (final file in [source, zip]) {
      if (await file.exists()) await file.delete();
      if (await file.parent.exists() && await file.parent.list().isEmpty) {
        await file.parent.delete();
      }
    }
  }
}
