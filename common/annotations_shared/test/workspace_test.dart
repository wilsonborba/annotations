import 'dart:io';

import 'package:annotations_shared/app.dart';
import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/core/strings.dart';
import 'package:annotations_shared/dal/local/sqlite_note_store.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:annotations_shared/presentation/frontend/handlers/workspace_handler.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/workspace_page.dart';
import 'package:asodya_ui/asodya_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design_goldens_test.dart' show loadAppFonts;
import 'fixtures.dart';

/// annotations#38 stage 4: the installed first start and writer workspace.

late Directory root;
late SqliteNoteStore store;

String t(String key) => translate(key, 'en');

LocalWorkspace workspace({
  PlatformProfile profile = PlatformProfile.fullWriter,
}) => LocalWorkspace(
  store: store,
  catalog: ProjectTagCatalog(),
  profile: profile,
);

Future<void> openApp(
  WidgetTester tester,
  LocalWorkspace ws, {
  bool introSeen = true,
  double width = 1300,
  String? location,
}) async {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  SharedPreferences.setMockInitialValues({});
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 1000);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    AnnotationsApp(
      key: UniqueKey(),
      trackingEnabled: false,
      service: fixtureService(),
      workspace: ws,
      introSeen: introSeen,
      initialLocation: location,
    ),
  );
  await settle(tester);
}

/// Lets the real SQLite store finish, then settles the frames.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }
}

String location(WidgetTester tester) => GoRouter.of(
  tester.element(find.byType(Navigator).last),
).state.uri.toString();

Future<LocalNote> saved(String id, String? title) => store.save(
  LocalNoteDraft(
    id: id,
    schema: DocumentSchema('note-typed', 1),
    document: NoteDocument.fromJson({
      'blocks': <Object>[],
    }, schema: DocumentSchema('note-typed', 1)),
    title: title,
  ),
);

Future<LocalNote> savedFor(String id, String? title, String? accountId) =>
    store.save(
      LocalNoteDraft(
        id: id,
        schema: DocumentSchema('note-typed', 1),
        document: NoteDocument.fromJson({
          'blocks': <Object>[],
        }, schema: DocumentSchema('note-typed', 1)),
        title: title,
        accountId: accountId,
      ),
    );

