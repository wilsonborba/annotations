// Runs the review interactions in a real Linux Flutter window under Xvfb.
// HTTP uses the deterministic lost-receipt fixture; public storage receipt
// evidence is recorded separately and must not be inferred from this test.
import 'package:integration_test/integration_test.dart';
import '../../../common/annotations_shared/test/transcription_review_page_test.dart'
    as review;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  review.main();
}
