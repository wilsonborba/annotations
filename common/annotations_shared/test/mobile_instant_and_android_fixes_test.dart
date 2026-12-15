import 'dart:async';
import 'dart:io' show Directory, File;
import 'dart:convert';
import 'dart:typed_data';

import 'package:annotations_shared/core/paper_settings.dart';
import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/dal/remote/reports_api_adapter.dart';
import 'package:annotations_shared/domain/services/linux_app_updater.dart';
import 'package:annotations_shared/presentation/frontend/handlers/draw_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/selection_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/text_handler.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/annotations_service.dart';
import 'package:annotations_shared/domain/services/editor_files.dart';
import 'package:annotations_shared/domain/services/local_note_store.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:annotations_shared/domain/services/object_selection.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/domain/services/reports_embed_source.dart';
import 'package:annotations_shared/domain/services/task_card_service.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/attachment_layer.dart';
import 'package:annotations_shared/presentation/frontend/components/reports_search_dialog.dart';
import 'package:annotations_shared/presentation/frontend/components/controls.dart'
    show AppToast;
import 'package:annotations_shared/presentation/frontend/components/icons.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/task_card_picker.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/domain/services/card_content.dart'
    show normalizeWebLinkInput, webLink;
import 'package:annotations_shared/presentation/frontend/components/text_tools.dart';
import 'package:annotations_shared/presentation/frontend/handlers/attachment_cache.dart';
import 'package:annotations_shared/presentation/frontend/handlers/attachment_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_layers.dart';
import 'package:annotations_shared/presentation/frontend/widgets/instant/instant_page.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_screen.dart';
import 'package:annotations_shared/presentation/frontend/widgets/typed/note_screen.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/note_editor_page.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/workspace_page.dart';
import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test(
    'AttachmentHandler.pick reads bytes when XFile path is empty or content uri',
    () async {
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
    },
  );

  testWidgets(
    'signed-out Android phone workspace opens Instant without login',
    (tester) async {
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
    },
  );

  testWidgets(
    'NoteEditorPage editor-project button creates and assigns a project',
    (tester) async {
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

      expect(find.byKey(const Key('editor-more')), findsOneWidget);
      await tester.tap(find.byKey(const Key('editor-more')));
      await tester.pumpAndSettle();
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
    },
  );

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
                body: PaperScreen(handler: paper, compactMobileOptions: true),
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

      final toolbarTop = tester
          .getTopLeft(find.byKey(const Key('paper-toolbar')))
          .dy;
      final statusBottom = tester
          .getBottomRight(find.byType(PaperStatusPanel))
          .dy;
      final lockBottom = tester
          .getBottomLeft(find.byKey(const Key('view-lock')))
          .dy;
      expect(statusBottom, lessThanOrEqualTo(toolbarTop));
      expect(lockBottom, lessThanOrEqualTo(toolbarTop));
    },
  );

  testWidgets(
    'Phone NoteScreen excludes handwriting while keeping Reports and Tasks available',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.reset);

      final preferences = Preferences();
      final files = _BytesOnlyFiles();
      final paper = PaperHandler(
        noteId: 'phone-paper-no-draw',
        document: NoteDocument.fromJson({
          'page': {
            'width': 1000,
            'background': {'kind': 'ruled', 'spacing': 32, 'visibility': 0.5},
          },
          'items': <Object>[],
        }, schema: DocumentSchema('note-original', 1)),
        autosave: _MemorySave(files),
      );
      addTearDown(paper.dispose);

      var reportCalls = 0;
      var taskCalls = 0;
      var chartCalls = 0;
      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: AnnotationsService(),
          child: MaterialApp(
            theme: appTheme(Brightness.light),
            home: Scaffold(
              body: NoteScreen(
                handler: paper,
                profile: PlatformProfile.phone,
                onAddReport: (_, _, _) async => reportCalls++,
                onAddTaskCard: (_, _, _) async => taskCalls++,
                onCreateReport: (_, _, _) async => chartCalls++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Handwriting mode toggle is excluded on phone.
      expect(find.byKey(const Key('mobile-mode-toggle')), findsNothing);
      final stylus = await tester.startGesture(
        const Offset(180, 320),
        kind: PointerDeviceKind.stylus,
      );
      await stylus.moveBy(const Offset(60, 20));
      await stylus.up();
      await tester.pumpAndSettle();
      expect(paper.document.toJson()['items'], isEmpty);

      // Reports, Tasks, and Charts are reachable from the compact bar Add menu.
      await tester.tap(find.byKey(const Key('add-menu')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('add-reports-embed')), findsOneWidget);
      expect(find.byKey(const Key('add-task-card')), findsOneWidget);
      expect(find.byKey(const Key('create-reports-chart')), findsOneWidget);

      await tester.tap(find.byKey(const Key('add-reports-embed')));
      await tester.pumpAndSettle();
      expect(reportCalls, 1);

      // Options screen hides Draw mode & Finger drawing while keeping Add options.
      await tester.tap(find.byKey(const Key('mobile-options-screen')));
      await tester.pumpAndSettle();
      expect(find.text('Finger drawing'), findsNothing);
      expect(find.text('Draw tools'), findsNothing);
      expect(find.byKey(const Key('mobile-opt-add-file')), findsOneWidget);
      await tester.tap(find.byKey(const Key('mobile-options-close')));
      await tester.pumpAndSettle();
      expect(taskCalls, 0);
      expect(chartCalls, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Phone Report and Task dialogs render without overflow on 360x640 screens',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.reset);

      final preferences = Preferences();
      late BuildContext hostContext;
      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: AnnotationsService(),
          child: MaterialApp(
            theme: appTheme(Brightness.light),
            home: Builder(
              builder: (context) {
                hostContext = context;
                return const Scaffold(body: SizedBox.shrink());
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      unawaited(
        showTaskCardPicker(
          hostContext,
          tasks: const [
            TaskSummary(
              taskId: 't1',
              title: 'Prepare concise weekly status summary on phone',
              completed: false,
            ),
          ],
          createTask:
              ({
                required title,
                description,
                dueDate,
                required completed,
              }) async =>
                  TaskSummary(taskId: 't2', title: title, completed: completed),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('task-choice-t1')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const Key('task-create-open')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('task-create-title')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();

      unawaited(
        showReportsSearchDialog(
          hostContext,
          source: ReportsEmbedSource(
            api: ReportsApiAdapter(
              headersProvider: ({required mutation}) async => const {},
              client: MockClient((_) async => http.Response('{}', 200)),
            ),
          ),
          project: 'study-project',
          language: 'en',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reports-search-query')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'normalizeWebLinkInput, invalid link validation, and revealRect scrolling work',
    (tester) async {
      expect(webLink('example.org'), isNull);
      expect(
        normalizeWebLinkInput('example.org/notes'),
        'https://example.org/notes',
      );
      expect(normalizeWebLinkInput('ftp://example.org'), isNull);
      expect(normalizeWebLinkInput('not a url'), isNull);

      final preferences = Preferences();
      addTearDown(preferences.dispose);
      String? dialogResult;
      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: AnnotationsService(),
          child: MaterialApp(
            theme: appTheme(Brightness.light),
            home: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  dialogResult = await askLink(context);
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('link-field')), 'not a link');
      await tester.tap(find.byKey(const Key('link-save')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('link-dialog')), findsOneWidget);
      expect(
        find.text('Enter a valid web address (e.g. https://example.com).'),
        findsOneWidget,
      );

      await tester.enterText(find.byKey(const Key('link-field')), 'asodya.com');
      await tester.tap(find.byKey(const Key('link-save')));
      await tester.pumpAndSettle();
      expect(dialogResult, 'https://asodya.com');
      expect(find.byKey(const Key('link-dialog')), findsNothing);

      final files = _BytesOnlyFiles();
      final paper = PaperHandler(
        noteId: 'reveal-link',
        document: NoteDocument.fromJson({
          'page': {
            'width': 1000,
            'background': {'kind': 'blank'},
          },
          'items': [
            {
              'id': 'fill-1',
              'kind': 'link_card',
              'x': 24,
              'y': 24,
              'width': 320,
              'height': 760,
              'url': 'https://example.org/1',
            },
          ],
        }, schema: DocumentSchema('note-original', 1)),
        autosave: _MemorySave(files),
      );
      addTearDown(paper.dispose);
      paper.layoutView(const Size(390, 200));
      final attachments = AttachmentHandler(paper: paper);
      addTearDown(attachments.dispose);
      expect(await attachments.addLink('example.org/two'), isTrue);
      expect(paper.view.value!.scroll.dy, greaterThan(0));
    },
  );

  testWidgets(
    'AttachmentCache increments filesVersion and ContentLayerPainter repaints on decode',
    (tester) async {
      final files = _DelayedImageFiles();
      final cache = AttachmentCache(files);
      addTearDown(cache.dispose);
      final doc = NoteDocument.fromJson({
        'page': {
          'width': 1000,
          'background': {'kind': 'blank'},
        },
        'items': <Object>[],
      }, schema: DocumentSchema('note-original', 1));
      final view = const PaperView(
        zoom: 1,
        scroll: Offset.zero,
        size: Size(400, 400),
      );
      final contentCache = ContentCache(
        textStyle: const TextStyle(),
        files: cache,
      );
      addTearDown(contentCache.dispose);

      expect(cache.image('img-1'), isNull);
      expect(cache.isLoading('img-1'), isTrue);
      final vLoading = cache.version;

      final painterBefore = ContentLayerPainter(
        view: view,
        cache: contentCache,
        document: doc,
        filesVersion: vLoading,
      );

      final pngBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
      );
      await tester.runAsync(() async {
        files.completeRead(Uint8List.fromList(pngBytes));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });

      expect(cache.isLoading('img-1'), isFalse);
      expect(cache.image('img-1'), isNotNull);
      expect(cache.version, greaterThan(vLoading));
      final painterAfter = ContentLayerPainter(
        view: view,
        cache: contentCache,
        document: doc,
        filesVersion: cache.version,
      );
      expect(painterAfter.shouldRepaint(painterBefore), isTrue);
    },
  );

  testWidgets(
    'TextTools exposes Google Docs style decrease and increase buttons and touch long-press shows Paste/Select All',
    (tester) async {
      final sizes = <num>[];
      final preferences = Preferences();
      addTearDown(preferences.dispose);
      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: AnnotationsService(),
          child: MaterialApp(
            theme: appTheme(Brightness.light),
            home: Scaffold(
              body: TextTools(
                format: const <String, Object?>{'size': 16},
                baseSize: 16,
                settings: const PaperSettings(),
                onToggle: (_) {},
                onSize: sizes.add,
                onColor: (_) {},
                axis: Axis.horizontal,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('text-size-decrease')));
      await tester.tap(find.byKey(const Key('text-size-increase')));
      expect(sizes, [15, 17]);

      final paper = PaperHandler(
        noteId: 'touch-empty-menu',
        document: NoteDocument.fromJson({
          'page': {
            'width': 1000,
            'background': {'kind': 'blank'},
          },
          'items': <Object>[],
        }, schema: DocumentSchema('note-original', 1)),
        autosave: _MemorySave(_BytesOnlyFiles()),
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
                allowHandwriting: false,
                compactMobileOptions: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final box = tester.renderObject<RenderBox>(find.byType(PaperScreen));
      final center = box.localToGlobal(box.size.center(Offset.zero));
      final touch = await tester.startGesture(
        center,
        kind: PointerDeviceKind.touch,
      );
      await tester.pump(const Duration(milliseconds: 550));
      await touch.up();
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('selection-paste')), findsOneWidget);
      expect(find.byKey(const Key('selection-select-all')), findsOneWidget);

      await tester.tap(find.byKey(const Key('mobile-options-screen')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('mobile-opt-paste')), findsOneWidget);
      expect(find.byKey(const Key('mobile-opt-select-all')), findsOneWidget);
    },
  );

  test(
    'DrawHandler recovers stylus after missed release and SelectionHandler keeps per-pointer forwarding',
    () {
      expect(compareReleaseVersions('2.2.3', '2.2.2'), greaterThan(0));
      expect(compareReleaseVersions('2.2.2+8', '2.2.2'), 0);

      final paper = PaperHandler(
        noteId: 'stylus-recovery',
        document: NoteDocument.fromJson({
          'page': {
            'width': 1000,
            'background': {'kind': 'blank'},
          },
          'items': <Object>[],
        }, schema: DocumentSchema('note-original', 1)),
        autosave: _MemorySave(_BytesOnlyFiles()),
      );
      paper.layoutView(const Size(800, 600));
      final prefs = Preferences();
      final draw = DrawHandler(paper: paper, preferences: prefs);
      draw.setMode(SelectionTool.draw);
      final sel = SelectionHandler(
        paper: paper,
        text: TextHandler(paper: paper, preferences: prefs),
        draw: draw,
        next: draw,
      );
      addTearDown(() {
        sel.dispose();
        draw.dispose();
        prefs.dispose();
        paper.dispose();
      });

      // Stylus stroke 1 starts, unrelated palm touch lifts during stroke, then stylus finishes cleanly.
      sel.pointerDown(
        const PointerDownEvent(
          pointer: 10,
          kind: PointerDeviceKind.stylus,
          position: Offset(40, 40),
        ),
      );
      expect(draw.isDrawing, isTrue);
      sel.pointerMove(
        const PointerMoveEvent(
          pointer: 10,
          kind: PointerDeviceKind.stylus,
          position: Offset(80, 60),
        ),
      );
      sel.pointerUp(
        const PointerUpEvent(
          pointer: 99,
          kind: PointerDeviceKind.touch,
          position: Offset(200, 200),
        ),
      );
      sel.pointerMove(
        const PointerMoveEvent(
          pointer: 10,
          kind: PointerDeviceKind.stylus,
          position: Offset(120, 80),
        ),
      );
      sel.pointerUp(
        const PointerUpEvent(
          pointer: 10,
          kind: PointerDeviceKind.stylus,
          position: Offset(120, 80),
        ),
      );
      expect(draw.isDrawing, isFalse);
      expect(paper.document.toJson()['items'], hasLength(1));

      // Stylus stroke 2 starts WITHOUT a pointerUp from an orphaned pointer (e.g. X11 proximity loss),
      // and stroke 3 recovers automatically instead of staying permanently dead.
      draw.pointerDown(
        const PointerDownEvent(
          pointer: 11,
          kind: PointerDeviceKind.stylus,
          position: Offset(160, 160),
        ),
      );
      draw.pointerMove(
        const PointerMoveEvent(
          pointer: 11,
          kind: PointerDeviceKind.stylus,
          position: Offset(200, 180),
        ),
      );
      expect(draw.isDrawing, isTrue);

      draw.pointerDown(
        const PointerDownEvent(
          pointer: 12,
          kind: PointerDeviceKind.stylus,
          position: Offset(240, 200),
        ),
      );
      draw.pointerMove(
        const PointerMoveEvent(
          pointer: 12,
          kind: PointerDeviceKind.stylus,
          position: Offset(280, 220),
        ),
      );
      draw.pointerUp(
        const PointerUpEvent(
          pointer: 12,
          kind: PointerDeviceKind.stylus,
          position: Offset(280, 220),
        ),
      );
      expect(draw.isDrawing, isFalse);
      expect(paper.document.toJson()['items'], hasLength(3));
    },
  );

  group('annotations#70 phone editor top bar', () {
    AppIconData iconOf(WidgetTester tester, String key) => tester
        .widget<AppIcon>(
          find.descendant(
            of: find.byKey(Key(key)),
            matching: find.byType(AppIcon),
          ),
        )
        .icon;

    Future<void> pumpPhoneEditor(WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      final store = _MemoryStore();
      final doc = NoteDocument.fromJson({
        'page': {
          'width': 1000,
          'background': {'kind': 'blank'},
        },
        'items': <Object>[],
      }, schema: DocumentSchema('note-original', 1));
      await store.save(
        LocalNoteDraft(
          id: 'note-70',
          schema: doc.schema,
          document: doc,
          title: 'Phone page',
        ),
      );
      final preferences = Preferences();
      addTearDown(preferences.dispose);
      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: AnnotationsService(),
          workspace: LocalWorkspace(
            store: store,
            catalog: ProjectTagCatalog(),
            profile: PlatformProfile.phone,
          ),
          child: MaterialApp(
            theme: appTheme(Brightness.light),
            home: const NoteEditorPage(noteId: 'note-70'),
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('no top bar button uses the toolbar layout icon', (
      tester,
    ) async {
      await pumpPhoneEditor(tester);
      expect(iconOf(tester, 'editor-prepare-quiz'), AppIcons.education);
      expect(iconOf(tester, 'editor-more'), AppIcons.more);
      expect(iconOf(tester, 'mobile-options-screen'), AppIcons.position);
      // Only the options button shows the Layout icon.
      final layout = find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.icon == AppIcons.position,
      );
      expect(layout, findsOneWidget);
      await tester.tap(find.byKey(const Key('editor-more')));
      await tester.pumpAndSettle();
      expect(iconOf(tester, 'editor-project'), AppIcons.project);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
    });

    testWidgets('the layout icon opens the toolbar and page options', (
      tester,
    ) async {
      await pumpPhoneEditor(tester);
      await tester.tap(find.byKey(const Key('mobile-options-screen')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('mobile-options-page')), findsOneWidget);
      expect(find.text('Toolbar and page options'), findsOneWidget);
      expect(find.byKey(const Key('new-project-name')), findsNothing);
      // Undo and Redo are not under an "Add" heading.
      expect(
        find.ancestor(
          of: find.byKey(const Key('mobile-opt-undo')),
          matching: find.byWidgetPredicate(
            (widget) => widget.runtimeType.toString() == '_SectionCard',
          ),
        ),
        findsOneWidget,
      );
      expect(find.text('Edit'), findsOneWidget);
    });

    testWidgets('a quiz that cannot start says why on a visible panel', (
      tester,
    ) async {
      await pumpPhoneEditor(tester);
      await tester.tap(find.byKey(const Key('editor-prepare-quiz')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 750));
      final toast = find.byType(AppToast);
      expect(toast, findsOneWidget);
      expect(
        tester.widget<AppToast>(toast).message,
        'Sync this note and sign in before preparing a quiz.',
      );
      // The panel is dark and the text is light: the message can be read.
      final panel = tester.widget<Container>(
        find.descendant(of: toast, matching: find.byType(Container)).first,
      );
      final background = (panel.decoration! as BoxDecoration).color!;
      final text = tester.widget<Text>(
        find.descendant(of: toast, matching: find.byType(Text)),
      );
      expect(
        (background.computeLuminance() - text.style!.color!.computeLuminance())
            .abs(),
        greaterThan(0.5),
      );
    });

    test('every snack bar carries the design toast', () {
      // A plain text snack bar is invisible: the theme gives snack bars no
      // background.
      final offenders = <String>[];
      for (final file in Directory('lib').listSync(recursive: true)) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        final source = file.readAsStringSync();
        final plain =
            RegExp(r'SnackBar\(').allMatches(source).length -
            RegExp(
              r'(appToastSnackBar|hideCurrentSnackBar|showSnackBar)\(',
            ).allMatches(source).length;
        final allowed = file.path.endsWith('components/controls.dart') ? 1 : 0;
        if (plain > allowed) offenders.add(file.path);
      }
      expect(offenders, isEmpty);
    });

    testWidgets(
      '320dp toolbar stays on one horizontal row and overflow menu groups secondary actions',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 760);
        addTearDown(tester.view.reset);

        final store = _MemoryStore();
        final doc = NoteDocument.fromJson({
          'page': {
            'width': 1000,
            'background': {'kind': 'blank'},
          },
          'items': <Object>[],
        }, schema: DocumentSchema('note-original', 1));
        await store.save(
          LocalNoteDraft(
            id: 'note-320-toolbar',
            schema: doc.schema,
            document: doc,
            title: 'Narrow Note Title',
          ),
        );
        final preferences = Preferences();
        addTearDown(preferences.dispose);

        await tester.pumpWidget(
          AppScope(
            preferences: preferences,
            service: AnnotationsService(),
            workspace: LocalWorkspace(
              store: store,
              catalog: ProjectTagCatalog(),
              profile: PlatformProfile.phone,
            ),
            child: MaterialApp(
              theme: appTheme(Brightness.light),
              home: const NoteEditorPage(noteId: 'note-320-toolbar'),
            ),
          ),
        );
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        final backRect = tester.getRect(find.byKey(const Key('editor-back')));
        final titleRect = tester.getRect(
          find.byKey(const Key('editor-note-title')),
        );
        final quizRect = tester.getRect(
          find.byKey(const Key('editor-prepare-quiz')),
        );
        final moreRect = tester.getRect(find.byKey(const Key('editor-more')));

        expect(backRect.center.dy, closeTo(titleRect.center.dy, 4.0));
        expect(titleRect.center.dy, closeTo(quizRect.center.dy, 4.0));
        expect(quizRect.center.dy, closeTo(moreRect.center.dy, 4.0));

        await tester.tap(find.byKey(const Key('editor-more')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('editor-project')), findsOneWidget);
        expect(find.byKey(const Key('editor-export')), findsOneWidget);
        expect(find.byType(Divider), findsWidgets);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'AddMenu renders distinct icons for Add report, Insert table, and Create chart',
      (tester) async {
        final files = _BytesOnlyFiles();
        final paper = PaperHandler(
          noteId: 'note-add-icons',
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
        final attachments = AttachmentHandler(paper: paper);
        addTearDown(attachments.dispose);
        final preferences = Preferences();
        addTearDown(preferences.dispose);

        await tester.pumpWidget(
          AppScope(
            preferences: preferences,
            service: AnnotationsService(),
            child: MaterialApp(
              theme: appTheme(Brightness.light),
              home: Scaffold(
                body: Center(
                  child: AddMenu(
                    attachments: attachments,
                    onAddReport: () {},
                    onCreateReport: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(AppIcons.chartTrend != AppIcons.table, isTrue);
        expect(AppIcons.chartBar != AppIcons.table, isTrue);
        expect(AppIcons.chartBar != AppIcons.chartTrend, isTrue);

        await tester.tap(find.byKey(const Key('add-menu')));
        await tester.pumpAndSettle();

        AppIconData? iconFor(String key) {
          final w = find.byKey(Key(key));
          if (w.evaluate().isEmpty) return null;
          return tester
              .widget<AppIcon>(
                find.descendant(of: w, matching: find.byType(AppIcon)).first,
              )
              .icon;
        }

        expect(iconFor('add-reports-embed'), AppIcons.chartTrend);
        expect(iconFor('create-reports-chart'), AppIcons.chartBar);
        if (find
            .byKey(const Key('create-standalone-table'))
            .evaluate()
            .isNotEmpty) {
          expect(iconFor('create-standalone-table'), AppIcons.table);
        }
      },
    );
  });
}

final class _DelayedImageFiles implements EditorFiles {
  final _completer = Completer<Uint8List?>();

  void completeRead(Uint8List? bytes) {
    if (!_completer.isCompleted) _completer.complete(bytes);
  }

  @override
  Future<LocalAttachment?> attachment(String id) async => LocalAttachment(
    id: id,
    name: 'photo.png',
    type: 'image/png',
    size: 68,
    path: '',
  );

  @override
  Future<Uint8List?> readAttachment(String id) => _completer.future;

  @override
  Future<void> discardAttachment(String id) async {}

  @override
  Future<LocalAttachment> importBytes(
    Uint8List bytes, {
    required String name,
    required String type,
  }) => throw UnimplementedError();

  @override
  Future<LocalAttachment> importFile(
    String sourcePath, {
    required String type,
  }) => throw UnimplementedError();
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

  Future<void> delete(String id) async => _notes.remove(id);

  @override
  Future<LocalNote?> load(String id) async => _notes[id];

  @override
  Future<List<LocalNote>> notes() async => _notes.values.toList();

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
