import 'package:integration_test/integration_test.dart';
import '../../../common/annotations_shared/test/transcription_review_page_test.dart'
    as review;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  review.registerReviewLanguageTests();
}
