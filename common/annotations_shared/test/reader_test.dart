import 'dart:convert';
import 'dart:io';

import 'package:annotations_shared/app.dart';
import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/core/settings.dart';
import 'package:annotations_shared/core/strings.dart';
import 'package:annotations_shared/dal/local/sqlite_note_store.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/discovery_reader_service.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/read_only_store.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/presentation/frontend/components/controls.dart';
import 'package:annotations_shared/presentation/frontend/components/icons.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/handlers/attachment_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:annotations_shared/presentation/frontend/components/qr_share.dart';
import 'package:annotations_shared/presentation/frontend/components/reports_embed_card.dart';
import 'package:annotations_shared/presentation/frontend/components/shell.dart'
    show tabsMenuWidth;
import 'package:annotations_shared/presentation/frontend/widgets/typed/note_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'design_goldens_test.dart' show loadAppFonts;
import 'fixtures.dart';

/// annotations#40: public browsing, author and project pages and the reader,
/// against a fake that answers like annotations_api public routes.

String t(String key) => translate(key, 'en');

Map<String, Object?> summary(
  String id, {
  List<String> views = const ['original'],
}) => {
  'note_id': id,
  'author_id': 'a1',
  'author_name': 'Wilson',
  'title': 'Note $id',
  'summary': 'About $id',
  'language': 'en',
  'tags': ['biology'],
  'views': views,
  'default_view': views.first,
  'can_switch_view': views.length > 1,
  'typed_uses_earlier_revision': false,
  'published_at': 1794996000,
};

final original = {
  'page': {
    'width': 1000,
    'background': {'kind': 'ruled', 'spacing': 32, 'visibility': 0.5},
  },
  'items': [
    {
      'id': 't1',
      'kind': 'text',
      'x': 40,
      'y': 60,
      'width': 300,
      'height': 40,
      'spans': [
        {'text': 'Cell cycle'},
      ],
    },
    // The public projection of a Reports embed: no mode or source.
    {
      'id': 'r1',
      'kind': 'reports_embed',
      'x': 40,
      'y': 140,
      'width': 400,
      'height': 200,
      'report_id': 'rep1',
      'restricted': true,
    },
  ],
};

final typedDoc = {
  'blocks': [
    {
      'id': 'h',
      'kind': 'heading',
      'level': 1,
      'spans': [
        {'text': 'Cell cycle'},
      ],
    },
    {'id': 'k', 'kind': 'task_card', 'task_id': 'tk1', 'restricted': true},
  ],
};

class FakeApi {
  final requests = <Uri>[];
  final methods = <String>[];
  final failOnceStatus = <String, int>{};
  final failOnceNetwork = <String>{};
  bool stale = false;
  bool includeProjectAuthorId = true;
  bool authorLookupFails = false;
  List<String> views = const ['original', 'typed'];

  /// annotations#71: the Original also holds a published image.
  bool withImage = false;
  int imageY = 60;
  Map<String, dynamic> typedContent = typedDoc;

