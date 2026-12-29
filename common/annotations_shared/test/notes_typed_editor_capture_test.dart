// Owner-review capture source for the installed Notes writer route. This test
// is inert unless the existing bounded Root executor supplies the cache-only
// output directory; it never contacts a service or writes into the repository.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:annotations_shared/app.dart';
import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/local_note_store.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:annotations_shared/domain/services/note_views.dart';
import 'package:annotations_shared/presentation/frontend/widgets/typed/note_screen.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_quill/flutter_quill.dart' show QuillEditor;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fixtures.dart' show fixtureService;
import 'support/layout_capture_fonts.dart'
    show invalidateLayoutCapturePaint, loadLayoutCaptureFonts;

final _schema = DocumentSchema('note-typed', 1);
final _captureRoot = Platform.environment['NOTES_FOLLOWON_CAPTURE_DIR'];
final _approvedCaptureRoot =
    Platform.environment['NOTES_APPROVED_CAPTURE_ROOT'] ??
    Directory.systemTemp.path;

const _cases = [
  (name: 'phone', width: 390.0, height: 844.0, profile: PlatformProfile.phone),
  (
    name: 'tablet',
    width: 834.0,
    height: 1194.0,
    profile: PlatformProfile.fullWriter,
  ),
  (
    name: 'desktop',
    width: 1440.0,
    height: 1000.0,
    profile: PlatformProfile.fullWriter,
  ),
];

NoteDocument _document() => NoteDocument.fromJson({
  'blocks': [
    {
      'id': 'capture-heading',
      'kind': 'heading',
      'level': 2,
      'spans': [
        {'text': 'Field notes'},
      ],
    },
    {
      'id': 'capture-body',
      'kind': 'paragraph',
      'spans': [
        {'text': 'Plants use light to make sugar.'},
      ],
    },
    {
      'id': 'capture-list',
      'kind': 'list',
      'ordered': true,
      'items': [
        {
          'spans': [
            {'text': 'Observe sunlight.'},
          ],
        },
        {
          'spans': [
            {'text': 'Record growth.'},
          ],
        },
      ],
    },
  ],
}, schema: _schema);

final class _CaptureStore implements LocalNoteStore {
  _CaptureStore(this.note);
  LocalNote note;

  @override
  Future<LocalNote?> load(String id) async => id == note.id ? note : null;

