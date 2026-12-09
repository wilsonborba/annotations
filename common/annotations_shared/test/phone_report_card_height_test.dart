import 'package:annotations_shared/presentation/frontend/widgets/workspace/note_editor_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a phone Reports card leaves the verified chart room at fit width', () {
    // A 411 px phone showing a 1000-unit page: 0.411 px per unit.
    final height = phoneReportCardHeight(viewWidth: 411, pageWidth: 1000);
    expect(height * 411 / 1000, greaterThanOrEqualTo(240 + 216));
    expect(height % 8, 0);
    // Larger text needs more room.
    expect(
      phoneReportCardHeight(viewWidth: 411, pageWidth: 1000, textScale: 1.5),
      greaterThan(height),
    );
  });

  test('a wide view or an unknown view keeps the earlier 544 units', () {
    expect(phoneReportCardHeight(viewWidth: 2000, pageWidth: 1000), 544);
    expect(phoneReportCardHeight(viewWidth: null, pageWidth: 1000), 544);
    expect(phoneReportCardHeight(viewWidth: 411, pageWidth: 0), 544);
  });
}
