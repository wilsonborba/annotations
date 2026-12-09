// Earlier builds bound local data to the integer gateway `id`. The account is
// now the user UUID (`x-uuid`, `user_uuid_id`), and the account check moves
// the local data once. These tests use the real stores.
import 'dart:io';
import 'dart:typed_data';

import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/dal/local/sqlite_note_store.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:annotations_shared/domain/services/transcription_draft_service.dart';
import 'package:annotations_shared/domain/services/transcription_run_service.dart';
import 'package:flutter_test/flutter_test.dart';

const legacy = '42';
const uuid = '3f0d6a52-1c2b-4c8e-9b8a-6f1e2d3c4b5a';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('account_rebind_');
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test(
    'notes and server files of the integer id move to the user UUID',
    () async {
      final store = await SqliteNoteStore.open('${root.path}/notes');
      addTearDown(store.close);
      final workspace = LocalWorkspace(
        store: store,
        catalog: ProjectTagCatalog(),
        profile: PlatformProfile.phone,
      );
      final mine = await workspace.createNote();
      final other = await workspace.createNote();
      final guest = await workspace.createNote();
      await store.setSync(
        mine,
        state: LocalSyncState.synced,
        accountId: legacy,
      );
      await store.setSync(
        other,
        state: LocalSyncState.synced,
        accountId: 'other',
      );
      final moved = await store.importBytes(
        Uint8List.fromList([1]),
        name: 'a.png',
        type: 'image/png',
      );
      final both = await store.importBytes(
        Uint8List.fromList([2]),
        name: 'b.png',
        type: 'image/png',
      );
      await store.rememberServerFile(
        moved.id,
        accountId: legacy,
        serverFileId: 'srv-moved',
      );
      await store.rememberServerFile(
        both.id,
        accountId: legacy,
        serverFileId: 'srv-old',
      );
      await store.rememberServerFile(
        both.id,
        accountId: uuid,
        serverFileId: 'srv-new',
      );
      // Before the move, the UUID account does not see the note.
      expect((await workspace.notes(accountId: uuid)).map((n) => n.id), [
        guest,
      ]);

      for (var run = 0; run < 2; run++) {
        await store.rebindAccount(legacy, uuid);
        expect((await store.load(mine))!.accountId, uuid);
        expect((await store.load(other))!.accountId, 'other');
        expect((await store.load(guest))!.accountId, isNull);
        expect(
          await store.serverFileFor(moved.id, accountId: uuid),
          'srv-moved',
        );
        expect(await store.serverFileFor(both.id, accountId: uuid), 'srv-new');
        expect(await store.serverFileFor(moved.id, accountId: legacy), isNull);
        expect(await store.serverFileFor(both.id, accountId: legacy), isNull);
      }
      expect(
        (await workspace.notes(accountId: uuid)).map((n) => n.id).toSet(),
        {mine, guest},
      );
    },
  );

  test(
    'saved transcription drafts move, and a draft of the UUID stays',
    () async {
      final file = File('${root.path}/drafts.json');
      final drafts = TranscriptionDraftService(persistenceFile: file);
      drafts.saveDraft(
        noteId: 'n1',
        sourceRevision: 1,
        passages: const [],
        accountId: legacy,
        runId: 'run-old',
      );
      drafts.saveDraft(
        noteId: 'n2',
        sourceRevision: 1,
        passages: const [],
        accountId: legacy,
        runId: 'run-kept',
      );
      drafts.saveDraft(
        noteId: 'n2',
        sourceRevision: 1,
        passages: const [],
        accountId: uuid,
        runId: 'run-new',
      );

      await drafts.rebindAccount(legacy, uuid);
      await drafts.rebindAccount(legacy, uuid);

      final reopened = TranscriptionDraftService(persistenceFile: file);
      expect(reopened.reopenDraft('n1', accountId: uuid)?.runId, 'run-old');
      expect(reopened.reopenDraft('n1', accountId: uuid)?.accountId, uuid);
      expect(reopened.reopenDraft('n1', accountId: legacy), isNull);
      // The UUID already had a draft for n2: both drafts stay unchanged.
      expect(reopened.reopenDraft('n2', accountId: uuid)?.runId, 'run-new');
      expect(reopened.reopenDraft('n2', accountId: legacy)?.runId, 'run-kept');
    },
  );

  test('queued transcription results and feedback move to the UUID', () async {
    final results = FilePendingTranscriptionResults(
      File('${root.path}/pending_results.json'),
    );
    final feedback = FilePendingTranscriptionFeedbackStore(
      File('${root.path}/pending_feedback.json'),
    );
    PendingTranscriptionResult result(String account, String event) =>
        PendingTranscriptionResult(
          accountId: account,
          runId: 'run',
          eventId: event,
          body: {'event': event},
        );
    PendingTranscriptionFeedback note(String account, String event) =>
        PendingTranscriptionFeedback(
          accountId: account,
          runId: 'run',
          eventId: event,
          body: {'event': event},
        );
    await results.save(result(legacy, 'e1'));
    await results.save(result(legacy, 'e2'));
    await results.save(result(uuid, 'e2'));
    await results.save(result('other', 'e3'));
    await feedback.save(note(legacy, 'f1'));
    await feedback.save(note('other', 'f2'));

    await results.rebindAccount(legacy, uuid);
    await feedback.rebindAccount(legacy, uuid);
    await results.rebindAccount(legacy, uuid);

    final saved = {
      for (final r in await results.loadAll()) '${r.accountId}/${r.eventId}',
    };
    expect(saved, {'$uuid/e1', '$legacy/e2', '$uuid/e2', 'other/e3'});
    final notes = {
      for (final f in await feedback.loadAll()) '${f.accountId}/${f.eventId}',
    };
    expect(notes, {'$uuid/f1', 'other/f2'});
  });
}
