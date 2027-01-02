import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/read_aloud_character_art.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:hive_ce/hive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'book silhouette uses source-scoped shelf metadata and saved edits',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'character-metadata-',
      );
      Hive.init(directory.path);
      try {
        final shelf = ShelfStore.instance;
        await shelf.init();
        final item = MediaItem(
          id: '123',
          title: '普通书名',
          cover: '',
          author: '',
          badge: '',
          ep: '',
          kind: 'book',
          categories: ['都市'],
        );
        await shelf.add(item);
        await shelf.add(item.copyWith(source: 'shuqi', categories: ['玄幻']));
        expect(
          bookCharacterSilhouetteStyle(bookId: '123', title: item.title),
          CharacterSilhouetteStyle.modern,
        );
        expect(
          bookCharacterSilhouetteStyle(bookId: 'shuqi:123', title: item.title),
          CharacterSilhouetteStyle.fantasy,
        );
        final before = shelf.recordOf(item)!;
        await shelf.updateRecord(
          before.copyWith(
            item: before.item.copyWith(categories: ['古代']),
            editedFields: {...before.editedFields, 'categories'},
          ),
          original: before,
        );
        expect(shelf.recordOf(item)!.editedFields, contains('categories'));
        expect(
          bookCharacterSilhouetteStyle(bookId: '123', title: item.title),
          CharacterSilhouetteStyle.ancient,
        );
        expect(
          bookCharacterSilhouetteStyle(bookId: 'shuqi:123', title: item.title),
          CharacterSilhouetteStyle.fantasy,
        );
      } finally {
        await Hive.close();
        await directory.delete(recursive: true);
      }
    },
  );
}
