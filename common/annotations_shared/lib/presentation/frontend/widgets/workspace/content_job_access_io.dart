import 'dart:io';
import 'package:path_provider/path_provider.dart';
import '../../../../domain/services/content_job_service.dart';
import '../../../../domain/services/installed_account.dart';
import '../../../../dal/remote/api_adapter.dart';
import '../../../../domain/models/transcription_session.dart';
import 'content_job_review_page.dart';

Future<ContentJobReviewAccess?> openDeviceContentJobAccess({
  required InstalledAccount installed,
  required ApiAdapter api,
}) async {
  final support = await getApplicationSupportDirectory();
  final directory = Directory('${support.path}/content_jobs');
  await directory.create(recursive: true);
  if (Platform.isLinux || Platform.isAndroid || Platform.isMacOS) {
    final result = await Process.run('chmod', ['700', directory.path]);
    if (result.exitCode != 0) return null;
  }
  return ContentJobReviewAccess(
    service: ContentJobService(
      api: api,
      persistence: FileContentJobPersistence(
        File('${directory.path}/jobs.json'),
      ),
      enabled: true,
      sessionProvider: installedTranscriptionSessionProvider(installed),
    ),
  );
}
