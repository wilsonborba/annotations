import 'dart:convert';

import 'package:annotations_shared/core/strings.dart';
import 'package:annotations_shared/domain/services/my_notes_service.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/note_editor_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'account_test.dart' show FakeGateway, openApp;
import 'design_goldens_test.dart' show loadAppFonts;

String _t(String key) => translate(key, 'en');

final _origDoc = <String, Object?>{
  'page': {
    'width': 1000,
    'background': {'kind': 'ruled', 'spacing': 32, 'visibility': 0.5},
  },
  'items': [
    {
      'id': 't1',
      'kind': 'text',
      'x': 40,
      'y': 64,
      'width': 304,
      'height': 40,
      'spans': [
        {'text': 'Hello world'},
      ],
    },
  ],
};

final _typedDoc = <String, Object?>{
  'blocks': [
    {
      'id': 'b1',
      'kind': 'paragraph',
      'spans': [
        {'text': 'Private typed draft'},
      ],
    },
  ],
};

class _PubGateway extends FakeGateway {
  _PubGateway() : super(alive: true) {
    cookies['csrf'] = 'csrf-1';
  }

  final Map<String, Map<String, Object?>> publications = {};
  final List<({String path, String? ifMatch, Map<String, dynamic> body})>
  publicationPuts = [];
  final List<String> publicationDeletes = [];
  int detailRevCounter = 2;