  http.Response json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status);

  late final service = fixtureService(
    handler: (r) async {
      requests.add(r.url);
      methods.add(r.method);
      final path = r.url.path;
      if (failOnceNetwork.remove(path)) {
        throw const SocketException('Connection refused');
      }
      final onceStatus = failOnceStatus.remove(path);
      if (onceStatus != null) {
        return json({'error': 'transient_$onceStatus'}, onceStatus);
      }
      final p = r.url.pathSegments;
      final q = r.url.queryParameters;
      if (path == '/public/notes') {
        if (q['cursor'] == 'c1') {
          return json({
            'items': [summary('n3')],
            'next_cursor': null,
            'browse_token': q['browse_token'],
          });
        }
        return json({
          'items': [
            summary('n1'),
            summary('n2', views: ['original', 'typed']),
          ],
          'next_cursor': 'c1',
          'browse_token': 'b1',
        });
      }
      if (p.length == 3 && p[0] == 'public' && p[1] == 'notes') {
        if (p[p.length - 1] == 'missing') {
          return json({'error': 'not_found'}, 404);
        }
        final view = q['view'];
        return json({
          ...summary(p[2], views: views),
          'typed_uses_earlier_revision': stale,
          'representations': [
            if (view != 'typed' && views.contains('original'))
              {
                'representation': 'original',
                'schema_version': 1,
                'document': withImage
                    ? {
                        ...original,
                        'items': [
                          ...original['items'] as List,
                          {
                            'id': 'i1',
                            'kind': 'image',
                            'x': 500,
                            'y': imageY,
                            'width': 40,
                            'height': 40,
                            'file_id': 'img1',
                          },
                        ],
                      }
                    : original,
              },
            if (view != 'original' && views.contains('typed'))
              {
                'representation': 'typed',
                'schema_version': 1,
                'document': typedContent,
              },
          ],
        });
      }
      if (p.length == 2 && p[0] == 'media') {
        if (p[1] != 'img1' || q['note_id'] != 'n1') {
          return json({'error': 'not_found'}, 404);
        }
        return http.Response.bytes(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQ'
            'DwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
          ),
          200,
          headers: {'content-type': 'image/png'},
        );
      }
      if (p.length == 3 && p[0] == 'public' && p[1] == 'authors') {
        if (p[p.length - 1] == 'missing' || authorLookupFails) {
          return json({'error': 'not_found'}, 404);
        }
        return json({'author_id': p[2], 'name': 'Wilson'});
      }
      if (p.length == 4 &&
          p[0] == 'public' &&
          p[1] == 'authors' &&
          p[3] == 'projects') {
        // Real annotations_api omits author_name from public project responses.
        return json({
          'items': [
            {
              'project_id': 'p1',
              'author_id': 'a1',
              'name': 'Biology',
              'note_count': 2,
            },
          ],
          'next_cursor': null,
        });
      }
      if (p.length == 3 && p[0] == 'public' && p[1] == 'projects') {
        if (p[p.length - 1] == 'missing') {
          return json({'error': 'not_found'}, 404);
        }
        // Real annotations_api omits author_name from public project responses.
        return json({
          'project_id': p[2],
          if (includeProjectAuthorId) 'author_id': 'a1',
          'name': 'Biology',
          'note_count': 2,
        });
      }
      return json({'detail': 'Not Found'}, 404);
    },
  );
}

Future<void> open(
  WidgetTester tester,
  FakeApi api,
  String at, {
  double width = 1300,
  double height = 1100,
  String locale = 'en',
  String theme = 'light',
  LocalWorkspace? workspace,
}) async {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  SharedPreferences.setMockInitialValues({
    'annotations.locale': locale,
    'annotations.theme': theme,
  });
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    AnnotationsApp(
      key: UniqueKey(),
      trackingEnabled: false,
      service: api.service,
      workspace: workspace,
      initialLocation: at,
    ),
  );
  await tester.pumpAndSettle();
}

String location(WidgetTester tester) => GoRouter.of(
  tester.element(find.byType(Navigator).last),
).state.uri.toString();