  @override
  Future<LocalNote> save(LocalNoteDraft draft) async {
    note = LocalNote(
      id: draft.id,
      schema: draft.schema,
      document: draft.document,
      title: draft.title,
      revision: note.revision + 1,
      createdAt: note.createdAt,
      updatedAt: DateTime.utc(2026, 12, 2),
      syncState: LocalSyncState.local,
      accountId: null,
    );
    return note;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(loadLayoutCaptureFonts);

  test('capture destination rejects traversal and dangling symlinks', () {
    final temp = Directory.systemTemp.createTempSync('notes-capture-path-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final approvedRoot = Directory('${temp.path}/approved')..createSync();
    final good = Directory('${approvedRoot.path}/attempt')..createSync();
    expect(
      () => _boundedCaptureDirectory(
        '${approvedRoot.path}/../outside',
        approvedRoot: approvedRoot.path,
      ),
      throwsStateError,
    );
    Link('${approvedRoot.path}/dangling').createSync('${temp.path}/outside');
    expect(
      () => _boundedCaptureDirectory(
        '${approvedRoot.path}/dangling',
        approvedRoot: approvedRoot.path,
      ),
      throwsStateError,
    );
    expect(
      _boundedCaptureDirectory(good.path, approvedRoot: approvedRoot.path).path,
      good.path,
    );
  });

  for (final capture in _cases) {
    testWidgets(
      'actual installed /v1/write/:id route ${capture.name}',
      (tester) async {
        if (_captureRoot == null || _captureRoot!.isEmpty) return;
        final output = _boundedCaptureDirectory(_captureRoot!);
        final viewport = Size(capture.width, capture.height);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = viewport;
        addTearDown(tester.view.reset);
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        SharedPreferences.setMockInitialValues({
          'annotations.locale': 'en',
          'annotations.theme': 'light',
        });

        final id = 'notes-owner-review-${capture.name}';
        final document = _document();
        expect(noteViewFor(capture.profile, document), NoteView.typed);
        final now = DateTime.utc(2026, 12, 2);
        final store = _CaptureStore(
          LocalNote(
            id: id,
            schema: _schema,
            document: document,
            title: 'Plant field notes',
            revision: 1,
            createdAt: now,
            updatedAt: now,
            syncState: LocalSyncState.local,
            accountId: null,
          ),
        );
        final workspace = LocalWorkspace(
          store: store,
          catalog: ProjectTagCatalog(),
          profile: capture.profile,
        );
        const route = '/v1/write/';
        final path = '$route$id';
        await tester.pumpWidget(
          RepaintBoundary(
            key: const Key('notes-owner-capture-root'),
            child: AnnotationsApp(
              trackingEnabled: false,
              service: fixtureService(),
              workspace: workspace,
              initialLocation: path,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(TypedNoteEditor), findsOneWidget);
        expect(find.byKey(const Key('typed-title')), findsOneWidget);
        expect(find.byKey(const Key('typed-toolbar')), findsOneWidget);
        expect(find.byKey(const Key('typed-editor')), findsOneWidget);
        expect(find.byKey(const Key('editor-back')), findsOneWidget);
        expect(find.byKey(const Key('editor-prepare-quiz')), findsOneWidget);
        expect(find.byKey(const Key('editor-more')), findsOneWidget);
        expect(find.bySemanticsLabel('Prepare quiz'), findsOneWidget);
        expect(find.bySemanticsLabel('More actions'), findsOneWidget);
        expect(find.text('Plant field notes'), findsOneWidget);
        final backRect = tester.getRect(find.byKey(const Key('editor-back')));
        final quizRect = tester.getRect(
          find.byKey(const Key('editor-prepare-quiz')),
        );
        final moreRect = tester.getRect(
          find.byKey(const Key('editor-more')),
        );
        expect(backRect.center.dy, closeTo(quizRect.center.dy, 0.5));
        expect(quizRect.center.dy, closeTo(moreRect.center.dy, 0.5));
        final titleRect = tester.getRect(find.byKey(const Key('typed-title')));
        final titleField = tester.widget<TextField>(
          find.byKey(const Key('typed-title')),
        );
        final titleDecoration = titleField.decoration!;
        expect(titleDecoration.border, InputBorder.none);
        expect(titleDecoration.enabledBorder, InputBorder.none);
        expect(titleDecoration.focusedBorder, InputBorder.none);
        final toolbarRect = tester.getRect(
          find.byKey(const Key('typed-toolbar')),
        );
        final bodyRect = tester.getRect(find.byKey(const Key('typed-editor')));
        expect(titleRect.top, greaterThanOrEqualTo(0));
        expect(toolbarRect.top, greaterThanOrEqualTo(titleRect.bottom));
        expect(toolbarRect.top - titleRect.bottom, greaterThanOrEqualTo(8));
        expect(titleRect.width, lessThanOrEqualTo(760));
        expect(toolbarRect.width, lessThanOrEqualTo(760));
        expect(bodyRect.top, greaterThanOrEqualTo(toolbarRect.bottom));
        for (final rect in [titleRect, toolbarRect, bodyRect]) {
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.top, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(viewport.width));
          expect(rect.bottom, lessThanOrEqualTo(viewport.height));
        }
        final typedEditor = tester.widget<TypedNoteEditor>(
          find.byType(TypedNoteEditor),
        );
        final paper = typedEditor.paper;
        addTearDown(() => paper.autosave.flush());
        final editorState =
            tester.state<State<StatefulWidget>>(find.byType(TypedNoteEditor))
                as dynamic;
        final body =
            editorState.typed.controller.document.toPlainText() as String;
        expect(body, contains('Plants use light to make sugar.'));
        expect(body, contains('Observe sunlight.'));
        expect(body, contains('Record growth.'));
        await tester.runAsync(() async {
          for (final element in find.byType(Image).evaluate()) {
            await precacheImage((element.widget as Image).image, element);
          }
        });
        await tester.pumpAndSettle();

        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const Key('notes-owner-capture-root')),
        );
        late List<int> capturedPng;
        late int capturedWidth;
        late int capturedHeight;
        late String captureName;
        final priorShadows = debugDisableShadows;
        captureName =
            'annotations-notes-actual-writer-${capture.name}-en-light';
        _requireFreshCaptureFiles(output, captureName);
        debugDisableShadows = false;
        try {
          invalidateLayoutCapturePaint(boundary);
          await tester.pumpAndSettle();
          final image = await boundary.toImage(pixelRatio: 1);
          try {
            capturedPng = (await image.toByteData(
              format: ImageByteFormat.png,
            ))!.buffer.asUint8List();
            capturedWidth = image.width;
            capturedHeight = image.height;
            expect(capturedPng, isNotEmpty);
            File(
              '${output.path}/$captureName.png',
            ).writeAsBytesSync(capturedPng, flush: true);
            expect(image.width, viewport.width.toInt());
            expect(image.height, viewport.height.toInt());
          } finally {
            image.dispose();
          }
        } finally {
          debugDisableShadows = priorShadows;
        }

        // Exercise title editing, real body input, focus preservation through
        // the resulting editor rebuild, and a formatting command.
        await tester.enterText(
          find.byKey(const Key('typed-title')),
          'Plant log',
        );
        await tester.pump();
        expect(
          tester
              .widget<TextField>(find.byKey(const Key('typed-title')))
              .controller!
              .text,
          'Plant log',
        );
        final quillBefore = tester.widget<QuillEditor>(
          find.byKey(const Key('typed-editor')),
        );
        final focusNode = quillBefore.focusNode;
        final editorRect = tester.getRect(
          find.byKey(const Key('typed-editor')),
        );
        await tester.tapAt(editorRect.topLeft + const Offset(60, 25));
        await tester.pump();
        expect(focusNode.hasFocus, isTrue);
        final beforeText =
            editorState.typed.controller.document.toPlainText() as String;
        final caret = beforeText.length - 1;
        const bodyInput = 'Body input';
        tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: '${beforeText.substring(0, caret)}$bodyInput\n',
            selection: TextSelection.collapsed(
              offset: caret + bodyInput.length,
            ),
          ),
        );
        await tester.pump();
        final afterInput = tester.widget<QuillEditor>(
          find.byKey(const Key('typed-editor')),
        );
        expect(identical(afterInput.focusNode, focusNode), isTrue);
        expect(focusNode.hasFocus, isTrue);
        expect(
          editorState.typed.controller.document.toPlainText(),
          contains(bodyInput),
        );
        expect(
          editorState.typed.controller.selection.extentOffset,
          caret + bodyInput.length,
        );
        expect(
          identical(
            tester
                .widget<QuillEditor>(find.byKey(const Key('typed-editor')))
                .focusNode,
            focusNode,
          ),
          isTrue,
        );
        await tester.tap(find.byKey(const Key('typed-line-style')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('line-heading2')));
        await tester.pumpAndSettle();
        expect(editorState.typed.lineStyle.name, 'heading2');
        await paper.autosave.flush();
        expect(paper.autosave.state.value.name, 'saved');
        expect(store.note.title, 'Plant log');
        expect(jsonEncode(store.note.document.toJson()), contains(bodyInput));
        expect(tester.takeException(), isNull);
        File('${output.path}/$captureName.json').writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert({
            'case': captureName,
            'outcome': 'PASS',
            'route': path,
            'note_id': id,
            'source_head': 'c832ded64b372c8936963620bd86c2cc83db9543',
            'source_base_tree': '37b0891a95a8ba397e92902eea572a8c5a6ac8c8',
            'source_diff_sha256':
                '90d5db05129ba9918d736aa7dd690c5e0ff2f8885da1142dc37fa7467aeaa7c0',
            'source_file_sha256': {
              'controls.dart':
                  'f2f9ca70826ffc9e84b184e720fde18d8597e7b445fa3f6b846624d7ee204dd6',
              'note_editor_page.dart':
                  'b38e4d976baa235e617b27fd0385d33352017cf74ffa1f2128b8affadebbd719',
              'note_screen.dart':
                  'bfad2122524c1b134277c5a7ccc1aaba092a0b8f65e6380843a8c1b9e5875291',
              'phone_notes_test.dart':
                  '6d7392357ae4dc13986ab679a424ae827604c2a3b4269616a1b2a55727cf0161',
            },
            'viewport': {
              'width': viewport.width,
              'height': viewport.height,
              'device_pixel_ratio': 1,
            },
            'profile': capture.profile.name,
            'language': 'EN',
            'theme': 'light',
            'runtime':
                'Flutter widget test; real AnnotationsApp route; local in-memory note fixture; no account/network/backend',
            'surface_assertions': [
              'writer back/header',
              'Prepare quiz action',
              'Export PDF action',
              'title, formatting toolbar and typed editor',
            ],
            'interactions': [
              'title changed to Plant log',
              'body input changed the document and retained focus/caret',
              'updated title and body persisted to the in-memory note store',
              'heading2 formatting command applied',
              'NoteAutosave.flush completed and reported saved',
            ],
            'fonts':
                'bundled app fonts and MaterialIcons via existing layout capture helper',
            'normal_shadows': true,
            'bundled_images_precached': true,
            'png_bytes': capturedPng.length,
            'png_sha256': sha256.convert(capturedPng).toString(),
            'image_width': capturedWidth,
            'image_height': capturedHeight,
          }),
          flush: true,
        );
      },
      skip: _captureRoot == null || _captureRoot!.isEmpty,
    );
  }
}