  @override
  Future<http.Response> handle(http.Request r) async {
    final p = r.url.pathSegments;
    if (p.length == 6 && p[3] == 'notes' && p[5] == 'publication') {
      calls.add('${r.method} ${r.url.path}');
      final noteId = p[4];
      final current =
          publications[noteId] ??
          <String, Object?>{
            'note_id': noteId,
            'published': false,
            'revision': 0,
          };
      if (r.method == 'GET') {
        return http.Response(
          jsonEncode(current),
          200,
          headers: const {'content-type': 'application/json'},
        );
      }
      if (r.method == 'PUT') {
        final body = jsonDecode(r.body) as Map<String, dynamic>;
        publicationPuts.add((
          path: r.url.path,
          ifMatch: r.headers['if-match'],
          body: body,
        ));
        final nextRev = ((current['revision'] as num?)?.toInt() ?? 0) + 1;
        final rawReps = (body['representations'] as Map?) ?? const {};
        final nextPub = <String, Object?>{
          'note_id': noteId,
          'published': true,
          'revision': nextRev,
          'language': body['language'],
          'representations': [
            for (final entry in rawReps.entries)
              {
                'representation': entry.key,
                'revision_id': entry.value,
                'schema_version': 1,
              },
          ],
        };
        publications[noteId] = nextPub;
        final existing = details[noteId];
        if (existing != null) {
          details[noteId] = {...existing, 'published': true};
        }
        final idx = notes.indexWhere((n) => n['note_id'] == noteId);
        if (idx >= 0) {
          notes = [...notes]..[idx] = {...notes[idx], 'published': true};
        }
        return http.Response(
          jsonEncode(nextPub),
          200,
          headers: const {'content-type': 'application/json'},
        );
      }
      if (r.method == 'DELETE') {
        publicationDeletes.add(r.url.path);
        return super.handle(r);
      }
    }

    if (p.length == 5 &&
        p[3] == 'notes' &&
        (r.method == 'PUT' || r.method == 'PATCH')) {
      final res = await super.handle(r);
      if (res.statusCode == 200) {
        final noteId = p[4];
        final existing = details[noteId];
        if (existing != null && r.method == 'PUT') {
          final nextRev = ++detailRevCounter;
          final body = jsonDecode(r.body) as Map<String, dynamic>;
          final targetRep = body['representation'] as String?;
          final reps = [
            for (final raw in (existing['representations'] as List? ?? const []))
              if (raw is Map)
                if (raw['representation'] == targetRep)
                  {
                    ...Map<String, Object?>.from(raw),
                    'revision_id': 'rev-$targetRep-$nextRev',
                    'document': body['document'],
                  }
                else
                  Map<String, Object?>.from(raw),
          ];
          details[noteId] = {
            ...existing,
            'revision': nextRev,
            'representations': reps,
          };
          return http.Response(
            jsonEncode(details[noteId]),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
      }
      return res;
    }

    return super.handle(r);
  }
}

_PubGateway _seedGateway() {
  final g = _PubGateway();
  g.notes = [
    {
      'note_id': 'n-pub',
      'title': 'Published Physics',
      'updated_at': 1794996000,
      'published': true,
      'revision': 2,
    },
    {
      'note_id': 'n-priv',
      'title': 'Private Draft',
      'updated_at': 1794995000,
      'published': false,
      'revision': 1,
    },
  ];
  g.details = {
    'n-pub': {
      'note_id': 'n-pub',
      'client_note_id': 'local-n-pub',
      'main_representation': 'original',
      'revision': 2,
      'title': 'Published Physics',
      'tags': const <String>[],
      'project_ids': const <String>[],
      'updated_at': 1794996000,
      'published': true,
      'representations': [
        {
          'representation': 'original',
          'revision_id': 'rev-orig-2',
          'schema_version': 1,
          'document': _origDoc,
        },
        {
          'representation': 'typed',
          'revision_id': 'rev-typed-draft',
          'schema_version': 1,
          'document': _typedDoc,
        },
      ],
    },
    'n-priv': {
      'note_id': 'n-priv',
      'client_note_id': 'local-n-priv',
      'main_representation': 'original',
      'revision': 1,
      'title': 'Private Draft',
      'tags': const <String>[],
      'project_ids': const <String>[],
      'updated_at': 1794995000,
      'published': false,
      'representations': [
        {
          'representation': 'original',
          'revision_id': 'rev-priv-1',
          'schema_version': 1,
          'document': _origDoc,
        },
      ],
    },
  };
  g.publications['n-pub'] = {
    'note_id': 'n-pub',
    'published': true,
    'revision': 4,
    'language': 'pt-BR',
    'representations': [
      {
        'representation': 'original',
        'revision_id': 'rev-orig-1',
        'schema_version': 1,
      },
    ],
  };
  return g;
}

void main() {
  setUpAll(loadAppFonts);

  test('new localization strings exist in 3 languages with no dashes', () {
    for (final key in const ['updatePublished', 'statePublishedUpdated']) {
      final entry = strings[key];
      expect(entry, isNotNull, reason: 'missing $key');
      expect(entry, hasLength(3), reason: '$key must have EN, pt-BR, TH');
      for (final text in entry!) {
        expect(text.trim(), isNotEmpty);
        expect(
          text.contains(RegExp(r'[-–—]')),
          isFalse,
          reason: '$key contains a dash: "$text"',
        );
      }
    }
  });

  group('publicationUpdatePayload', () {
    test(
      'preserves published representation subset and language on update',
      () {
        final payload = publicationUpdatePayload(
          publication: {
            'published': true,
            'language': 'pt-BR',
            'representations': [
              {'representation': 'original', 'revision_id': 'old-orig'},
            ],
          },
          latestRevisions: {
            'original': 'new-orig',
            'typed': 'private-typed-draft',
          },
          fallbackLanguage: 'en',
        );
        expect(payload.language, 'pt-BR');
        expect(payload.representations, {'original': 'new-orig'});
      },
    );

    test('preserves both representations when both were published', () {
      final payload = publicationUpdatePayload(
        publication: {
          'published': true,
          'language': 'th',
          'representations': [
            {'representation': 'original', 'revision_id': 'old-orig'},
            {'representation': 'typed', 'revision_id': 'old-typed'},
          ],
        },
        latestRevisions: {'original': 'new-orig', 'typed': 'new-typed'},
        fallbackLanguage: 'en',
        updating: true,
      );
      expect(payload.language, 'th');
      expect(payload.representations, {
        'original': 'new-orig',
        'typed': 'new-typed',
      });
    });

    test('falls back to all latestRevisions on initial publish', () {
      final payload = publicationUpdatePayload(
        publication: {'published': false, 'language': ''},
        latestRevisions: {'original': 'orig-1', 'typed': 'typed-1'},
        fallbackLanguage: 'en',
        updating: false,
      );
      expect(payload.language, 'en');
      expect(payload.representations, {
        'original': 'orig-1',
        'typed': 'typed-1',
      });
    });

    test(
      'falls back to all latestRevisions when published subset does not intersect',
      () {
        final payload = publicationUpdatePayload(
          publication: {
            'published': true,
            'language': '   ',
            'representations': [
              {'representation': 'typed', 'revision_id': 'old-typed'},
            ],
          },
          latestRevisions: {'original': 'orig-2'},
          fallbackLanguage: 'pt-BR',
          updating: true,
        );
        expect(payload.language, 'pt-BR');
        expect(payload.representations, {'original': 'orig-2'});
      },
    );
  });

  testWidgets(
    'My Notes list view shows Update published + Unpublish for published notes and updates in place',
    (tester) async {
      final g = _seedGateway();
      await openApp(tester, g, '/v1/notes', width: 1440);

      // Unpublished note has Publish and no Update published.
      await tester.tap(find.byKey(const Key('my-note-more-n-priv')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('my-note-update-published-n-priv')),
        findsNothing,
      );
      expect(find.text(_t('publish')), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Published note has Update published and Unpublish.
      await tester.tap(find.byKey(const Key('my-note-more-n-pub')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('my-note-update-published-n-pub')),
        findsOneWidget,
      );
      expect(find.text(_t('updatePublished')), findsOneWidget);
      expect(find.text(_t('unpublish')), findsOneWidget);

      await tester.tap(find.byKey(const Key('my-note-update-published-n-pub')));
      await tester.pumpAndSettle();

      expect(g.publicationDeletes, isEmpty);
      expect(g.publicationPuts, hasLength(1));
      final put = g.publicationPuts.single;
      expect(put.path, '/apps/annotations/v1/notes/n-pub/publication');
      expect(put.ifMatch, '"4"');
      expect(put.body, {
        'language': 'pt-BR',
        'representations': {'original': 'rev-orig-2'},
      });
      expect(find.text(_t('statePublishedUpdated')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'My Notes grid view shows Update published + Unpublish and updates in place',
    (tester) async {
      final g = _seedGateway();
      await openApp(tester, g, '/v1/notes', width: 1440);
      await tester.tap(find.byKey(const Key('my-notes-view-grid')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('my-notes-grid')), findsOneWidget);

      await tester.tap(find.byKey(const Key('my-note-more-n-pub')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('my-note-update-published-n-pub')),
        findsOneWidget,
      );
      expect(find.text(_t('updatePublished')), findsOneWidget);
      expect(find.text(_t('unpublish')), findsOneWidget);

      await tester.tap(find.byKey(const Key('my-note-update-published-n-pub')));
      await tester.pumpAndSettle();

      expect(g.publicationDeletes, isEmpty);
      expect(g.publicationPuts, hasLength(1));
      expect(g.publicationPuts.single.ifMatch, '"4"');
      expect(g.publicationPuts.single.body, {
        'language': 'pt-BR',
        'representations': {'original': 'rev-orig-2'},
      });
      expect(find.text(_t('statePublishedUpdated')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Web Note Editor shows Update published + Unpublish, flushes, fetches fresh detail, and updates in place',
    (tester) async {
      final g = _seedGateway();
      await openApp(tester, g, '/v1/notes/n-pub', width: 1300);
      expect(find.byType(NoteEditorPage), findsOneWidget);

      // Verify menu shows both entries for a published note.
      await tester.tap(find.byKey(const Key('editor-more')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('editor-web-update-published')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('editor-web-publish')), findsOneWidget);
      expect(find.text(_t('updatePublished')), findsOneWidget);
      expect(find.text(_t('unpublish')), findsOneWidget);

      // Simulate a newer revision on the server before tapping Update published
      // (as produced by a flushed edit) to ensure the editor fetches fresh detail.
      final existing = g.details['n-pub']!;
      g.details['n-pub'] = {
        ...existing,
        'revision': 5,
        'representations': [
          {
            'representation': 'original',
            'revision_id': 'rev-orig-5',
            'schema_version': 1,
            'document': _origDoc,
          },
          {
            'representation': 'typed',
            'revision_id': 'rev-typed-draft',
            'schema_version': 1,
            'document': _typedDoc,
          },
        ],
      };

      await tester.tap(find.byKey(const Key('editor-web-update-published')));
      await tester.pumpAndSettle();

      expect(g.publicationDeletes, isEmpty);
      expect(g.count('GET /apps/annotations/v1/notes/n-pub'), greaterThan(1));
      expect(g.publicationPuts, hasLength(1));
      final put = g.publicationPuts.single;
      expect(put.path, '/apps/annotations/v1/notes/n-pub/publication');
      expect(put.ifMatch, '"4"');
      expect(put.body, {
        'language': 'pt-BR',
        'representations': {'original': 'rev-orig-5'},
      });
      expect(find.text(_t('statePublishedUpdated')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
