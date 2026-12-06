import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../../../dal/remote/api_adapter.dart';
import '../../../../dal/remote/transcription_api_adapter.dart';
import '../../../../domain/models/transcription_session.dart';
import '../../../../domain/services/installed_account.dart';
import '../../../../domain/services/model_download_service.dart';
import '../../../../domain/services/paddle_ocr_passage_decoder.dart';
import '../../../../domain/services/paddle_ocr_runtime.dart';
import '../../../../domain/services/transcription_draft_service.dart';
import '../../../../domain/services/transcription_run_service.dart';
import '../../../../domain/services/transcription_workflow_service.dart';
import 'transcription_review_page.dart';

Future<TranscriptionReviewAccess?> openDeviceTranscriptionAccess({
  required InstalledAccount installed,
  required ApiAdapter api,
}) async {
  final support = await getApplicationSupportDirectory();
  final baseDir = Directory('${support.path}/transcription');
  await baseDir.create(recursive: true);

  final transcriptionApi = TranscriptionApiAdapter(api);
  final sessionProvider = installedTranscriptionSessionProvider(installed);
  final downloads = ModelDownloadService(
    api: transcriptionApi,
    store: DirectoryModelArtifactStore(Directory('${baseDir.path}/models')),
    sessionProvider: sessionProvider,
  );
  final runs = TranscriptionRunService(
    api: transcriptionApi,
    pendingResults: FilePendingTranscriptionResults(
      File('${baseDir.path}/pending_results.json'),
    ),
    pendingFeedback: FilePendingTranscriptionFeedbackStore(
      File('${baseDir.path}/pending_feedback.json'),
    ),
    sessionProvider: sessionProvider,
  );
  final drafts = TranscriptionDraftService(
    persistenceFile: File('${baseDir.path}/drafts.json'),
  );
  final workflow = TranscriptionWorkflowService(
    downloads: downloads,
    runs: runs,
    drafts: drafts,
    sessionProvider: sessionProvider,
    decodePassages: decodePaddleOcrPassages,
  );
  const runtime = PaddleOcrLocalRuntime();
  final platform = Platform.isAndroid
      ? 'android'
      : Platform.isIOS
      ? 'ios'
      : Platform.isMacOS
      ? 'macos'
      : 'linux';
  return TranscriptionReviewAccess(
    workflow: workflow,
    runtime: runtime,
    platform: platform,
    canRunLocal: runtime.isAvailable,
  );
}