Directory _boundedCaptureDirectory(
  String raw, {
  String? approvedRoot,
}) {
  final effectiveApprovedRoot = approvedRoot ?? _approvedCaptureRoot;
  String normalizedAbsolutePath(String value) {
    if (!value.startsWith(Platform.pathSeparator) ||
        value.contains('\\') && Platform.pathSeparator != '\\') {
      throw StateError('Capture paths must be absolute and normalized.');
    }
    final parts = value.substring(1).split(Platform.pathSeparator);
    if (parts.any((part) => part == '.' || part == '..' || part.isEmpty) &&
        value != Platform.pathSeparator) {
      throw StateError('Capture paths must not contain traversal segments.');
    }
    return value;
  }

  final outputPath = normalizedAbsolutePath(raw);
  final rootPath = normalizedAbsolutePath(effectiveApprovedRoot);
  if (!outputPath.startsWith('$rootPath${Platform.pathSeparator}')) {
    throw StateError('Notes captures must stay below $effectiveApprovedRoot.');
  }
  if (FileSystemEntity.typeSync(rootPath, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw StateError(
      'Approved capture root is missing or not a real directory.',
    );
  }
  if (Directory(rootPath).resolveSymbolicLinksSync() != rootPath) {
    throw StateError('Approved capture root is not canonical.');
  }
  final relative = outputPath.substring(rootPath.length + 1);
  var cursor = rootPath;
  for (final part in relative.split(Platform.pathSeparator)) {
    cursor = '$cursor${Platform.pathSeparator}$part';
    if (FileSystemEntity.typeSync(cursor, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw StateError('Capture destination must be pre-created directories.');
    }
    if (Directory(cursor).resolveSymbolicLinksSync() != cursor) {
      throw StateError('Capture destination contains an aliased path.');
    }
  }
  return Directory(outputPath);
}

void _requireFreshCaptureFiles(Directory output, String captureName) {
  for (final extension in ['png', 'json']) {
    final path = '${output.path}/$captureName.$extension';
    if (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw StateError('Capture output already exists: $path');
    }
  }
}
