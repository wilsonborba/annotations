import 'dart:io';
import 'package:annotations_shared/dal/local/sqlite_note_store.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/models/note_provenance.dart';
import 'package:annotations_shared/domain/services/note_backup_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

NoteDocument paper([int count = 0]) => NoteDocument.fromJson({
  'page': {
    'width': 1000,
    'background': {'kind': 'blank'},
  },
  'items': [
    for (var i = 0; i < count; i++)
      {
        'id': 't$i',
        'kind': 'text',
        'x': 0,
        'y': i * 80,
        'width': 320,
        'height': 40,
        'spans': [
          {'text': '$i'},
        ],
      },
  ],
}, schema: DocumentSchema('note-original', 1));
LocalNoteDraft draft(String id, NoteDocument document, {String? title}) =>
    LocalNoteDraft(
      id: id,
      schema: document.schema,
      document: document,
      title: title,
    );

void main() {
  test(
    'offline origin and meaningful edits survive devices, metadata, sync and backup',
    () async {
      final root = await Directory.systemTemp.createTemp('note-provenance-');
      var now = DateTime.utc(2026, 12, 1, 10);
      var actor = 'owner';
      var store = await SqliteNoteStore.open(
        root.path,
        platform: 'linux',
        clock: () => now,
      );
      store.provenanceActor = () => actor;
      final created = await store.save(draft('one', paper()));
      final origin = created.provenance!.origin!.toJson();
      expect(created.provenance!.origin!.platform, 'linux');
      await store.close();
      now = DateTime.utc(2026, 12, 2, 11);
      store = await SqliteNoteStore.open(
        root.path,
        platform: 'android',
        clock: () => now,
      );
      store.provenanceActor = () => actor;
      final changed = await store.save(draft('one', paper(1)));
      final edit = changed.provenance!.lastContentEdit!.toJson();
      expect(changed.provenance!.origin!.toJson(), origin);
      expect(changed.provenance!.lastContentEdit!.platform, 'android');
      now = DateTime.utc(2026, 12, 3, 12);
      actor = 'different-current-login';
      final metadata = await store.save(
        draft('one', paper(1), title: 'Title only'),
      );
      expect(metadata.provenance!.lastContentEdit!.toJson(), edit);
      await store.setSync(
        'one',
        state: LocalSyncState.synced,
        accountId: 'owner',
        serverNoteId: 'server-one',
        serverRevision: 1,
      );
      expect(
        (await store.load('one'))!.provenance!.toJson(),
        metadata.provenance!.toJson(),
      );
      final backup = await NoteBackupService().exportPackage(
        store,
        'one',
        accountId: 'owner',
      );
      final restored = await NoteBackupService().restorePackage(
        store,
        backup,
        newNoteId: 'restored',
      );
      expect(restored.provenance!.origin!.toJson(), origin);
      expect(restored.provenance!.lastContentEdit!.toJson(), edit);
      await store.close();
      await root.delete(recursive: true);
    },
  );

  test(
    'legacy and remote imports never invent their creation platform',
    () async {
      final root = await Directory.systemTemp.createTemp('legacy-provenance-');
      var store = await SqliteNoteStore.open(root.path, platform: 'linux');
      await store.save(draft('legacy', paper()));
      await store.close();
      final db = sqlite3.open('${root.path}/notes.sqlite3');
      db.execute("UPDATE notes SET provenance = NULL WHERE id = 'legacy'");
      db.dispose();
      store = await SqliteNoteStore.open(root.path, platform: 'android');
      final edited = await store.save(draft('legacy', paper(1)));
      expect(edited.provenance!.origin, isNull);
      expect(edited.provenance!.lastContentEdit!.platform, 'android');
      final imported = await store.save(
        LocalNoteDraft(
          id: 'remote',
          schema: paper().schema,
          document: paper(),
          imported: true,
        ),
      );
      expect(imported.provenance, isNull);
      final renamed = await store.save(
        draft('remote', paper(), title: 'Metadata only'),
      );
      expect(renamed.provenance!.origin, isNull);
      expect(renamed.provenance!.lastContentEdit, isNull);
      await store.close();
      await root.delete(recursive: true);
    },
  );

  test('sync excludes display names from actor claims', () {
    final activity = NoteActivity(
      at: DateTime.utc(2026),
      platform: 'linux',
      actorId: 'owner',
      actorName: 'Untrusted imported name',
    );
    expect(activity.toJson(forSync: true).containsKey('actor_name'), isFalse);
    expect(activity.toJson(forSync: true).containsKey('actor_id'), isFalse);
    expect(
      activity
          .toJson(forSync: true, accountId: 'other')
          .containsKey('actor_id'),
      isFalse,
    );
    expect(
      activity.toJson(forSync: true, accountId: 'owner')['actor_id'],
      'owner',
    );
    expect(activity.toJson()['actor_id'], 'owner');
  });
}
