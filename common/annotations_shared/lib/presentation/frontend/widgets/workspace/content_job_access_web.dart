import '../../../../dal/remote/api_adapter.dart';
import '../../../../domain/models/transcription_session.dart';
import '../../../../domain/services/account_service.dart';
import '../../../../domain/services/content_job_service.dart';
import 'content_job_review_page.dart';

/// Opens Ask Cortex access for a signed-in browser session using cookie auth
/// plus CSRF tokens on mutations and in-memory durable state for the tab.
ContentJobReviewAccess openWebContentJobAccess({
  required AccountService account,
  required ApiAdapter api,
  ContentJobPersistence? persistence,
}) {
  return ContentJobReviewAccess(
    service: ContentJobService(
      api: api,
      persistence: persistence ?? InMemoryContentJobPersistence(),
      enabled: true,
      sessionProvider: browserTranscriptionSessionProvider(account),
    ),
  );
}

TranscriptionSessionProvider browserTranscriptionSessionProvider(
  AccountService account,
) =>
    () async {
      final accountId = account.userUuidId.trim();
      final guard = account.captureSessionGuard();
      final csrf = account.currentCsrf?.trim() ?? '';
      if (!account.signedIn || accountId.isEmpty || csrf.isEmpty) {
        return null;
      }
      return TranscriptionSession(
        accountId: accountId,
        readHeaders: const {},
        mutationHeaders: Map.unmodifiable({'x-csrf-token': csrf}),
        isCurrent: () =>
            account.signedIn &&
            account.userUuidId.trim() == accountId &&
            account.isCurrentSession(guard),
      );
    };