void main() {
  setUpAll(loadAppFonts);
  setUp(() async {
    root = await Directory.systemTemp.createTemp('workspace_');
    store = await SqliteNoteStore.open(root.path);
  });
  tearDown(() async {
    await store.close();
    await root.delete(recursive: true);
  });

  test(
    'linked transcription is one visible note while both sync records survive',
    () async {
      final originalSchema = DocumentSchema('note-original', 1);
      final original = await store.save(
        LocalNoteDraft(
          id: 'drawing',
          schema: originalSchema,
          document: NoteDocument.fromJson({
            'page': {
              'width': 1000,
              'background': {'kind': 'blank'},
            },
            'items': [],
          }, schema: originalSchema),
          accountId: 'owner',
          title: 'Practice',
        ),
      );
      final typedSchema = DocumentSchema('note-typed', 1);
      Future<void> typed(String id, String source, String owner) async {
        await store.save(
          LocalNoteDraft(
            id: id,
            schema: typedSchema,
            document: NoteDocument.fromJson({
              'blocks': [],
            }, schema: typedSchema),
            accountId: owner,
            title: 'Practice',
            transcriptionSourceNoteId: source,
          ),
        );
      }

      await typed('accepted', original.id, 'owner');
      await typed('orphan', 'missing-source', 'owner');
      await typed('same-title', 'different-source', 'owner');
      await typed('different-owner', original.id, 'other');
      final ws = workspace();
      expect(
        (await ws.notes(accountId: 'owner')).map((n) => n.id),
        unorderedEquals(['drawing', 'orphan', 'same-title']),
      );
      expect(
        (await store.notes()).map((n) => n.id),
        containsAll([
          'drawing',
          'accepted',
          'orphan',
          'same-title',
          'different-owner',
        ]),
      );
      final linked = await ws.representations(original, 'owner');
      expect(linked.original?.id, 'drawing');
      expect(linked.typed?.id, 'accepted');
      expect((await ws.syncTarget(original, 'owner'))?.id, 'accepted');
      final child = (await store.load('accepted'))!;
      expect(
        (await ws.representations(child, 'owner')).original?.id,
        'drawing',
      );
      final orphan = (await store.load('orphan'))!;
      expect((await ws.representations(orphan, 'owner')).original, isNull);
      expect((await ws.representations(orphan, 'owner')).typed?.id, 'orphan');
      expect((await ws.notes(accountId: 'other')).map((n) => n.id), [
        'different-owner',
      ]);
      ws.catalog.createLocalProject(
        'legacy-child',
        'Legacy typed organization',
      );
      ws.catalog.assignNoteToProject('accepted', 'legacy-child');
      ws.catalog.addTag('accepted', 'legacy-typed-tag');
      expect(
        (await ws.notes(
          accountId: 'owner',
          projectId: 'legacy-child',
        )).map((n) => n.id),
        ['drawing'],
      );
      expect(
        (await ws.notes(
          accountId: 'owner',
          tag: 'legacy-typed-tag',
        )).map((n) => n.id),
        ['drawing'],
      );
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await typed('accepted', original.id, 'owner');
      final logical = await ws.notes(accountId: 'owner');
      expect(logical.first.id, 'drawing');
      expect(
        logical.first.updatedAt,
        (await store.load('accepted'))!.updatedAt,
      );
      ws.catalog.createLocalProject('p', 'Practice');
      ws.catalog.assignNoteToProject('drawing', 'p');
      expect(
        (await ws.notes(accountId: 'owner', projectId: 'p')).map((n) => n.id),
        ['drawing'],
      );
      await typed('legacy-copy', original.id, 'owner');
      expect(
        (await ws.syncTarget(original, 'owner'))?.id,
        'drawing',
        reason: 'Ambiguous legacy children remain independently recoverable',
      );
      expect(
        (await ws.notes(accountId: 'owner')).map((n) => n.id),
        containsAll(['drawing', 'accepted', 'legacy-copy']),
      );
      expect(
        (await ws.representations(
          (await store.load('accepted'))!,
          'owner',
        )).typed?.id,
        'accepted',
      );
    },
  );

  test(
    'syncTarget falls back to Original when unsynced Typed companion is stale',
    () async {
      final originalSchema = DocumentSchema('note-original', 1);
      final typedSchema = DocumentSchema('note-typed', 1);
      var source = await store.save(
        LocalNoteDraft(
          id: 'orig-0909',
          schema: originalSchema,
          document: NoteDocument.fromJson({
            'page': {
              'width': 1000,
              'background': {'kind': 'blank'},
            },
            'items': [],
          }, schema: originalSchema),
          accountId: 'owner',
          title: 'test-0909',
        ),
      );
      for (var i = 0; i < 30; i++) {
        source = await store.save(
          LocalNoteDraft(
            id: source.id,
            schema: originalSchema,
            document: source.document,
            accountId: 'owner',
            title: 'test-0909',
          ),
        );
      }
      await store.setSync(
        source.id,
        state: LocalSyncState.changed,
        accountId: 'owner',
        serverNoteId: 'srv-0909',
        serverOriginalRevisionId: 'srv-rev-30',
      );
      source = (await store.load(source.id))!;
      expect(source.revision, 31);
      expect(source.serverOriginalRevisionId, 'srv-rev-30');

      await store.save(
        LocalNoteDraft(
          id: 'typed-0909',
          schema: typedSchema,
          document: NoteDocument.fromJson({
            'blocks': <Object>[],
          }, schema: typedSchema),
          accountId: 'owner',
          title: 'test-0909',
          transcriptionSourceNoteId: source.id,
          transcriptionSourceRevisionId: 'srv-rev-30',
          transcriptionSourceLocalRevision: 28,
        ),
      );

      final ws = workspace();
      expect(
        (await ws.syncTarget(source, 'owner'))?.id,
        'orig-0909',
        reason: 'Stale local Typed revision 28 must not block Original sync',
      );

      // Matching local revision but stale server revision also falls back.
      await store.save(
        LocalNoteDraft(
          id: 'typed-0909',
          schema: typedSchema,
          document: NoteDocument.fromJson({
            'blocks': <Object>[],
          }, schema: typedSchema),
          accountId: 'owner',
          title: 'test-0909',
          transcriptionSourceNoteId: source.id,
          transcriptionSourceRevisionId: 'srv-rev-25',
          transcriptionSourceLocalRevision: 31,
        ),
      );
      expect(
        (await ws.syncTarget(source, 'owner'))?.id,
        'orig-0909',
        reason: 'Stale server revision id must fall back to Original sync',
      );

      // Current local and server revisions still select the unsynced Typed child.
      await store.save(
        LocalNoteDraft(
          id: 'typed-0909',
          schema: typedSchema,
          document: NoteDocument.fromJson({
            'blocks': <Object>[],
          }, schema: typedSchema),
          accountId: 'owner',
          title: 'test-0909',
          transcriptionSourceNoteId: source.id,
          transcriptionSourceRevisionId: 'srv-rev-30',
          transcriptionSourceLocalRevision: 31,
        ),
      );
      expect((await ws.syncTarget(source, 'owner'))?.id, 'typed-0909');
    },
  );

  testWidgets(
    'one row opens linked Original and Typed with explicit switches',
    (tester) async {
      final schema = DocumentSchema('note-original', 1);
      await store.save(
        LocalNoteDraft(
          id: 'linked-original',
          schema: schema,
          document: NoteDocument.fromJson({
            'page': {
              'width': 1000,
              'background': {'kind': 'blank'},
            },
            'items': [],
          }, schema: schema),
          title: 'One logical note',
        ),
      );
      final typedSchema = DocumentSchema('note-typed', 1);
      await store.save(
        LocalNoteDraft(
          id: 'linked-typed',
          schema: typedSchema,
          document: NoteDocument.fromJson({
            'blocks': [
              {
                'id': 'p',
                'kind': 'paragraph',
                'spans': [
                  {'text': 'Formal transcript remains editable'},
                ],
              },
            ],
          }, schema: typedSchema),
          title: 'One logical note',
          transcriptionSourceNoteId: 'linked-original',
        ),
      );
      final ws = workspace();
      await openApp(tester, ws, location: '/v1/write/linked-original');
      expect(find.byKey(const Key('editor-view-original')), findsOneWidget);
      expect(find.byKey(const Key('editor-view-typed')), findsOneWidget);
      await tester.tap(find.byKey(const Key('editor-view-typed')));
      await settle(tester);
      expect(location(tester), '/v1/write/linked-typed');
      expect(ws.isOpen('linked-original'), isFalse);
      expect(ws.isOpen('linked-typed'), isTrue);
      await tester.tap(find.byKey(const Key('editor-view-original')));
      await settle(tester);
      expect(location(tester), '/v1/write/linked-original');
      expect(ws.isOpen('linked-original'), isTrue);
      expect(ws.isOpen('linked-typed'), isFalse);
      await tester.tap(find.byKey(const Key('editor-back')));
      await settle(tester);
      expect(find.text('One logical note'), findsOneWidget);
      expect(await store.load('linked-typed'), isNotNull);
    },
  );

  test('workspace and deep-link reads are isolated by account', () async {
    await savedFor('a', 'Account A', 'account-a');
    await savedFor('b', 'Account B', 'account-b');
    await savedFor('guest', 'Guest', null);
    final ws = workspace();
    ws.catalog.createLocalProject('project-a', 'Private A project');
    ws.catalog.assignNoteToProject('a', 'project-a');
    ws.catalog.addTag('a', 'private-a-tag');
    ws.catalog.createLocalProject('project-b', 'Private B project');
    ws.catalog.assignNoteToProject('b', 'project-b');
    ws.catalog.addTag('b', 'private-b-tag');

    expect(
      (await ws.notes(accountId: 'account-a')).map((note) => note.id),
      containsAll(['a', 'guest']),
    );
    expect(
      (await ws.notes(accountId: 'account-a')).map((note) => note.id),
      isNot(contains('b')),
    );
    expect(await ws.loadNoteForAccount('b', 'account-a'), isNull);
    expect(await ws.loadNoteForAccount('guest', null), isNotNull);
    expect(await ws.loadNoteForAccount('a', null), isNull);
    final accountA = await ws.notes(accountId: 'account-a');
    expect(ws.catalog.projectsForNotes(accountA), {
      'project-a': 'Private A project',
    });
    expect(ws.catalog.tagsForNotes(accountA), ['private-a-tag']);
  });

  testWidgets('first start: at most three intro screens, legal gate, then Notes', (
    tester,
  ) async {
    await openApp(tester, workspace(), introSeen: false);
    expect(location(tester), '/v1/welcome');
    var screens = 1;
    while (find.text(t('introStart')).evaluate().isEmpty) {
      await tester.tap(find.byKey(const Key('intro-next')));
      await tester.pumpAndSettle();
      screens++;
    }
    expect(screens, lessThanOrEqualTo(3));
    // Legal consent gate blocks finishing until Privacy and Terms are accepted.
    await tester.tap(find.byKey(const Key('intro-next')));
    await tester.pumpAndSettle();
    expect(location(tester), '/v1/welcome');
    expect(find.byKey(const Key('intro-legal-error')), findsOneWidget);

    await tester.tap(find.byKey(const Key('intro-legal-checkbox')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('intro-next')));
    await settle(tester);
    expect(location(tester), '/v1/write');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('annotations.intro_seen'), isTrue);
    expect(prefs.getString('domain.legal::anon_acknowledged'), 'true');
    expect(prefs.getString('domain.legal::consent_record'), isNotNull);
  });

  testWidgets('Skip leaves the intro after legal consent is accepted', (
    tester,
  ) async {
    await openApp(tester, workspace(), introSeen: false);
    await tester.tap(find.byKey(const Key('intro-skip')));
    await tester.pumpAndSettle();
    expect(location(tester), '/v1/welcome');
    expect(find.byKey(const Key('intro-legal-error')), findsOneWidget);

    await tester.tap(find.byKey(const Key('intro-legal-checkbox')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('intro-skip')));
    await settle(tester);
    expect(location(tester), '/v1/write');
  });

  testWidgets('installed start opens Notes with no browser landing', (
    tester,
  ) async {
    await openApp(tester, workspace());
    expect(location(tester), '/v1/write');
    expect(find.byKey(const Key('writer-bar')), findsOneWidget);
    expect(find.byKey(const Key('tab-tabOverview')), findsNothing);
    expect(find.byKey(const Key('workspace-empty')), findsOneWidget);
  });

  testWidgets('New note opens the editor; the list shows Untitled note', (
    tester,
  ) async {
    await openApp(tester, workspace());
    await tester.tap(find.byKey(const Key('workspace-new')));
    await settle(tester);
    expect(location(tester), startsWith('/v1/write/'));
    expect(find.byKey(const Key('editor-back')), findsOneWidget);
    await tester.tap(find.byKey(const Key('editor-back')));
    await settle(tester);
    expect(find.text(t('untitledNote')), findsOneWidget);
    expect(find.text(t('stateLocal')), findsOneWidget);
  });

  testWidgets('an open editor holds its note against a cloud pull and '
      'releases it when it closes (#85)', (tester) async {
    final ws = workspace();
    await openApp(tester, ws);
    await tester.tap(find.byKey(const Key('workspace-new')));
    await settle(tester);
    final id = location(tester).substring('/v1/write/'.length);
    expect(ws.isOpen(id), isTrue);
    await tester.tap(find.byKey(const Key('editor-back')));
    await settle(tester);
    expect(ws.isOpen(id), isFalse);
  });

  test('holds of one note count; the last release frees it', () {
    final ws = workspace();
    ws.hold('n');
    ws.hold('n');
    ws.release('n');
    expect(ws.isOpen('n'), isTrue);
    ws.release('n');
    expect(ws.isOpen('n'), isFalse);
    ws.release('n');
    expect(ws.isOpen('n'), isFalse);
  });

  test('phones and full writers create paper notes', () async {
    for (final (profile, family) in [
      (PlatformProfile.phone, 'note-original'),
      (PlatformProfile.fullWriter, 'note-original'),
    ]) {
      final id = await workspace(profile: profile).createNote();
      final note = (await store.load(id))!;
      expect(note.schema.name, family);
      expect(note.title, isNull);
    }
  });

  testWidgets('each note shows its sync state', (tester) async {
    await tester.runAsync(() async {
      await saved('a', 'Local');
      await saved('b', 'Synced');
      await store.setSync('b', state: LocalSyncState.synced, accountId: null);
      await saved('c', 'Changed');
      await store.setSync('c', state: LocalSyncState.synced, accountId: null);
      await saved('c', 'Changed');
    });
    await openApp(tester, workspace());
    Finder state(String id, String key) => find.descendant(
      of: find.byKey(Key('state-$id')),
      matching: find.text(t(key)),
    );
    expect(state('a', 'stateLocal'), findsOneWidget);
    expect(state('b', 'stateSynced'), findsOneWidget);
    expect(state('c', 'stateChanged'), findsOneWidget);
  });

  testWidgets(
    'dirty note title and actions remain usable at 320dp in EN and PT',
    (tester) async {
      const title = 'Provenance cross-device acceptance with a long note title';
      await tester.runAsync(() async {
        await store.save(
          LocalNoteDraft(
            id: 'narrow-dirty',
            title: title,
            schema: DocumentSchema('note-typed', 1),
            document: NoteDocument.fromJson({
              'blocks': [
                {
                  'id': 'edited',
                  'kind': 'paragraph',
                  'spans': [
                    {'text': 'Actual content changed after the cloud save'},
                  ],
                },
              ],
            }, schema: DocumentSchema('note-typed', 1)),
          ),
        );
        await store.setSync(
          'narrow-dirty',
          state: LocalSyncState.synced,
          accountId: null,
        );
        await saved('narrow-dirty', title);
      });
      for (final locale in ['en', 'pt-BR']) {
        await openApp(tester, workspace(), width: 320);
        if (locale == 'pt-BR') {
          await tester.tap(find.byKey(const Key('writer-menu-button')));
          await settle(tester);
          await tester.tap(find.byKey(AsodyaLanguageSelector.segmentKey('pt')));
          await settle(tester);
          Navigator.of(
            tester.element(find.byKey(const Key('writer-mobile-drawer'))),
          ).pop();
          await settle(tester);
        }
        final row = find.byKey(const Key('note-narrow-dirty'));
        final actions = find.byKey(const Key('actions-narrow-dirty'));
        await tester.ensureVisible(actions);
        await settle(tester);
        expect(tester.takeException(), isNull);
        expect(tester.getSize(find.text(title)).width, greaterThan(180));
        expect(tester.getSize(row).height, lessThan(220));
        expect(find.text(translate('stateChanged', locale)), findsOneWidget);
        final target = tester.getRect(actions);
        expect(target.width, greaterThanOrEqualTo(48));
        expect(target.height, greaterThanOrEqualTo(48));
        expect(target.left, greaterThanOrEqualTo(0));
        expect(target.right, lessThanOrEqualTo(320));
        await tester.tap(actions);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('export-narrow-dirty')), findsOneWidget);
      }
    },
  );

  testWidgets('filters by project and by tag', (tester) async {
    final ws = workspace();
    await tester.runAsync(() async {
      await saved('a', 'Biology');
      await saved('b', 'History');
    });
    ws.catalog.createLocalProject('p1', 'School');
    ws.catalog.assignNoteToProject('a', 'p1');
    ws.catalog.addTag('b', 'exam');
    await openApp(tester, ws);
    expect(find.text('Biology'), findsOneWidget);
    expect(find.text('History'), findsOneWidget);
    await tester.tap(find.byKey(const Key('filter-project')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-p1')));
    await settle(tester);
    expect(find.text('Biology'), findsOneWidget);
    expect(find.text('History'), findsNothing);
    await tester.tap(find.byKey(const Key('filter-project')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-all')).last);
    await settle(tester);
    await tester.tap(find.byKey(const Key('filter-tag')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-exam')));
    await settle(tester);
    expect(find.text('Biology'), findsNothing);
    expect(find.text('History'), findsOneWidget);
  });

  testWidgets('remove from this device asks first', (tester) async {
    await tester.runAsync(() => saved('a', 'Keep me'));
    await openApp(tester, workspace());
    Future<void> remove(String button) async {
      await tester.tap(find.byKey(const Key('actions-a')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('remove-a')));
      await tester.pumpAndSettle();
      expect(find.text(t('removeFromDeviceText')), findsOneWidget);
      await tester.tap(find.byKey(Key(button)));
      await settle(tester);
    }

    await remove('remove-cancel');
    expect(find.text('Keep me'), findsOneWidget);
    await remove('remove-confirm');
    expect(find.text('Keep me'), findsNothing);
    expect(await tester.runAsync(() => store.load('a')), isNull);
  });

  testWidgets('a backup exports to a file and restores as a note', (
    tester,
  ) async {
    await tester.runAsync(() => saved('a', 'Backed up'));
    final file = '${root.path}/backup.json';
    final handler = WorkspaceHandler(
      workspace(),
      saveLocation: (_) async => file,
      openBackup: () async => file,
    );
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.runAsync(handler.load);
    final note = handler.notes!.single;
    expect(await tester.runAsync(() => handler.exportBackup(note)), isTrue);
    expect(File(file).existsSync(), isTrue);
    expect(await tester.runAsync(handler.restoreBackup), isTrue);
    expect(handler.notes, hasLength(2));
    expect(handler.notes!.map((n) => n.title), everyElement('Backed up'));
    // A cancelled picker changes nothing.
    final cancelled = WorkspaceHandler(
      workspace(),
      saveLocation: (_) async => null,
      openBackup: () async => null,
    );
    expect(await tester.runAsync(() => cancelled.exportBackup(note)), isFalse);
    expect(await tester.runAsync(cancelled.restoreBackup), isFalse);
    expect(WorkspacePage, isNotNull);
  });

  testWidgets('a note gets a new project and a tag from its menu', (
    tester,
  ) async {
    final ws = workspace();
    await tester.runAsync(() => saved('a', 'Biology'));
    await openApp(tester, ws);
    await tester.tap(find.byKey(const Key('actions-a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('project-a')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('new-project-name')), 'School');
    await tester.tap(find.byKey(const Key('project-save')));
    await settle(tester);
    expect(ws.catalog.projects.values, ['School']);
    expect(ws.catalog.projectForNote('a'), isNotNull);
    // The same name again is refused, not duplicated.
    await tester.tap(find.byKey(const Key('actions-a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('project-a')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('new-project-name')), 'school');
    await tester.tap(find.byKey(const Key('project-save')));
    await tester.pumpAndSettle();
    expect(find.text(t('projectExists')), findsOneWidget);
    expect(ws.catalog.projects, hasLength(1));
    await tester.tap(find.text(t('cancel')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('actions-a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('tag-a')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('tag-name')), 'Exam');
    await tester.tap(find.byKey(const Key('tag-save')));
    await settle(tester);
    expect(ws.catalog.tagsForNote('a'), {'exam'});
    expect(find.textContaining('School'), findsWidgets);
    expect(find.textContaining('#exam'), findsOneWidget);
  });

  test(
    'WorkspaceHandler slices pages, resets on filter, and clamps after delete',
    () async {
      final ws = workspace();
      final handler = WorkspaceHandler(ws)..setPageSize(12);
      for (var i = 1; i <= 25; i++) {
        await saved('note-$i', 'Note $i');
      }
      await handler.load();
      expect(handler.totalNotes, 25);
      expect(handler.totalPages, 3);
      expect(handler.currentPage, 1);
      expect(handler.pageNotes, hasLength(12));
      expect(handler.rangeStart, 1);
      expect(handler.rangeEnd, 12);

      handler.setPage(3);
      expect(handler.currentPage, 3);
      expect(handler.pageNotes, hasLength(1));
      expect(handler.rangeStart, 25);
      expect(handler.rangeEnd, 25);

      // Deleting the sole note on page 3 clamps back to page 2.
      final last = handler.pageNotes!.first;
      await handler.removeFromDevice(last);
      expect(handler.totalNotes, 24);
      expect(handler.totalPages, 2);
      expect(handler.currentPage, 2);

      // Filtering resets page back to 1.
      handler.filter(tag: 'exam');
      expect(handler.currentPage, 1);
    },
  );

  testWidgets(
    'WorkspacePage paginates 12 notes per page on desktop and 10 on phone',
    (tester) async {
      for (var i = 1; i <= 25; i++) {
        await saved('n-${i.toString().padLeft(2, '0')}', 'Paginated $i');
      }

      await openApp(tester, workspace(), width: 1280);
      expect(find.byKey(const Key('workspace-pagination')), findsOneWidget);
      expect(find.text('Showing 1-12 of 25'), findsOneWidget);
      expect(find.byKey(const Key('workspace-page-1')), findsOneWidget);
      expect(find.byKey(const Key('workspace-page-2')), findsOneWidget);
      expect(find.byKey(const Key('workspace-page-3')), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('workspace-page-next')));
      await tester.tap(find.byKey(const Key('workspace-page-next')));
      await settle(tester);
      expect(find.text('Showing 13-24 of 25'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('workspace-page-3')));
      await tester.tap(find.byKey(const Key('workspace-page-3')));
      await settle(tester);
      expect(find.text('Showing 25-25 of 25'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Phone width uses 10 items per page.
      await openApp(tester, workspace(), width: 390);
      expect(find.byKey(const Key('workspace-pagination')), findsOneWidget);
      expect(find.text('1 / 3 (1-10 of 25)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'phone WorkspacePage shows clean header overflow and burger drawer controls',
    (tester) async {
      await saved('m1', 'Mobile Note');
      await openApp(tester, workspace(), width: 390);

      // Clean mobile top bar: burger menu right, no inline language/theme buttons.
      expect(find.byKey(const Key('writer-menu-button')), findsOneWidget);
      expect(find.byKey(AsodyaLanguageSelector.buttonKey), findsNothing);
      expect(find.byKey(const Key('theme-toggle')), findsNothing);

      // Single primary CTA + compact overflow menu in WorkspacePage header.
      expect(find.byKey(const Key('workspace-new')), findsOneWidget);
      expect(find.byKey(const Key('workspace-more-actions')), findsOneWidget);

      // Opening the mobile burger drawer reveals theme and EN/PT/TH language switcher.
      await tester.tap(find.byKey(const Key('writer-menu-button')));
      await settle(tester);
      expect(find.byKey(const Key('writer-mobile-drawer')), findsOneWidget);
      expect(find.byKey(AsodyaLanguageSelector.segmentKey('en')), findsOneWidget);
      expect(find.byKey(AsodyaLanguageSelector.segmentKey('pt')), findsOneWidget);
      expect(find.byKey(AsodyaLanguageSelector.segmentKey('th')), findsOneWidget);
      expect(find.byKey(const Key('theme-toggle')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