void main() {
  setUpAll(loadAppFonts);

  group('Browse', () {
    testWidgets('filters go to GET /public/notes; results show their fields', (
      tester,
    ) async {
      final api = FakeApi();
      await open(
        tester,
        api,
        '/v1/menu?q=cell&tag=biology&author=a1&language=en&project=p1',
      );
      final q = api.requests
          .firstWhere((u) => u.path == '/public/notes')
          .queryParameters;
      expect(q['q'], 'cell');
      expect(q['tag'], 'biology');
      expect(q['author_id'], 'a1');
      expect(q['language'], 'en');
      expect(q['project_id'], 'p1');
      expect(find.text('Note n1'), findsOneWidget);
      expect(find.text('About n1'), findsOneWidget);
      expect(find.text('Wilson'), findsWidgets);
      expect(find.text('2026-11-18'), findsWidgets);
      expect(find.byKey(const Key('view-n2-typed')), findsOneWidget);
      expect(find.byKey(const Key('view-n1-typed')), findsNothing);
      expect(find.byKey(const Key('active-filterTag')), findsOneWidget);
    });

    testWidgets('search field follows the current route query', (tester) async {
      final api = FakeApi();
      await open(tester, api, '/v1/menu?q=cell');
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('catalog-search')))
            .controller!
            .text,
        'cell',
      );

      GoRouter.of(
        tester.element(find.byType(Navigator).last),
      ).go('/v1/menu?q=plants');
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<TextField>(find.byKey(const Key('catalog-search')))
            .controller!
            .text,
        'plants',
      );
      expect(api.requests.last.queryParameters['q'], 'plants');
    });

    testWidgets('a tag filters; clearing a filter removes it', (tester) async {
      final api = FakeApi();
      await open(tester, api, '/v1/menu');
      await tester.tap(find.byKey(const Key('tag-n1-biology')));
      await tester.pumpAndSettle();
      expect(location(tester), '/v1/menu?tag=biology');
      expect(api.requests.last.queryParameters['tag'], 'biology');
      tester
          .widget<InputChip>(find.byKey(const Key('active-filterTag')))
          .onDeleted!();
      await tester.pumpAndSettle();
      expect(location(tester), '/v1/menu');
    });

    testWidgets('Mobile result pages keep filters and the browse token', (
      tester,
    ) async {
      final api = FakeApi();
      await open(tester, api, '/v1/menu?q=cell', width: 360, height: 640);
      await tester.ensureVisible(find.byKey(const Key('public-page-next')));
      await tester.tap(find.byKey(const Key('public-page-next')));
      await tester.pumpAndSettle();
      final last = api.requests.last.queryParameters;
      expect(last['cursor'], 'c1');
      expect(last['browse_token'], 'b1');
      expect(find.text('Note n3'), findsOneWidget);
      expect(last['q'], 'cell');
      expect(find.text('Note n1'), findsNothing);
      final next = find.byKey(const Key('public-page-next'));
      expect(tester.widget<IconButton>(next).onPressed, isNull);
      final calls = api.requests.length;
      final prev = find.byKey(const Key('public-page-prev'));
      await tester.ensureVisible(prev);
      await tester.tap(prev);
      await tester.pumpAndSettle();
      expect(find.text('Note n1'), findsOneWidget);
      expect(find.text('Note n3'), findsNothing);
      expect(tester.widget<IconButton>(prev).onPressed, isNull);
      expect(api.requests.length, calls);
    });
  });

  testWidgets(
    'Phone scrolls the website over fitted paper and turns actual sheets',
    (tester) async {
      final api = FakeApi()
        ..withImage = true
        ..imageY = 1500;
      await open(
        tester,
        api,
        '/v1/public/notes/n1?view=original',
        width: 360,
        height: 640,
      );
      final canvas = find.byKey(const Key('note-reader'));
      await tester.ensureVisible(canvas);
      await tester.pumpAndSettle();
      final scroll = Scrollable.of(tester.element(canvas)).position;
      final before = scroll.pixels;
      await tester.drag(canvas, const Offset(0, -130));
      await tester.pumpAndSettle();
      expect(scroll.pixels, greaterThan(before));
      expect(find.text('Page 1 of 2'), findsOneWidget);
      final next = find.byKey(const Key('public-page-next'));
      await tester.ensureVisible(next);
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(find.text('Page 2 of 2'), findsOneWidget);
      expect(tester.widget<IconButton>(next).onPressed, isNull);
      final handler = tester
          .widget<NoteReader>(find.byKey(const Key('reader-original')))
          .handler;
      expect(handler.view.value!.scroll.dy, greaterThan(1000));
      await tester.tap(find.byKey(const Key('public-page-prev')));
      await tester.pumpAndSettle();
      expect(find.text('Page 1 of 2'), findsOneWidget);

      await tester.ensureVisible(canvas);
      await tester.pumpAndSettle();
      final fit = handler.view.value!.zoom;
      final center = tester.getCenter(canvas);
      final left = await tester.startGesture(center - const Offset(24, 0));
      final right = await tester.startGesture(center + const Offset(24, 0));
      for (var i = 0; i < 5; i++) {
        await left.moveBy(const Offset(-10, 0));
        await right.moveBy(const Offset(10, 0));
        await tester.pump();
      }
      await left.up();
      await right.up();
      await tester.pumpAndSettle();
      expect(handler.view.value!.zoom, greaterThan(fit));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Public typed text scrolls with the shell at phone width', (
    tester,
  ) async {
    final api = FakeApi()
      ..typedContent = {
        'blocks': [
          for (var i = 0; i < 80; i++)
            {
              'id': 'p$i',
              'kind': 'paragraph',
              'spans': [
                {'text': 'Paragraph $i'},
              ],
            },
        ],
      };
    await open(
      tester,
      api,
      '/v1/public/notes/n1?view=typed',
      width: 320,
      height: 568,
    );
    final reader = find.byKey(const Key('reader-typed'));
    await tester.ensureVisible(reader);
    await tester.pumpAndSettle();
    final scroll = Scrollable.of(tester.element(reader)).position;
    final before = scroll.pixels;
    await tester.dragFrom(const Offset(150, 300), const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(scroll.pixels, greaterThan(before));
    expect(tester.takeException(), isNull);
  });

  testWidgets('author page lists projects; a project lists its notes', (
    tester,
  ) async {
    final api = FakeApi();
    await open(tester, api, '/v1/authors/a1');
    expect(find.byKey(const Key('author-name')), findsOneWidget);
    expect(
      api.requests.any((u) => u.queryParameters['author_id'] == 'a1'),
      isTrue,
    );
    await tester.tap(find.byKey(const Key('project-p1')));
    await tester.pumpAndSettle();
    expect(location(tester), '/v1/projects/p1');
    expect(find.byKey(const Key('project-name')), findsOneWidget);
    expect(api.requests.last.queryParameters['project_id'], 'p1');
  });

  group('Reader', () {
    testWidgets(
      'full writer can start a distinct local study from a published Typed view',
      (tester) async {
        final storage = await tester.runAsync(() async {
          final root = await Directory.systemTemp.createTemp('reader_study_');
          return (root: root, store: await SqliteNoteStore.open(root.path));
        });
        final root = storage!.root;
        final store = storage.store;
        final workspace = LocalWorkspace(
          store: store,
          catalog: ProjectTagCatalog(),
          profile: PlatformProfile.fullWriter,
        );
        try {
          final api = FakeApi()..views = const ['typed'];
          await open(
            tester,
            api,
            '/v1/public/notes/source-typed?view=typed',
            workspace: workspace,
          );
          List<int> sourceTypedReads() => [
            for (var i = 0; i < api.requests.length; i++)
              if (api.requests[i].path == '/public/notes/source-typed' &&
                  api.requests[i].query == 'view=typed')
                i,
          ];
          final initialSourceReads = sourceTypedReads();
          expect(initialSourceReads, hasLength(1));
          expect(api.methods[initialSourceReads.single], 'GET');
          expect(
            find.byKey(const Key('reader-start-handwritten-study')),
            findsOneWidget,
          );
          expect(
            find.text(translate('startHandwrittenStudy', 'en')),
            findsOneWidget,
          );
          for (final locale in ['pt-BR', 'th']) {
            expect(
              translate('startHandwrittenStudy', locale),
              isNot('startHandwrittenStudy'),
            );
          }
          await tester.tap(
            find.byKey(const Key('reader-start-handwritten-study')),
          );
          // Writer screens can keep a caret/animation ticker alive; the route
          // push and local save need only a bounded pump here.
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          final route = location(tester);
          expect(route, startsWith('/v1/write/'));
          final studyId = route.split('/').last;
          expect(studyId, isNot('source-typed'));
          final note = (await store.load(studyId))!;
          expect(note.schema.name, 'note-original');
          expect((note.document as PaperDocument).items, isEmpty);
          expect(
            note.studySource,
            const StudySourceReference(
              noteId: 'source-typed',
              title: 'Note source-typed',
              authorId: 'a1',
              authorName: 'Wilson',
            ),
          );
          expect((await store.notes()).map((n) => n.id), [studyId]);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          final sourceReads = sourceTypedReads();
          expect(sourceReads, hasLength(2));
          expect(sourceReads.map((i) => api.methods[i]), everyElement('GET'));
          expect(
            sourceReads.map((i) => api.requests[i].query),
            everyElement('view=typed'),
          );
        } finally {
          await tester.pumpWidget(const SizedBox());
          await tester.runAsync(store.close);
          await tester.runAsync(() => root.delete(recursive: true));
        }
      },
    );

    testWidgets('handwritten-study failure uses a localized visible message', (
      tester,
    ) async {
      final storage = await tester.runAsync(() async {
        final root = await Directory.systemTemp.createTemp(
          'reader_study_error_',
        );
        return (root: root, store: await SqliteNoteStore.open(root.path));
      });
      final root = storage!.root;
      final store = storage.store;
      final workspace = LocalWorkspace(
        store: store,
        catalog: ProjectTagCatalog(),
        profile: PlatformProfile.fullWriter,
      );
      try {
        final api = FakeApi()..views = const ['typed'];
        await store.close();
        await open(
          tester,
          api,
          '/v1/public/notes/source-typed?view=typed',
          workspace: workspace,
        );
        await tester.tap(
          find.byKey(const Key('reader-start-handwritten-study')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.text(translate('studySourceCreateFailed', 'en')),
          findsOneWidget,
        );
        expect(
          translate('studySourceCreateFailed', 'pt-BR'),
          isNot('studySourceCreateFailed'),
        );
        expect(
          translate('studySourceCreateFailed', 'th'),
          isNot('studySourceCreateFailed'),
        );
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() => root.delete(recursive: true));
      }
    });

    testWidgets('phone does not expose the handwritten study action', (
      tester,
    ) async {
      final storage = await tester.runAsync(() async {
        final root = await Directory.systemTemp.createTemp('reader_phone_');
        return (root: root, store: await SqliteNoteStore.open(root.path));
      });
      final root = storage!.root;
      final store = storage.store;
      final workspace = LocalWorkspace(
        store: store,
        catalog: ProjectTagCatalog(),
        profile: PlatformProfile.phone,
      );
      try {
        final api = FakeApi()..views = const ['typed'];
        await open(
          tester,
          api,
          '/v1/public/notes/source-typed?view=typed',
          workspace: workspace,
        );
        expect(
          find.byKey(const Key('reader-start-handwritten-study')),
          findsNothing,
        );
        expect(await store.notes(), isEmpty);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(store.close);
        await tester.runAsync(() => root.delete(recursive: true));
      }
    });

    testWidgets('QR encodes the selected canonical reader route locally', (
      tester,
    ) async {
      final api = FakeApi()..views = ['original', 'typed'];
      await open(tester, api, '/v1/public/notes/n1?view=typed');
      final small = tester.widget<QrShareControl>(
        find.byKey(const Key('reader-qr-share')),
      );
      final triggerNode = tester
          .widget<TextButton>(
            find.descendant(
              of: find.byKey(const Key('reader-qr-share')),
              matching: find.byType(TextButton),
            ),
          )
          .focusNode;
      expect(
        small.url,
        publicAppUri(
          pathSegments: ['v1', 'public', 'notes', 'n1'],
          queryParameters: {'view': 'typed'},
        ),
      );
      expect(small.labelKey, 'qrNote');
      final copyAction = tester.widget<AppButton>(
        find.ancestor(
          of: find.text(t('copy')),
          matching: find.byType(AppButton),
        ),
      );
      expect(copyAction.icon, AppIcons.copy);
      expect(find.byType(QrCodeView), findsNothing);
      final requestCount = api.requests.length;
      await tester.ensureVisible(find.byKey(const Key('reader-qr-share')));
      await tester.tap(find.byKey(const Key('reader-qr-share')));
      await tester.pumpAndSettle();
      final codes = tester.widgetList<QrCodeView>(find.byType(QrCodeView));
      expect(codes, hasLength(1));
      expect(codes.single.data, small.url.toString());
      expect(api.requests.length, requestCount);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(triggerNode?.hasFocus, isTrue);
      expect(api.requests.length, requestCount);
    });

    testWidgets('QR dialog copies its exact public URL and stays open', (
      tester,
    ) async {
      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final api = FakeApi()..views = ['original', 'typed'];
      await open(tester, api, '/v1/public/notes/n1?view=typed');
      final expected = publicAppUri(
        pathSegments: ['v1', 'public', 'notes', 'n1'],
        queryParameters: {'view': 'typed'},
      );
      await tester.tap(find.byKey(const Key('reader-qr-share')));
      await tester.pumpAndSettle();
      expect(find.byType(QrCodeView), findsOneWidget);
      expect(
        tester.widget<QrCodeView>(find.byType(QrCodeView)).data,
        expected.toString(),
      );
      await tester.tap(find.byKey(const Key('qr-copy-link')));
      await tester.pumpAndSettle();
      expect(copiedText, expected.toString());
      expect(find.text(t('copied')), findsOneWidget);
      expect(find.byType(QrCodeView), findsOneWidget);
      expect(find.text(t('close')), findsOneWidget);
      expect(
        api.requests.map((uri) => uri.path),
        everyElement(isNot('/posts')),
      );
      await tester.tap(find.text(t('close')));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('production QR uses the configured public app origin', (
      tester,
    ) async {
      final previousSettings = Settings.current;
      addTearDown(() => Settings.use(previousSettings));
      Settings.use(const Settings(development: false));
      final api = FakeApi()..views = ['original', 'typed'];
      await open(tester, api, '/v1/public/notes/n1');
      final share = tester.widget<QrShareControl>(
        find.byKey(const Key('reader-qr-share')),
      );
      expect(
        share.url,
        Uri.parse(
          'https://annotations.asodya.com/v1/public/notes/n1?view=original',
        ),
      );
      expect(
        api.requests.map((uri) => uri.path),
        everyElement(isNot('/posts')),
      );
    });

    test('native development QR uses the configured public app origin', () {
      final previousSettings = Settings.current;
      addTearDown(() => Settings.use(previousSettings));
      Settings.use(const Settings(development: true));
      expect(Uri.base.scheme, isNot(anyOf('http', 'https')));
      expect(
        publicAppUri(pathSegments: ['v1', 'public', 'notes', 'n1']),
        Uri.parse('https://annotations.asodya.com/v1/public/notes/n1'),
      );
    });

    testWidgets('Original keeps the paper; restricted cards keep a lock', (
      tester,
    ) async {
      final api = FakeApi()..views = ['original'];
      await open(tester, api, '/v1/public/notes/n1');
      expect(find.byKey(const Key('reader-original')), findsOneWidget);
      expect(find.byType(ReportsEmbedCard), findsNothing);
      expect(tester.takeException(), isNull);
      // One view only: no switch.
      expect(find.byKey(const Key('reader-switch')), findsNothing);
      await expectLater(
        find.byKey(const Key('reader-original')),
        matchesGoldenFile('goldens/reader_original.png'),
      );
    });

    testWidgets('Original shows published images from the media route', (
      tester,
    ) async {
      // annotations#71: the reader reads published files from
      // GET /media/{file_id}?note_id=&view=, not from a device store.
      final api = FakeApi()
        ..views = ['original']
        ..withImage = true;
      await open(tester, api, '/v1/public/notes/n1');
      final handler = tester
          .widget<NoteReader>(find.byKey(const Key('reader-original')))
          .handler;
      await tester.runAsync(() async {
        for (var i = 0; i < 40 && handler.files.image('img1') == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      });
      await tester.pump();
      final media = api.requests.where((u) => u.path == '/media/img1');
      expect(media, hasLength(1));
      expect(media.single.queryParameters, {
        'note_id': 'n1',
        'view': 'original',
      });
      expect(handler.files.image('img1'), isNotNull);
      expect(handler.files.info('img1')?.type, 'image/png');
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'tapping restricted cards in Original and Typed causes zero side effects or leaks',
      (tester) async {
        final api = FakeApi()..views = ['original', 'typed'];
        await open(tester, api, '/v1/public/notes/n1');
        final readerFinder = find.byKey(const Key('reader-original'));
        expect(readerFinder, findsOneWidget);
        final handler = tester.widget<NoteReader>(readerFinder).handler;
        final view = handler.view.value!;
        final cardCenter =
            tester.getTopLeft(readerFinder) +
            view.toScreen(const Offset(240, 240));
        final countBefore = api.requests.length;

        await tester.tapAt(cardCenter);
        await tester.pumpAndSettle();

        expect(api.requests.length, countBefore);
        expect(location(tester), '/v1/public/notes/n1');
        expect(find.textContaining('rep1'), findsNothing);
        expect(find.textContaining('tk1'), findsNothing);
        expect(find.byType(Dialog), findsNothing);
        expect(find.byType(SnackBar), findsNothing);

        await tester.tap(find.text(t('viewTyped')));
        await tester.pumpAndSettle();
        final countTyped = api.requests.length;
        expect(find.byKey(const Key('locked-k')), findsOneWidget);

        await tester.tap(find.byKey(const Key('locked-k')));
        await tester.pumpAndSettle();
        expect(api.requests.length, countTyped);
        expect(location(tester), '/v1/public/notes/n1?view=typed');
        expect(find.textContaining('tk1'), findsNothing);
        expect(find.byType(Dialog), findsNothing);
      },
    );

    testWidgets('the switch opens Typed, a formal page with the lock', (
      tester,
    ) async {
      final api = FakeApi()..stale = true;
      await open(tester, api, '/v1/public/notes/n1');
      expect(find.byKey(const Key('reader-switch')), findsOneWidget);
      expect(find.byKey(const Key('reader-stale')), findsNothing);
      await tester.tap(find.text(t('viewTyped')));
      await tester.pumpAndSettle();
      expect(location(tester), '/v1/public/notes/n1?view=typed');
      expect(api.requests.last.queryParameters['view'], 'typed');
      expect(find.byKey(const Key('typed-reader')), findsOneWidget);
      expect(find.byKey(const Key('locked-k')), findsOneWidget);
      expect(find.byKey(const Key('reader-stale')), findsOneWidget);
      // Reading width of the formal page.
      expect(
        tester.getSize(find.byKey(const Key('typed-reader'))).width,
        lessThanOrEqualTo(760),
      );
    });

    testWidgets(
      'genuine 404 renders S01 without Retry on note, author, and project pages',
      (tester) async {
        for (final route in [
          '/v1/public/notes/missing',
          '/v1/authors/missing',
          '/v1/projects/missing',
        ]) {
          final api = FakeApi();
          await open(tester, api, route);
          expect(find.byKey(const Key('image-S01')), findsOneWidget);
          expect(find.byKey(const Key('not-found')), findsOneWidget);
          expect(find.text(t('retry')), findsNothing);
        }
      },
    );

    testWidgets(
      'transient 503 and network failure show LoadError and Retry preserves route query',
      (tester) async {
        final noteApi = FakeApi()..failOnceStatus['/public/notes/n1'] = 503;
        await open(tester, noteApi, '/v1/public/notes/n1?view=typed');
        expect(find.byKey(const Key('reader-error')), findsOneWidget);
        expect(find.byKey(const Key('not-found')), findsNothing);
        await tester.tap(find.text(t('retry')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('typed-reader')), findsOneWidget);
        expect(
          noteApi.requests
              .where((u) => u.path == '/public/notes/n1')
              .map((u) => u.queryParameters['view']),
          ['typed', 'typed'],
        );

        final authorApi = FakeApi()..failOnceNetwork.add('/public/authors/a1');
        await open(tester, authorApi, '/v1/authors/a1');
        expect(find.byKey(const Key('author-error')), findsOneWidget);
        expect(find.byKey(const Key('not-found')), findsNothing);
        await tester.tap(find.text(t('retry')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('author-name')), findsOneWidget);

        final projectApi = FakeApi()
          ..failOnceStatus['/public/projects/p1'] = 503;
        await open(tester, projectApi, '/v1/projects/p1');
        expect(find.byKey(const Key('project-error')), findsOneWidget);
        expect(find.byKey(const Key('not-found')), findsNothing);
        await tester.tap(find.text(t('retry')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('project-name')), findsOneWidget);
        expect(find.text('by Wilson'), findsOneWidget);
      },
    );

    testWidgets('readable on a phone', (tester) async {
      final api = FakeApi();
      await open(tester, api, '/v1/public/notes/n1?view=typed', width: 390);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('typed-reader')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('reader-qr-share')));
      await tester.tap(find.byKey(const Key('reader-qr-share')));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byType(QrCodeView).at(0)).width,
        lessThan(320),
      );
      expect(tester.takeException(), isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    });

    testWidgets('public readers keep the landing navigation', (tester) async {
      for (final width in [390.0, 1440.0]) {
        final api = FakeApi();
        await open(tester, api, '/v1/public/notes/n1', width: width);
        expect(find.byKey(const Key('reader-original')), findsOneWidget);
        if (width >= tabsMenuWidth) {
          expect(find.byKey(const Key('tab-tabOverview')), findsOneWidget);
        } else {
          await tester.tap(find.byKey(const Key('tabs-menu')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('menu-tabOverview')), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('QR dialog fits a narrow screen and larger text scale', (
      tester,
    ) async {
      for (final (width, textScale, qrLimit) in [
        (320.0, 1.0, 220.0),
        (390.0, 1.3, 300.0),
      ]) {
        final api = FakeApi();
        await open(tester, api, '/v1/public/notes/n1', width: width);
        if (textScale > 1) {
          tester.platformDispatcher.textScaleFactorTestValue = textScale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.pump();
        }
        await tester.tap(find.byKey(const Key('reader-qr-share')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.byType(QrCodeView).at(0)).width,
          lessThan(qrLimit),
        );
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Note QR code'),
          ),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
      }
    });

    testWidgets('QR dialog itself fits 320px at 1.3x text scale', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 420);
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final service = fixtureService();
      await tester.pumpWidget(
        AppScope(
          service: service,
          preferences: Preferences(),
          child: MaterialApp(
            theme: appTheme(Brightness.light),
            home: Scaffold(
              body: Center(
                child: QrShareControl(
                  url: Uri.parse(
                    'https://annotations.asodya.com/v1/public/notes/n1',
                  ),
                  caption: 'Note n1',
                  labelKey: 'qrNote',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byType(QrShareControl));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Note QR code'), findsNWidgets(2));
      final qrSize = tester.getSize(
        find.descendant(
          of: find.byType(QrCodeView),
          matching: find.byType(CustomPaint),
        ),
      );
      expect(qrSize.width, qrSize.height);
      expect(qrSize.width, greaterThanOrEqualTo(160));
      expect(qrSize.width, lessThan(220));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final trigger = tester.widget<TextButton>(find.byType(TextButton));
      expect(trigger.focusNode?.hasFocus, isTrue);
    });

    testWidgets(
      'browse, project, reader, and retry states fit in pt-BR and th without overflow',
      (tester) async {
        for (final locale in ['pt-BR', 'th']) {
          for (final width in [1280.0, 390.0]) {
            final api = FakeApi()..failOnceStatus['/public/notes/n1'] = 503;
            await open(
              tester,
              api,
              '/v1/projects/p1',
              width: width,
              locale: locale,
              theme: locale == 'th' ? 'dark' : 'light',
            );
            expect(tester.takeException(), isNull);
            expect(find.byKey(const Key('project-author')), findsOneWidget);

            await open(
              tester,
              api,
              '/v1/public/notes/n1?view=typed',
              width: width,
              locale: locale,
              theme: locale == 'th' ? 'dark' : 'light',
            );
            expect(tester.takeException(), isNull);
            expect(find.byKey(const Key('reader-error')), findsOneWidget);

            await tester.tap(find.text(translate('retry', locale)));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            expect(find.byKey(const Key('typed-reader')), findsOneWidget);
          }
        }
      },
    );
  });

  testWidgets(
    'ProjectPage resolves author name via GET /public/authors/{id} and falls back cleanly',
    (tester) async {
      final api = FakeApi();
      await open(tester, api, '/v1/projects/p1');
      expect(api.requests.any((u) => u.path == '/public/authors/a1'), isTrue);
      expect(find.text('by Wilson'), findsOneWidget);
      await tester.tap(find.byKey(const Key('project-author')));
      await tester.pumpAndSettle();
      expect(location(tester), '/v1/authors/a1');

      final missingAuthorApi = FakeApi()..authorLookupFails = true;
      await open(tester, missingAuthorApi, '/v1/projects/p1');
      expect(find.text('by Author'), findsOneWidget);

      final noAuthorIdApi = FakeApi()..includeProjectAuthorId = false;
      await open(tester, noAuthorIdApi, '/v1/projects/p1');
      expect(
        noAuthorIdApi.requests.any(
          (u) => u.path.startsWith('/public/authors/'),
        ),
        isFalse,
      );
      expect(find.text('by Author'), findsOneWidget);
    },
  );

  test(
    'AttachmentHandler.open refuses restricted cards before launching URLs or files',
    () async {
      final launched = <Uri>[];
      final doc = NoteDocument.fromJson({
        'page': {
          'width': 1000,
          'background': {'kind': 'ruled', 'spacing': 32, 'visibility': 0.5},
        },
        'items': [
          {
            'id': 'r1',
            'kind': 'reports_embed',
            'x': 10,
            'y': 10,
            'width': 100,
            'height': 80,
            'report_id': 'rep1',
            'mode': 'live',
            'source': 'reports',
            'restricted': true,
          },
          {
            'id': 'l1',
            'kind': 'link_card',
            'x': 10,
            'y': 120,
            'width': 100,
            'height': 80,
            'restricted': true,
            'url': 'https://example.invalid/secret',
          },
          {
            'id': 'f1',
            'kind': 'file_card',
            'x': 10,
            'y': 220,
            'width': 100,
            'height': 80,
            'restricted': true,
            'file_id': 'secret-file',
          },
        ],
      }, schema: DocumentSchema('note-original', 1));
      final paper = PaperHandler(
        noteId: 'n1',
        document: doc,
        autosave: NoteAutosave(const ReadOnlyNoteStore()),
      );
      final handler = AttachmentHandler(
        paper: paper,
        launch: (uri) async {
          launched.add(uri);
          return true;
        },
      );
      addTearDown(() {
        handler.dispose();
        paper.dispose();
      });
      expect(await handler.open('r1'), isFalse);
      expect(await handler.open('l1'), isFalse);
      expect(await handler.open('f1'), isFalse);
      expect(launched, isEmpty);
    },
  );

  test('the public projection keeps the paper geometry of every item', () {
    final readable = readablePublicDocument(original);
    final doc = NoteDocument.fromJson(
      readable,
      schema: DocumentSchema('note-original', 1),
    );
    final items = (doc.toJson()['items'] as List).cast<Map>();
    for (final (i, item) in items.indexed) {
      final source = (original['items'] as List)[i] as Map;
      for (final k in ['x', 'y', 'width', 'height']) {
        expect(item[k], source[k], reason: '${item['id']} $k');
      }
    }
    expect(items[1]['restricted'], isTrue);
    expect(items[1]['mode'], 'live');
    expect(items[1]['source'], 'reports');
  });

  test(
    'readablePublicDocument accepts publication.rs restricted reports_embed without report_id',
    () {
      final raw = {
        'page': {
          'width': 1000,
          'background': {'kind': 'ruled', 'spacing': 32, 'visibility': 0.5},
        },
        'items': [
          {
            'id': '72a53cf121753109a0901381044e08f6',
            'kind': 'reports_embed',
            'restricted': true,
            'x': 0,
            'y': 640,
            'width': 360,
            'height': 224.0,
          },
          {
            'id': 'tk-restricted',
            'kind': 'task_card',
            'restricted': true,
            'x': 32,
            'y': 400,
            'width': 360,
            'height': 160,
          },
        ],
      };
      final readable = readablePublicDocument(raw);
      final doc = NoteDocument.fromJson(
        readable,
        schema: DocumentSchema('note-original', 1),
      );
      final items = (doc.toJson()['items'] as List).cast<Map>();
      expect(items, hasLength(2));
      expect(items[0]['restricted'], isTrue);
      expect(items[0]['report_id'], '');
      expect(items[0]['mode'], 'live');
      expect(items[0]['source'], 'reports');
      expect(items[1]['task_id'], '');
    },
  );
}
