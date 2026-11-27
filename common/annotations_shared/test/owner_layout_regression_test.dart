import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/models/transcription_session.dart';
import 'package:annotations_shared/domain/services/content_job_service.dart';
import 'package:annotations_shared/domain/services/local_note_store.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/content_job_review_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fixtures.dart';
import 'support/layout_capture_fonts.dart' show loadLayoutCaptureFonts;

void main() {
  setUpAll(loadLayoutCaptureFonts);
  setUp(() {
    if (Platform.environment['NOTES_LAYOUT_CAPTURE_DIR']?.isNotEmpty == true) {
      final previousShadows = debugDisableShadows;
      debugDisableShadows = false;
      addTearDown(() => debugDisableShadows = previousShadows);
    }
  });

  for (final (profile, width, expectedNaturalActions) in [
    (PlatformProfile.fullWriter, 1280.0, true),
    (PlatformProfile.phone, 390.0, false),
  ]) {
    testWidgets('content review layout for $profile', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 900);
      addTearDown(tester.view.reset);
      final persistence = InMemoryContentJobPersistence();
      await persistence.saveRef(
        'layout-owner',
        const ContentJobRef(
          noteId: 'layout-note',
          clientJobId: 'layout-client-job',
          jobId: 'layout-job',
          status: 'failed',
          uploadedFileIds: [],
          errorCode: 'worker_failed',
          errorMessage: 'Worker stopped',
        ),
      );
      final service = ContentJobService(
        api: ApiAdapter(
          client: MockClient((_) async => http.Response('unexpected', 500)),
          base: 'https://fixture.invalid',
        ),
        persistence: persistence,
        enabled: true,
        sessionProvider: () async => TranscriptionSession(
          accountId: 'layout-owner',
          readHeaders: const {},
          mutationHeaders: const {},
          isCurrent: () => true,
        ),
      );
      final revision = ValueNotifier(1);
      addTearDown(revision.dispose);

      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: fixtureService(),
          workspace: LocalWorkspace(
            store: _UnusedStore(),
            catalog: ProjectTagCatalog(),
            profile: profile,
          ),
          child: RepaintBoundary(
            key: const Key('owner-layout-capture'),
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: appTheme(Brightness.light),
              home: ContentJobReviewPage(
                noteId: 'layout-note',
                service: service,
                isOwnerScopeCurrent: () => revision.value == 1,
                ownerScopeRevision: revision,
                expectedOwnerScopeRevision: 1,
                insertText: (_, _) async => false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Processing error: Worker stopped'), findsOneWidget);
      final formWidth = tester.getSize(find.byType(ListView)).width;
      final selectWidth = tester
          .getSize(find.byKey(const Key('content-job-select-files')))
          .width;
      final startWidth = tester
          .getSize(find.byKey(const Key('content-job-start')))
          .width;
      expect(formWidth, lessThanOrEqualTo(760));
      if (expectedNaturalActions) {
        expect(selectWidth, lessThan(formWidth - 32));
        expect(startWidth, lessThan(formWidth - 32));
      } else {
        expect(selectWidth, closeTo(formWidth - 32, 1));
        expect(startWidth, closeTo(formWidth - 32, 1));
      }

      if (profile == PlatformProfile.fullWriter && width > 1000) {
        await _captureIfRequested(tester, 'failed-extraction-desktop');
      }
    });
  }
}

Future<void> _captureIfRequested(WidgetTester tester, String name) async {
  final directory = Platform.environment['NOTES_LAYOUT_CAPTURE_DIR'];
  if (directory == null || directory.isEmpty) return;
  final previousShadowSetting = debugDisableShadows;
  debugDisableShadows = false;
  try {
    await tester.pump();
    await tester.pumpAndSettle();
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const Key('owner-layout-capture')),
    );
    final details = await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final png = (await image.toByteData(
          format: ImageByteFormat.png,
        ))!.buffer.asUint8List();
        final file = File('$directory/$name.png');
        await file.writeAsBytes(png, flush: true);
        return {
          'width': image.width,
          'height': image.height,
          'png_bytes': png.length,
          'file_bytes': await file.length(),
        };
      } finally {
        image.dispose();
      }
    });
    expect(details, isNotNull);
    expect(details!['png_bytes'], greaterThan(0));
    expect(details['file_bytes'], details['png_bytes']);
    expect(
      details['width'],
      tester
          .getSize(find.byKey(const Key('owner-layout-capture')))
          .width
          .round(),
    );
    expect(
      details['height'],
      tester
          .getSize(find.byKey(const Key('owner-layout-capture')))
          .height
          .round(),
    );
  } finally {
    debugDisableShadows = previousShadowSetting;
  }
}

final class _UnusedStore implements LocalNoteStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
