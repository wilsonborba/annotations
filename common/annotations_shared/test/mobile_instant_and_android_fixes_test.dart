import 'dart:convert';
import 'dart:typed_data';

import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/annotations_service.dart';
import 'package:annotations_shared/domain/services/editor_files.dart';
import 'package:annotations_shared/domain/services/local_note_store.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/handlers/attachment_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:annotations_shared/presentation/frontend/widgets/instant/instant_page.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_screen.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/note_editor_page.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/workspace_page.dart';
import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

void main() {
  test('AttachmentHandler.pick reads bytes when XFile path is empty or content uri', () async {
    final files = _BytesOnlyFiles();
    final paper = PaperHandler(
      noteId: 'instant-attach',
      document: NoteDocument.fromJson({
        'page': {
          'width': 1000,
          'background': {'kind': 'blank'},
        },
        'items': <Object>[],
      }, schema: DocumentSchema('note-original', 1)),
      autosave: _MemorySave(files),
    );
    addTearDown(paper.dispose);

    final picked = fs.XFile.fromData(
      Uint8List.fromList(utf8.encode('hello,csv\n1,2\n')),
      path: 'content://docs/table.csv',
      name: 'table.csv',
      mimeType: 'text/csv',
    );
    final handler = AttachmentHandler(
      paper: paper,
      pickFiles: () async => [picked],
    );
    addTearDown(handler.dispose);

    await handler.pick();
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(files.importedBytesNames, ['table.csv']);
    expect(files.importedFilePaths, isEmpty);
    expect(paper.document.toJson()['items'], hasLength(1));
  });

  testWidgets('signed-out Android phone workspace opens Instant without login', (
    tester,
  ) async {
    final store = _MemoryStore();
    final workspace = LocalWorkspace(
      store: store,
      catalog: ProjectTagCatalog(),
      profile: PlatformProfile.phone,
    );
    final preferences = Preferences();
    addTearDown(preferences.dispose);

    final router = GoRouter(
      initialLocation: '/v1/write',
      routes: [
        GoRoute(
          path: '/v1/write',
          builder: (_, _) => const Scaffold(
            body: SingleChildScrollView(child: WorkspacePage()),
          ),
        ),
        GoRoute(
          path: '/v1/instant',
          builder: (_, _) => const Scaffold(
            body: SingleChildScrollView(
              child: InstantPage(backToWorkspace: true),
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      AppScope(
        preferences: preferences,
        service: AnnotationsService(),
        workspace: workspace,
        child: MaterialApp.router(
          theme: appTheme(Brightness.light),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('workspace-instant')), findsOneWidget);
    await tester.tap(find.byKey(const Key('workspace-instant')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('instant-back-notes')), findsOneWidget);
  });

  testWidgets('NoteEditorPage editor-project button creates and assigns a project', (
    tester,
  ) async {
    final store = _MemoryStore();
    final doc = NoteDocument.fromJson({
      'blocks': <Object>[],
    }, schema: DocumentSchema('note-typed', 1));
    await store.save(
      LocalNoteDraft(
        id: 'note-p1',
        schema: doc.schema,
        document: doc,
        title: 'Phone note',
      ),
    );
    final catalog = ProjectTagCatalog();
    final workspace = LocalWorkspace(
      store: store,
      catalog: catalog,
      profile: PlatformProfile.phone,
    );
    final preferences = Preferences();
    addTearDown(preferences.dispose);

    await tester.pumpWidget(
      AppScope(
        preferences: preferences,
        service: AnnotationsService(),
        workspace: workspace,
        child: MaterialApp(
          theme: appTheme(Brightness.light),
          home: const NoteEditorPage(noteId: 'note-p1'),
        ),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.byKey(const Key('editor-project')), findsOneWidget);
    await tester.tap(find.byKey(const Key('editor-project')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('new-project-name')),
      'Research',
    );
    await tester.tap(find.byKey(const Key('project-save')));
    await tester.pumpAndSettle();

    final projectId = catalog.projectForNote('note-p1');
    expect(projectId, isNotNull);
    expect(catalog.projects[projectId], 'Research');
  });

  testWidgets(
    'compactMobileOptions shows attach button on portrait and landscape phones without bottom overlap',
    (tester) async {
      for (final size in const [Size(360, 800), Size(800, 360)]) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);

        final preferences = Preferences();
        final files = _BytesOnlyFiles();
        final paper = PaperHandler(
          noteId: 'mobile-instant-test',
          document: NoteDocument.fromJson({
            'page': {
              'width': 1000,
              'background': {'kind': 'blank'},
            },
            'items': <Object>[],
          }, schema: DocumentSchema('note-original', 1)),
          autosave: _MemorySave(files),
        );
        addTearDown(paper.dispose);

        await tester.pumpWidget(
          AppScope(
            preferences: preferences,
            service: AnnotationsService(),
            child: MaterialApp(
              theme: appTheme(Brightness.light),
              home: Scaffold(
                body: PaperScreen(
                  handler: paper,
                  compactMobileOptions: true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('mobile-attach-file')), findsOneWidget);
        expect(find.byKey(const Key('mobile-options-screen')), findsOneWidget);
        expect(find.byType(PaperStatusPanel), findsNothing);
        expect(find.byKey(const Key('paper-toolbar')), findsNothing);
      }
    },
  );

  testWidgets(
    'PaperScreen lifts ViewLockButton and PaperStatusPanel above bottom-docked toolbar',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(900, 700);
      addTearDown(tester.view.reset);

      final preferences = Preferences();
      final files = _BytesOnlyFiles();
      final paper = PaperHandler(
        noteId: 'bottom-dock-test',
        document: NoteDocument.fromJson({
          'page': {
            'width': 1000,
            'background': {'kind': 'blank'},
          },
          'items': <Object>[],
        }, schema: DocumentSchema('note-original', 1)),
        autosave: _MemorySave(files),
      );
      addTearDown(paper.dispose);

      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: AnnotationsService(),
          child: MaterialApp(
            theme: appTheme(Brightness.light),
            home: Scaffold(body: PaperScreen(handler: paper)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('toolbar-position')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('toolbar-at-bottom')));
      await tester.pumpAndSettle();

      final toolbarTop = tester.getTopLeft(find.byKey(const Key('paper-toolbar'))).dy;
      final statusBottom = tester.getBottomRight(find.byType(PaperStatusPanel)).dy;
      final lockBottom = tester.getBottomLeft(find.byKey(const Key('view-lock'))).dy;
      expect(statusBottom, lessThanOrEqualTo(toolbarTop));
      expect(lockBottom, lessThanOrEqualTo(toolbarTop));
    },
  );
}

final class _BytesOnlyFiles implements EditorFiles {
  final importedBytesNames = <String>[];
  final importedFilePaths = <String>[];
  final _data = <String, Uint8List>{};
  final _meta = <String, LocalAttachment>{};

  @override
  Future<LocalAttachment?> attachment(String id) async => _meta[id];

  @override
  Future<void> discardAttachment(String id) async {
    _data.remove(id);
    _meta.remove(id);
  }

  @override
  Future<LocalAttachment> importBytes(
    Uint8List bytes, {
    required String name,
    required String type,
  }) async {
    importedBytesNames.add(name);
    final att = LocalAttachment(
      id: 'att-${importedBytesNames.length}',
      name: name,
      type: type,
      size: bytes.length,
      path: '',
    );
    _data[att.id] = bytes;
    _meta[att.id] = att;
    return att;
  }

  @override
  Future<LocalAttachment> importFile(
    String sourcePath, {
    required String type,
  }) async {
    importedFilePaths.add(sourcePath);
    throw UnsupportedError('Unexpected importFile call');
  }

  @override
  Future<Uint8List?> readAttachment(String id) async => _data[id];
}

final class _MemorySave implements PaperSaver {
  _MemorySave(this.files);

  @override
  final EditorFiles files;

  final _state = ValueNotifier<SaveState>(SaveState.saved);

  @override
  ValueNotifier<SaveState> get state => _state;

  @override
  void edited(LocalNoteDraft draft) {}

  @override
  Future<void> flush() async {}

  @override
  Future<void> retry() async {}

  @override
  void dispose() => _state.dispose();
}

final class _MemoryStore implements LocalNoteStore {
  final _notes = <String, LocalNote>{};

  @override
  Future<void> delete(String id) async => _notes.remove(id);

  @override
  Future<LocalNote?> load(String id) async => _notes[id];

  @override
  Future<List<LocalNote>> notes() async => _notes.values.toList();

  @override
  Future<void> purgeDeleted() async {}

  @override
  Future<LocalNote> save(LocalNoteDraft draft) async {
    final existing = _notes[draft.id];
    final note = LocalNote(
      id: draft.id,
      schema: draft.schema,
      document: draft.document,
      title: draft.title,
      revision: (existing?.revision ?? 0) + 1,
      createdAt: existing?.createdAt ?? DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
      syncState: LocalSyncState.local,
      accountId: draft.accountId,
    );
    _notes[draft.id] = note;
    return note;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
