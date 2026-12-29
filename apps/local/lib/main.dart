import 'package:flutter/material.dart';
import 'package:annotations_shared/app.dart';
import 'package:annotations_shared/core/features.dart';
import 'package:annotations_shared/core/settings.dart';
import 'package:annotations_shared/domain/services/annotations_service.dart';
import 'package:annotations_shared/domain/services/local_note_store.dart';
import 'package:annotations_shared/domain/services/account_service.dart'
    show AccountStatus;
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/transcription_access.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/content_job_access.dart';
import 'core/settings.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Settings.use(settings);
  final features = await AppFeatures.start();
  final workspace = await openDeviceWorkspace(features.profile);
  final installed = openInstalledAccount(features.profile);
  final hasPendingLogin = await installed.restorePendingLogin();
  final seenIntro = await introWasSeen();
  final restoredRoute = hasPendingLogin
      ? '/v1/sign-in'
      : !seenIntro
      ? '/v1/welcome'
      : (await savedNativeRoute(workspace) ?? '/v1/write');
  if (workspace.store case final ProvenanceContextStore store) {
    store.provenanceActor = () => installed.status == AccountStatus.signedIn
        ? installed.userUuidId
        : null;
  }
  // Notes saved by earlier builds are bound to the integer gateway id; the
  // account check moves them to the user UUID (`x-uuid`).
  if (workspace.store case final AccountRebindStore store) {
    installed.ownerRebinds.add(store.rebindAccount);
  }
  final service = AnnotationsService();
  final transcriptionAccess = FeatureSwitches.transcription
      ? await openDeviceTranscriptionAccess(
          installed: installed,
          api: service.api,
        )
      : null;
  final contentJobsAccess = await openDeviceContentJobAccess(
    installed: installed,
    api: service.api,
  );
  // The writer workspace (annotations#38): the notes on this device, their
  // projects and tags, and the first-start intro until it was seen.
  runApp(
    AnnotationsApp(
      service: service,
      workspace: workspace,
      introSeen: seenIntro,
      initialLocation: restoredRoute,
      onNativeRouteChanged: persistNativeRoute,
      installed: installed,
      transcriptionAccess: transcriptionAccess,
      contentJobsAccess: contentJobsAccess,
    ),
  );
}
