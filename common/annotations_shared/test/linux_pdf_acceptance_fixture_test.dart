import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/pdf_export_mapper.dart';
import 'package:annotations_shared/domain/services/task_card_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/widgets.dart' as pw;
import 'package:pdf/pdf.dart';

import 'paper_canvas_test.dart' show stroke;

void main() {
  test('export comparable redacted Linux acceptance fixture', () async {
    final directory = Platform.environment['ANNOTATIONS_PDF_ACCEPTANCE_DIR'];
    if (directory == null) return;
    Directory(directory).createSync(recursive: true);
    final prefix =
        Platform.environment['ANNOTATIONS_PDF_ACCEPTANCE_PREFIX'] ?? 'after';
    for (final old in Directory(directory).listSync().whereType<File>()) {
      if (old.uri.pathSegments.last.startsWith('$prefix-inspection-review-') &&
          old.path.endsWith('.png')) {
        old.deleteSync();
      }
    }
    final chart = img.Image(width: 600, height: 300);
    img.fill(chart, color: img.ColorRgb8(248, 250, 252));
    for (var i = 0; i < 4; i++) {
      img.fillRect(
        chart,
        x1: 60 + i * 130,
        y1: 240 - i * 40,
        x2: 130 + i * 130,
        y2: 270,
        color: img.ColorRgb8(30, 80 + i * 30, 160),
      );
    }
    for (var i = 0; i < 4; i++) {
      img.drawString(
        chart,
        '${(i + 1) * 25}',
        font: img.arial24,
        x: 75 + i * 130,
        y: 205 - i * 40,
        color: img.ColorRgb8(15, 23, 42),
      );
    }
    final chartPng = Uint8List.fromList(img.encodePng(chart));
    final photo = File(
      'lib/presentation/frontend/assets/images/asodya_logo.png',
    ).readAsBytesSync();
    final sourcePdf = pw.Document()
      ..addPage(
        pw.Page(
          pageFormat: const PdfPageFormat(480, 320),
          margin: const pw.EdgeInsets.all(20),
          build: (_) => pw.Column(
            children: [
              pw.Text('Inspection checklist — redacted fixture'),
              pw.Text('Original attachment: Inspection checklist.pdf'),
              pw.Image(pw.MemoryImage(photo), width: 120),
            ],
          ),
        ),
      );
    final sourceBytes = await sourcePdf.save();
    final sourcePath = '$directory/Inspection checklist.pdf';
    File(sourcePath).writeAsBytesSync(sourceBytes);
    final raster = await Process.run('pdftoppm', [
      '-png',
      '-singlefile',
      '-scale-to',
      '700',
      sourcePath,
      '$directory/attachment-preview',
    ]);
    expect(raster.exitCode, 0, reason: '${raster.stderr}');
    final preview = File('$directory/attachment-preview.png').readAsBytesSync();
    final original = NoteDocument.fromJson({
      'page': {
        'width': 1000,
        'background': {'kind': 'blank'},
      },
      'items': [
        // Ink is intentionally stored before the report, so order cannot hide it.
        stroke(
          'review-mark',
          100,
          220,
          length: 700,
          width: 12,
          color: '#DC2626FF',
        ),
        {
          'id': 'heading',
          'kind': 'text',
          'x': 30,
          'y': 30,
          'width': 900,
          'height': 60,
          'spans': [
            {
              'text': 'Quarterly inspection — reviewed figures',
              'size': 26,
              'bold': true,
            },
          ],
        },
        {
          'id': 'report',
          'kind': 'reports_embed',
          'project': 'annotations',
          'report_id': 'fixture-report',
          'dataset_id': 'fixture-data',
          'mode': 'live',
          'source': 'upload',
          'x': 30,
          'y': 110,
          'width': 900,
          'height': 330,
        },
        {
          'id': 'photo',
          'kind': 'image',
          'file_id': 'photo-file',
          'name': 'Site overview.png',
          'x': 30,
          'y': 470,
          'width': 350,
          'height': 180,
        },
        {
          'id': 'pdf',
          'kind': 'pdf_preview',
          'file_id': 'pdf-file',
          'name': 'Inspection checklist.pdf',
          'page': 1,
          'x': 410,
          'y': 470,
          'width': 520,
          'height': 260,
        },
        {
          'id': 'task',
          'kind': 'task_card',
          'task_id': 'fixture-task',
          'x': 30,
          'y': 770,
          'width': 900,
          'height': 170,
        },
      ],
    }, schema: DocumentSchema('note-original', 1));
    final typed = NoteDocument.fromJson({
      'blocks': [
        {
          'id': 'section',
          'kind': 'heading',
          'level': 1,
          'spans': [
            {'text': '1 Inspection findings'},
          ],
        },
        {
          'id': 'transcript',
          'kind': 'paragraph',
          'spans': [
            {
              'text':
                  'The inspection confirmed that the reviewed measurements match the attached chart. The handwritten annotation highlights the figures that require a second review. This transcript preserves the corrected wording and accompanies the original visual note.',
            },
          ],
        },
        {'id': 'typed-task', 'kind': 'task_card', 'task_id': 'fixture-task'},
        {
          'id': 'typed-photo',
          'kind': 'figure',
          'file_id': 'photo-file',
          'name': 'Site overview.png',
          'caption': [
            {'text': 'Site overview.png — source image'},
          ],
        },
        {
          'id': 'typed-pdf',
          'kind': 'pdf_preview',
          'file_id': 'pdf-file',
          'name': 'Inspection checklist.pdf',
          'page': 1,
        },
      ],
    }, schema: DocumentSchema('note-typed', 1));
    final font = pw.Font.ttf(
      File(
        'lib/presentation/frontend/assets/fonts/UbuntuSans-Variable.ttf',
      ).readAsBytesSync().buffer.asByteData(),
    );
    final output = await PdfExportMapper().export(
      title: 'Inspection review',
      slug: 'inspection-review',
      original: original,
      typed: typed,
      options: const PdfExportOptions(
        mode: PdfExportMode.both,
        continueWithPlaceholders: true,
        attachmentNames: {
          'photo-file': 'Site overview.png',
          'pdf-file': 'Inspection checklist.pdf',
        },
      ),
      reportImages: {
        jsonEncode(['fixture-report', '', '', 'fixture-data', 'live', '']):
            chartPng,
      },
      attachments: {'photo-file': photo, 'pdf-file': sourceBytes},
      availableFileIds: {'photo-file', 'pdf-file'},
      pdfPreviews: {'pdf-file': preview},
      taskSummaries: {
        'fixture-task': const TaskSummary(
          taskId: 'fixture-task',
          title: 'Verify marked chart values',
          description:
              'Compare the source attachment and confirm the four measured categories before publishing the inspection.',
          dueDate: '2026-12-15',
          completed: false,
        ),
      },
      baseFont: font,
      boldFont: font,
    );
    for (final pdf in output.pdfs) {
      final path = '$directory/$prefix-${pdf.filename}';
      File(path).writeAsBytesSync(pdf.bytes);
      final rendered = await Process.run('pdftoppm', [
        '-png',
        '-r',
        '85',
        path,
        '$directory/$prefix-${pdf.filename.replaceAll('.pdf', '')}',
      ]);
      expect(rendered.exitCode, 0, reason: '${rendered.stderr}');
    }
  });
}
