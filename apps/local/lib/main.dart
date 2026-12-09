import 'package:flutter/material.dart';
import 'package:annotations_shared/app.dart';
import 'package:annotations_shared/core/features.dart';
import 'package:annotations_shared/core/settings.dart';
import 'package:annotations_shared/domain/services/annotations_service.dart';
import 'package:annotations_shared/domain/services/local_note_store.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/transcription_access.dart';
import 'core/settings.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Settings.use(settings);
  final features = await AppFeatures.start();
  final workspace = await openDeviceWorkspace(features.profile);
  final installed = openInstalledAccount(features.profile);
  // Notes saved by earlier builds are bound to the integer gateway id; the
  // account check moves them to the user UUID (`x-uuid`).
  final store = workspace.store;
  if (store is AccountRebindStore) {
    installed.ownerRebinds.add(store.rebindAccount);
  }
  final service = AnnotationsService();
  final transcriptionAccess = FeatureSwitches.transcription
      ? await openDeviceTranscriptionAccess(
          installed: installed,
          api: service.api,
        )
      : null;
  // The writer workspace (annotations#38): the notes on this device, their
  // projects and tags, and the first-start intro until it was seen.
  runApp(
    AnnotationsApp(
      service: service,
      workspace: workspace,
      introSeen: await introWasSeen(),
      installed: installed,
      transcriptionAccess: transcriptionAccess,
    ),
  );
}
