import 'dart:async';
import 'dart:io';
import 'package:annotations_shared/core/landing_settings.dart';
import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/dal/local/sqlite_note_store.dart';
import 'package:annotations_shared/dal/remote/app_release_api_adapter.dart';
import 'package:annotations_shared/domain/services/linux_app_updater.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/handlers/workspace_handler.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/workspace_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'design_goldens_test.dart' show loadAppFonts;
import 'fixtures.dart';

class ControlledUpdater implements LinuxAppUpdater {
  final completion = Completer<void>();
  LinuxUpdateProgressCallback? progress;
  @override
  bool get supported => true;
  @override
  Future<LinuxUpdateStatus> checkForUpdate({
    required AppReleaseApiAdapter api,
    String? currentVersion,
  }) async => const LinuxUpdateStatus(
    currentVersion: '1.0.0',
    release: PlatformRelease(version: '2.0.0'),
    updateAvailable: true,
  );
  @override
  Future<void> installAndRestart(
    PlatformRelease release, {
    LinuxUpdateProgressCallback? onProgress,
  }) {
    progress = onProgress;
    onProgress?.call(
      const LinuxUpdateProgress(
        LinuxUpdateStage.downloading,
        receivedBytes: 50,
        totalBytes: 100,
      ),
    );
    return completion.future;
  }
}

void main() {
  setUpAll(loadAppFonts);
  testWidgets(
    'update replaces its toolbar action, reports stages and permits retry after failure',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late Directory root;
      late SqliteNoteStore store;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('updater-workspace-');
        store = await SqliteNoteStore.open(root.path);
      });
      final handler = WorkspaceHandler(
        LocalWorkspace(
          store: store,
          catalog: ProjectTagCatalog(),
          profile: PlatformProfile.fullWriter,
        ),
      );
      final updater = ControlledUpdater();
      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: fixtureService(),
          child: MaterialApp(
            home: Scaffold(
              body: WorkspacePage(handler: handler, updater: updater),
            ),
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      final action = find.byKey(const Key('workspace-update-app'));
      expect(action, findsOneWidget);
      final left = tester.getTopLeft(action).dx;
      await tester.tap(action);
      await tester.pump();
      final progress = find.byKey(const Key('linux-update-progress'));
      expect(action, findsNothing);
      expect(progress, findsOneWidget);
      expect(tester.getTopLeft(progress).dx, left);
      expect(
        find.ancestor(of: progress, matching: find.byType(Wrap)),
        findsOneWidget,
      );
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.descendant(
                of: progress,
                matching: find.byType(LinearProgressIndicator),
              ),
            )
            .value,
        .5,
      );
      expect(find.textContaining('50%'), findsOneWidget);
      updater.progress!(const LinuxUpdateProgress(LinuxUpdateStage.extracting));
      await tester.pump();
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.descendant(
                of: progress,
                matching: find.byType(LinearProgressIndicator),
              ),
            )
            .value,
        isNull,
      );
      updater.completion.completeError(
        StateError('Synthetic transport failure'),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(action, findsOneWidget);
      expect(progress, findsNothing);
      expect(handler.error, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      handler.dispose();
      await tester.runAsync(() async {
        await store.close();
        await root.delete(recursive: true);
      });
    },
  );
}
