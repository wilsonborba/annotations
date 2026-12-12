import 'package:annotations_shared/core/strings.dart';
import 'package:annotations_shared/domain/services/my_notes_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'account_test.dart' show openApp, signedIn;
import 'design_goldens_test.dart' show loadAppFonts;
import 'my_note_reader_test.dart' show detail;

Map<String, Object?> summary({bool historical = false}) => {
  'note_id': 'history',
  'title': 'Offline creation and later content editing',
  'created_at': 1796385600,
  'updated_at': 1796472000,
  'revision': 7,
  'published': false,
  if (!historical)
    'provenance': {
      'origin': {
        'at_ms': 1796119200000,
        'platform': 'linux',
        'actor_id': 'owner',
        'actor_name': 'Ana Lima',
        'source': 'recorded_on_device',
      },
      'last_content_edit': {
        'at_ms': 1796205600000,
        'platform': 'android',
        'actor_id': 'owner',
        'actor_name': 'Ana Silva',
        'source': 'recorded_on_device',
      },
    },
};

void main() {
  setUpAll(loadAppFonts);

  test(
    'cloud summary keeps offline origin independent of receipt and sync revision',
    () {
      final note = MyNoteSummary.fromJson(summary());
      expect(note.provenance!.origin!.platform, 'linux');
      expect(note.provenance!.lastContentEdit!.platform, 'android');
      expect(note.provenance!.origin!.at.isBefore(note.createdAt!), isTrue);
      expect(
        note.provenance!.lastContentEdit!.at.isBefore(note.createdAt!),
        isTrue,
      );
      expect(note.revision, 7);
      final old = MyNoteSummary.fromJson(summary(historical: true));
      expect(old.provenance, isNull);
      expect(old.createdAt, isNotNull);
    },
  );

  testWidgets(
    'owner list and reader show factual history at desktop and320dp in EN/PT',
    (tester) async {
      for (final locale in ['en', 'pt-BR']) {
        for (final width in [320.0, 1300.0]) {
          final row = summary();
          final gateway = signedIn()
            ..notes = [row]
            ..details = {
              'history': {...detail('history'), ...row},
            };
          await openApp(
            tester,
            gateway,
            '/v1/me/notes',
            width: width,
            prefs: {'annotations.locale': locale},
          );
          expect(find.textContaining('Linux · Ana Lima'), findsOneWidget);
          expect(find.textContaining('Android · Ana Silva'), findsOneWidget);
          expect(
            find.textContaining(translate('noteHistoryCloud', locale)),
            findsOneWidget,
          );
          expect(
            find.textContaining(translate('noteHistoryReceived', locale)),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
          final rowFinder = find.byKey(const Key('my-note-history'));
          await tester.ensureVisible(rowFinder);
          await tester.tap(rowFinder);
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('editor-note-title')), findsOneWidget);
          expect(
            tester
                .widget<TextField>(find.byKey(const Key('editor-note-title')))
                .controller
                ?.text,
            'Offline creation and later content editing',
          );
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets(
    'historical records label missing origin and cloud receipt separately',
    (tester) async {
      final gateway = signedIn()..notes = [summary(historical: true)];
      await openApp(tester, gateway, '/v1/me/notes', width: 320);
      expect(find.text('Created: Unavailable'), findsOneWidget);
      expect(find.text('Content edited: Unavailable'), findsOneWidget);
      expect(find.textContaining('First received:'), findsOneWidget);
      expect(find.textContaining('Cloud copy'), findsOneWidget);
      expect(find.textContaining('Synced'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
