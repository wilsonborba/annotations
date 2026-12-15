import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:annotations_shared/app.dart';
import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/core/strings.dart';
import 'package:annotations_shared/dal/local/sqlite_note_store.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/models/reports_card_reference.dart';
import 'package:annotations_shared/domain/models/reports_embed_data.dart';
import 'package:annotations_shared/domain/services/local_note_store.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:annotations_shared/domain/services/pdf_export_mapper.dart';
import 'package:annotations_shared/domain/services/quiz_card_service.dart';
import 'package:annotations_shared/domain/services/task_card_service.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/presentation/frontend/components/controls.dart';
import 'package:annotations_shared/presentation/frontend/components/reports_embed_card.dart';
import 'package:flutter/rendering.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/handlers/export_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/reports_pdf_capture.dart';
import 'package:annotations_shared/presentation/frontend/widgets/export/export_dialog.dart';
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:reports_view/reports_view.dart';

import 'attachment_fixtures.dart' show usePdfiumInTests;
import 'design_goldens_test.dart' show loadAppFonts;
import 'fixtures.dart';
import 'pdf_raster.dart';

final _origSchema = DocumentSchema(DocumentFamily.original.schemaName, 1);
final _typedSchema = DocumentSchema(DocumentFamily.typed.schemaName, 1);

Future<ByteData> _reportsCaptureFont(String file) async => ByteData.sublistView(
  Uint8List.fromList(
    await File('lib/presentation/frontend/assets/fonts/$file').readAsBytes(),
  ),
);

Future<void> _loadReportsCaptureFonts() async {
  await loadAppFonts();
  await (FontLoader(ReportPalette.font)
        ..addFont(_reportsCaptureFont('UbuntuSans-Variable.ttf'))
        ..addFont(_reportsCaptureFont('UbuntuSans-Italic-Variable.ttf')))
      .load();
  await (FontLoader(ReportPalette.thaiFont)
        ..addFont(_reportsCaptureFont('IBMPlexSansThai-Regular.ttf'))
        ..addFont(_reportsCaptureFont('IBMPlexSansThai-SemiBold.ttf'))
        ..addFont(_reportsCaptureFont('IBMPlexSansThai-Bold.ttf')))
      .load();
}

ReportsEmbedData _chartData({int visits = 20, bool complete = true}) {
  const descriptor = DatasetDescriptor(
    datasetId: 'dataset',
    title: 'Visits',
    description: 'Visits by source',
    equation: null,
    fields: [
      FieldInfo(
        name: 'source',
        label: 'Source',
        type: 'string',
        role: 'dimension',
      ),
      FieldInfo(
        name: 'visits',
        label: 'Visits',
        type: 'integer',
        role: 'measure',
      ),
    ],
    filters: [],
    canView: true,
  );
  return ReportsEmbedData(
    state: ReportsEmbedState.readable,
    reference: const ReportsCardReference(
      project: 'project',
      report: 'report',
      dataset: 'dataset',
    ),
    descriptor: descriptor,
    page: DatasetPage(
      descriptor: descriptor,
      rows: [
        {'source': 'Direct', 'visits': visits},
        {'source': 'Search', 'visits': 13},
      ],
      offset: 0,
      limit: 5000,
      totalRows: complete ? 2 : 3,
    ),
    complete: complete,
  );
}

NoteDocument _originalDoc({List<Map<String, Object?>> items = const []}) =>
    NoteDocument.fromJson({
      'page': {
        'width': 1000,
        'background': {'kind': 'blank'},
      },
      'items': [
        {
          'id': 'txt_1',
          'kind': 'text',
          'x': 20,
          'y': 20,
          'width': 400,
          'height': 40,
          'spans': [
            {'text': 'Cell cycle notes'},
          ],
        },
        ...items,
      ],
    }, schema: _origSchema);

NoteDocument _typedDoc({List<Map<String, Object?>> blocks = const []}) =>
    NoteDocument.fromJson({
      'blocks': [
        {
          'id': 'h1',
          'kind': 'heading',
          'level': 1,
          'spans': [
            {'text': 'Cell cycle notes (typed)'},
          ],
        },
        ...blocks,
      ],
    }, schema: _typedSchema);

Future<ui.Image> _solidImage({int width = 180, int height = 250}) {
  final rec = ui.PictureRecorder();
  Canvas(rec).drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xFFFFFFFF),
  );
  return rec.endRecording().toImage(width, height);
}

Widget _host(
  Widget child, {
  Brightness brightness = Brightness.light,
  String locale = 'en',
}) => AppScope(
  preferences: Preferences()..locale = locale,
  service: fixtureService(),
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: appTheme(brightness),
    home: Material(child: child),
  ),
);

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!done()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Timed out waiting for condition');
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

class _MissingFileStore implements LocalNoteStore {
  _MissingFileStore([this.paired]);

  final LocalNote? paired;

  @override
  Future<LocalNote?> load(String id) async =>
      paired != null && id == paired!.id ? paired : null;

  @override
  Future<Uint8List?> readAttachment(String id) async => null;

  @override
  Future<LocalAttachment?> attachment(String id) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

LocalNote _pairedCandidate({
  required String id,
  required DocumentSchema schema,
  String? title = 'Biology Notes',
  String? accountId,
  String? serverNoteId,
}) {
  final now = DateTime.utc(2026);
  return LocalNote(
    id: id,
    schema: schema,
    document: schema.family == DocumentFamily.typed
        ? _typedDoc()
        : _originalDoc(),
    title: title,
    revision: 1,
    createdAt: now,
    updatedAt: now,
    syncState: LocalSyncState.local,
    accountId: accountId,
    serverNoteId: serverNoteId,
  );
}

void main() {
  late Directory cache;
  late Directory root;
  late SqliteNoteStore store;

  testWidgets(
    'PDF chart capture preserves the actual card geometry at wide and tall sizes',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      Future<(int, int, int, int)> orangeBox(ui.Image image) async {
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        var left = image.width, top = image.height, right = -1, bottom = -1;
        for (var y = 0; y < image.height; y++) {
          for (var x = 0; x < image.width; x++) {
            final at = (y * image.width + x) * 4;
            if ((bytes.getUint8(at) - 235).abs() < 8 &&
                (bytes.getUint8(at + 1) - 104).abs() < 8 &&
                (bytes.getUint8(at + 2) - 52).abs() < 8) {
              if (x < left) left = x;
              if (x > right) right = x;
              if (y < top) top = y;
              if (y > bottom) bottom = y;
            }
          }
        }
        expect(right, greaterThan(left));
        return (left, top, right, bottom);
      }

      Future<int> actionGlyphPixels(ui.Image image, Size size) async {
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        final scale = image.width / size.width;
        var count = 0;
        for (var y = (4 * scale).ceil(); y < (30 * scale).floor(); y++) {
          for (
            var x = ((size.width - 110) * scale).ceil();
            x < ((size.width - 8) * scale).floor();
            x++
          ) {
            final at = (y * image.width + x) * 4;
            if (bytes.getUint8(at) < 170 &&
                bytes.getUint8(at + 1) < 170 &&
                bytes.getUint8(at + 2) < 170 &&
                bytes.getUint8(at + 3) > 200) {
              count++;
            }
          }
        }
        return count;
      }

      for (final size in [
        const Size(800, 400),
        const Size(400, 600),
        const Size(260, 400),
      ]) {
        final key = GlobalKey();
        final data = _chartData();
        await tester.pumpWidget(
          MaterialApp(
            theme: appTheme(Brightness.dark),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: MediaQuery(
                  data: MediaQueryData(
                    size: size,
                    disableAnimations: true,
                    textScaler: TextScaler.noScaling,
                  ),
                  child: RepaintBoundary(
                    key: key,
                    child: SizedBox(
                      width: size.width,
                      height: size.height,
                      child: ReportsEmbedCard(
                        data: data,
                        loading: false,
                        snapshot: false,
                        language: 'en',
                        onOpen: () {},
                        onRefresh: () {},
                        onMagnify: () {},
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(seconds: 1));
        final boundary =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final screen = await tester.runAsync(
          () => boundary.toImage(pixelRatio: 1.25),
        );
        final captured = captureReportsPdfChart(
          key.currentContext!,
          data,
          size: size,
        );
        await tester.pump();
        final png = await tester.runAsync(() => captured);
        await tester.runAsync(() async {
          final codec = await ui.instantiateImageCodec(png!);
          final frame = await codec.getNextFrame();
          expect(
            (frame.image.width, frame.image.height),
            ((size.width * 1.25).round(), (size.height * 1.25).round()),
          );
          expect(await actionGlyphPixels(screen!, size), greaterThan(0));
          expect(
            await actionGlyphPixels(frame.image, size),
            0,
            reason:
                'Export keeps button slots but paints no inert action glyphs',
          );
          final actual = await orangeBox(screen);
          final exported = await orangeBox(frame.image);
          expect(
            exported,
            actual,
            reason:
                'Ink coordinates must address the same chart bars in the PDF',
          );
          screen.dispose();
          frame.image.dispose();
          codec.dispose();
        });
      }
    },
  );

  setUpAll(() async {
    await _loadReportsCaptureFonts();
    cache = usePdfiumInTests();
  });
  tearDownAll(() => cache.deleteSync(recursive: true));

  setUp(() async {
    root = await Directory.systemTemp.createTemp('export_test_');
    store = await SqliteNoteStore.open(root.path);
  });

  tearDown(() async {
    await store.close();
    await root.delete(recursive: true);
  });

  group('ExportHandler & B13 coverage', () {
    test(
      'headless note snapshot generates the validated PDF without preview rasterization',
      () async {
        final handler = ExportHandler(
          note: _pairedCandidate(id: 'headless-note', schema: _origSchema),
          store: store,
          renderPreview: false,
          renderPages: (_, _) async => throw StateError(
            'Headless generation must not rasterize a preview',
          ),
        );
        addTearDown(handler.dispose);
        await handler.build();
        expect(handler.stage, ExportStage.ready);
        expect(handler.preflight!.ok, isTrue);
        expect(handler.pages, isEmpty);
        final output = handler.output!.pdfs.single;
        expect(ascii.decode(output.bytes.take(4).toList()), '%PDF');
        final doc = await PdfDocument.openData(
          Uint8List.fromList(output.bytes),
        );
        try {
          expect(doc.pages, isNotEmpty);
          final text = await doc.pages.first.loadText();
          expect(text!.fullText, contains('Cell cycle notes'));
        } finally {
          doc.dispose();
        }
      },
    );

    test('partial Report row labels are fully localized', () {
      expect(
        partialReportRowsLabel(1, 3, 'en'),
        'Report has partial data: 1 of 3 rows',
      );
      expect(
        partialReportRowsLabel(1, 3, 'pt-BR'),
        'O relatório tem dados parciais: 1 de 3 linhas',
      );
      expect(
        partialReportRowsLabel(1, 3, 'th'),
        'รายงานมีข้อมูลบางส่วน: 1 จาก 3 แถว',
      );
    });

    testWidgets(
      'bound Reports PDF capture failure reaches the existing failed-chart placeholder',
      (tester) async {
        const contextKey = Key('reports-unresolved-pdf-context');
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                key: contextKey,
                builder: (_) => const SizedBox.shrink(),
              ),
            ),
          ),
        );
        final context = tester.element(find.byKey(contextKey));
        final basePage = _chartData().page!;
        final boundPage = DatasetPage(
          descriptor: basePage.descriptor,
          rows: basePage.rows,
          offset: basePage.offset,
          limit: basePage.limit,
          totalRows: basePage.totalRows,
          visual: const CardVisualBinding(
            template: 'missing-template',
            version: 4,
            mapping: {
              'category': ['source'],
              'value': ['visits'],
            },
          ),
        );
        final data = ReportsEmbedData(
          state: ReportsEmbedState.readable,
          reference: const ReportsCardReference(
            project: 'project',
            report: 'report',
            dataset: 'dataset',
          ),
          descriptor: boundPage.descriptor,
          page: boundPage,
        );
        final note = LocalNote(
          id: 'unresolved-bound-report',
          schema: _origSchema,
          document: _originalDoc(
            items: [
              {
                'id': 'report-card',
                'kind': 'reports_embed',
                'x': 20,
                'y': 80,
                'width': 500,
                'height': 300,
                'report_id': 'report',
                'project_slug': 'project',
                'report_slug': 'report',
                'dataset_id': 'dataset',
                'mode': 'live',
                'source': 'link',
              },
            ],
          ),
          title: 'Unresolved Report',
          revision: 1,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
          syncState: LocalSyncState.local,
          accountId: null,
        );
        var renderAttempts = 0;
        var returnedPngs = 0;
        final handler = ExportHandler(
          note: note,
          store: _MissingFileStore(),
          loadReportsEmbed: (_) async => data,
          renderReportsChart:
              (
                loaded, {
                required partial,
                required snapshot,
                required size,
              }) async {
                renderAttempts++;
                final png = await captureReportsPdfChart(
                  context,
                  loaded,
                  size: size,
                );
                returnedPngs++;
                return png;
              },
        );
        addTearDown(handler.dispose);

        await tester.runAsync(() => handler.build(placeholders: false));

        expect(renderAttempts, 1);
        expect(returnedPngs, 0);
        expect(handler.stage, ExportStage.preflight);
        expect(handler.preflight!.issues.map((issue) => issue.kind), [
          'failed_chart',
        ]);
        expect(handler.output!.pdfs, isEmpty);
      },
    );

    testWidgets(
      'actual Reports VisualChooser capture paints above an opaque dialog',
      (tester) async {
        const thaiCopy =
            'ภาษาไทย: กิ่งไม้ดูแลต้นไม้ กิ๊ กี๊ กึ๊ กื๊ ปู่ ฟุ้ง อยู่ใกล้ผู้อื่นและอ่านข้อมูลทุกบรรทัดอย่างละเอียด เพื่อให้แน่ใจว่าเครื่องหมายสระและวรรณยุกต์ยังชัดเจนเมื่อพิมพ์รายงาน';
        const hostKey = Key('reports-capture-host');
        await tester.pumpWidget(
          MaterialApp(
            theme: appTheme(Brightness.dark),
            home: Scaffold(
              body: Builder(
                key: hostKey,
                builder: (_) => const Text('editor route'),
              ),
            ),
          ),
        );
        final editorContext = tester.element(find.byKey(hostKey));
        unawaited(
          showDialog<void>(
            context: editorContext,
            builder: (_) => const AlertDialog(title: Text('Export dialog')),
          ),
        );
        await tester.pumpAndSettle();

        final capture = captureReportsPdfChart(
          editorContext,
          _chartData(complete: false),
          language: 'pt-BR',
        );
        await tester.pump();
        final png = await tester.runAsync(() => capture);
        await tester.pumpAndSettle();

        expect(png, isNotNull);
        expect(png!.length, greaterThan(1000));
        final decoded = await tester.runAsync(() async {
          final codec = await ui.instantiateImageCodec(png);
          final frame = await codec.getNextFrame();
          final rgba = await frame.image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final dimensions = (frame.image.width, frame.image.height);
          codec.dispose();
          frame.image.dispose();
          return (dimensions, rgba!.buffer.asUint8List());
        });
        expect(decoded!.$1, (900, 650));
        var darkPartialCaptionPixels = 0;
        for (var y = 0; y < 40; y++) {
          for (var x = 0; x < 900; x++) {
            final offset = (y * 900 + x) * 4;
            if (decoded.$2[offset + 3] > 0 &&
                decoded.$2[offset] < 128 &&
                decoded.$2[offset + 1] < 128 &&
                decoded.$2[offset + 2] < 128) {
              darkPartialCaptionPixels++;
            }
          }
        }
        expect(
          darkPartialCaptionPixels,
          greaterThan(20),
          reason: 'partial warning stays legible against the print palette',
        );
        var orangeChartPixels = 0;
        for (var i = 0; i < decoded.$2.length; i += 4) {
          final r = decoded.$2[i], g = decoded.$2[i + 1];
          final b = decoded.$2[i + 2];
          if (r > 200 && g > 90 && g < 190 && b < 130) {
            orangeChartPixels++;
          }
        }
        expect(
          orangeChartPixels,
          greaterThan(20),
          reason: 'the captured PNG must contain real chart series pixels',
        );

        final changedCapture = captureReportsPdfChart(
          editorContext,
          _chartData(visits: 50, complete: false),
          language: 'pt-BR',
        );
        await tester.pump();
        final changedPng = await tester.runAsync(() => changedCapture);
        await tester.pumpAndSettle();
        expect(changedPng, isNot(orderedEquals(png)));

        Navigator.of(editorContext).pop();
        await tester.pumpAndSettle();

        final note = LocalNote(
          id: 'captured-chart-note',
          schema: _origSchema,
          document: _originalDoc(
            items: [
              {
                'id': 'thai-copy',
                'kind': 'text',
                'x': 20,
                'y': 68,
                'width': 720,
                'height': 120,
                'spans': [
                  {'text': thaiCopy},
                ],
              },
              {
                'id': 'report-card',
                'kind': 'reports_embed',
                'x': 20,
                'y': 220,
                'width': 500,
                'height': 300,
                'report_id': 'report',
                'project_slug': 'project',
                'report_slug': 'report',
                'dataset_id': 'dataset',
                'mode': 'snapshot',
                'source': 'link',
                'snapshot_id': 'snapshot-1',
                'captured_at': 1795520000,
              },
            ],
          ),
          title: 'Captured chart',
          revision: 1,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
          syncState: LocalSyncState.local,
          accountId: null,
        );
        final typedNote = LocalNote(
          id: 'captured-chart-note__typed',
          schema: _typedSchema,
          document: _typedDoc(
            blocks: [
              {
                'id': 'thai-copy',
                'kind': 'paragraph',
                'spans': [
                  {'text': thaiCopy},
                ],
              },
              {
                'id': 'report-card',
                'kind': 'reports_embed',
                'report_id': 'report',
                'project_slug': 'project',
                'report_slug': 'report',
                'dataset_id': 'dataset',
                'mode': 'snapshot',
                'source': 'link',
                'snapshot_id': 'snapshot-1',
                'captured_at': 1795520000,
              },
            ],
          ),
          title: 'Captured chart',
          revision: 1,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
          syncState: LocalSyncState.local,
          accountId: null,
        );
        final previewInputs = <Uint8List>[];
        final savePath = '${root.path}/captured-chart.zip';
        var selectedData = _chartData(complete: false);
        var selectedPng = png;
        final handler = ExportHandler(
          note: note,
          pairedNote: typedNote,
          store: _MissingFileStore(),
          loadReportsEmbed: (_) async => selectedData,
          renderReportsChart:
              (_, {required partial, required snapshot, required size}) async {
                expect(partial, isTrue);
                return selectedPng;
              },
          renderPages: (bytes, max) async {
            previewInputs.add(Uint8List.fromList(bytes));
            return renderPdfPages(bytes, max);
          },
          saveLocation: (_) async => savePath,
        );
        handler.mode = PdfExportMode.both;
        addTearDown(handler.dispose);
        await tester.runAsync(() => handler.build());
        expect(handler.stage, ExportStage.preflight);
        expect(
          handler.preflight!.issues.map((issue) => issue.kind),
          contains('partial_chart'),
        );
        await tester.runAsync(() => handler.build(placeholders: true));
        expect(handler.stage, ExportStage.ready);
        expect(handler.output!.pdfs, hasLength(2));
        expect(handler.output!.engine, 'pdf');
        expect(handler.needsZip, isTrue);
        expect(previewInputs, hasLength(2));
        for (var index = 0; index < handler.output!.pdfs.length; index++) {
          expect(
            previewInputs[index],
            orderedEquals(handler.output!.pdfs[index].bytes),
          );
        }
        expect(handler.previewPdfs, hasLength(2));
        final previewImage = handler.previewPdfs.first.pages.first;
        final previewPixels = await tester.runAsync(() async {
          final rgba = await previewImage.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          return rgba!.buffer.asUint8List();
        });
        var previewOrangePixels = 0;
        for (var i = 0; i < previewPixels!.length; i += 4) {
          final r = previewPixels[i], g = previewPixels[i + 1];
          final b = previewPixels[i + 2];
          if (r > 200 && g > 90 && g < 190 && b < 130) {
            previewOrangePixels++;
          }
        }
        expect(previewOrangePixels, greaterThan(20));
        final zipBytes = handler.bytes();
        final firstPdfBytes = handler.output!.pdfs
            .map((pdf) => Uint8List.fromList(pdf.bytes))
            .toList();
        for (final pdf in handler.output!.pdfs) {
          final pdfRaster = await tester.runAsync(
            () => PdfRaster.page(pdf.bytes),
          );
          expect(
            pdfRaster!.count(
              (r, g, b) => r > 200 && g > 90 && g < 190 && b < 130,
            ),
            greaterThan(20),
            reason: '${pdf.filename} must contain the Reports chart image',
          );
        }
        for (var index = 0; index < handler.output!.pdfs.length; index++) {
          final pdf = handler.output!.pdfs[index];
          final textPath = '${root.path}/thai-chart-$index.pdf';
          await tester.runAsync(
            () => File(textPath).writeAsBytes(pdf.bytes, flush: true),
          );
          final extracted = await tester.runAsync(() async {
            final result = await Process.run('pdftotext', [textPath, '-']);
            if (result.exitCode != 0) {
              throw StateError('pdftotext failed: ${result.stderr}');
            }
            return result.stdout as String;
          });
          final normalizedText = extracted!.replaceAll(RegExp(r'\s+'), '');
          expect(normalizedText, contains('กิ่งไม้'));
          expect(normalizedText, contains('วรรณยุกต์'));
          expect(normalizedText, contains('กิ๊'));
          expect(normalizedText, contains('กี๊'));
          expect(normalizedText, contains('กึ๊'));
          expect(normalizedText, contains('กื๊'));
          expect(normalizedText, contains('ปู่'));
          expect(normalizedText, contains('ฟุ้ง'));
        }
        expect(await tester.runAsync(handler.save), isTrue);
        final savedZipBytes = File(savePath).readAsBytesSync();
        var archive = ZipDecoder().decodeBytes(zipBytes);
        var savedArchive = ZipDecoder().decodeBytes(savedZipBytes);
        final expectedEntries =
            handler.output!.pdfs.map((pdf) => pdf.filename).toList()..sort();
        expect(
          archive.files.map((entry) => entry.name).toList()..sort(),
          expectedEntries,
        );
        expect(
          savedArchive.files.map((entry) => entry.name).toList()..sort(),
          expectedEntries,
        );
        for (final pdf in handler.output!.pdfs) {
          final generatedPdf = archive.files.singleWhere(
            (file) => file.name == pdf.filename,
          );
          final savedPdf = savedArchive.files.singleWhere(
            (file) => file.name == pdf.filename,
          );
          expect(generatedPdf.content as List<int>, orderedEquals(pdf.bytes));
          expect(savedPdf.content as List<int>, orderedEquals(pdf.bytes));
        }

        selectedData = _chartData(visits: 50, complete: false);
        selectedPng = changedPng!;
        await tester.runAsync(() => handler.build(placeholders: true));
        expect(handler.stage, ExportStage.ready);
        expect(previewInputs, hasLength(4));
        for (var index = 0; index < handler.output!.pdfs.length; index++) {
          expect(
            previewInputs[index + 2],
            orderedEquals(handler.output!.pdfs[index].bytes),
          );
          expect(
            handler.output!.pdfs[index].bytes,
            isNot(orderedEquals(firstPdfBytes[index])),
            reason: 'changing selected Reports rows changes each saved chart',
          );
        }
        final updatedZip = handler.bytes();
        expect(await tester.runAsync(handler.save), isTrue);
        final savedUpdatedZipBytes = File(savePath).readAsBytesSync();
        archive = ZipDecoder().decodeBytes(updatedZip);
        savedArchive = ZipDecoder().decodeBytes(savedUpdatedZipBytes);
        for (final pdf in handler.output!.pdfs) {
          final generatedPdf = archive.files.singleWhere(
            (file) => file.name == pdf.filename,
          );
          final savedPdf = savedArchive.files.singleWhere(
            (file) => file.name == pdf.filename,
          );
          expect(generatedPdf.content as List<int>, orderedEquals(pdf.bytes));
          expect(savedPdf.content as List<int>, orderedEquals(pdf.bytes));
        }
        final evidencePath =
            Platform.environment['ANNOTATIONS_PDF_EVIDENCE_DIR'];
        if (evidencePath != null && evidencePath.isNotEmpty) {
          final evidence = Directory(evidencePath);
          await tester.runAsync(() => evidence.create(recursive: true));
          final outputPdf = handler.output!.pdfs.first.bytes;
          final typedPdf = handler.output!.pdfs.last.bytes;
          Future<void> writeArtifact(String name, List<int> bytes) async {
            await tester.runAsync(
              () => File(
                '${evidence.path}/$name',
              ).writeAsBytes(bytes, flush: true),
            );
          }

          await writeArtifact('reports-chart.png', selectedPng);
          await writeArtifact('reports-original.pdf', outputPdf);
          await writeArtifact('reports-preview-original.pdf', previewInputs[2]);
          await writeArtifact('reports-typed.pdf', typedPdf);
          await writeArtifact('reports-preview-typed.pdf', previewInputs[3]);
          await writeArtifact('reports-chart.zip', savedUpdatedZipBytes);

          final nativeControl = await tester.runAsync(() async {
            final regular = Uint8List.fromList(
              File(
                'lib/presentation/frontend/assets/fonts/IBMPlexSansThai-Regular.ttf',
              ).readAsBytesSync(),
            );
            final bold = Uint8List.fromList(
              File(
                'lib/presentation/frontend/assets/fonts/IBMPlexSansThai-Bold.ttf',
              ).readAsBytesSync(),
            );
            return PdfExportMapper().export(
              title: 'Captured chart',
              slug: 'thai-native-control',
              original: _originalDoc(
                items: [
                  {
                    'id': 'thai-copy',
                    'kind': 'text',
                    'x': 20,
                    'y': 68,
                    'width': 720,
                    'height': 120,
                    'spans': [
                      {'text': thaiCopy},
                    ],
                  },
                ],
              ),
              typed: _typedDoc(
                blocks: [
                  {
                    'id': 'thai-copy',
                    'kind': 'paragraph',
                    'spans': [
                      {'text': thaiCopy},
                    ],
                  },
                ],
              ),
              options: const PdfExportOptions(mode: PdfExportMode.both),
              regularFontBytes: regular,
              boldFontBytes: bold,
            );
          });
          expect(nativeControl!.engine, 'krilla');
          expect(nativeControl.pdfs, hasLength(2));
          for (final control in nativeControl.pdfs) {
            final controlPath = '${root.path}/${control.filename}';
            await tester.runAsync(
              () => File(controlPath).writeAsBytes(control.bytes, flush: true),
            );
            final controlText = await tester.runAsync(() async {
              final result = await Process.run('pdftotext', [controlPath, '-']);
              if (result.exitCode != 0) {
                throw StateError('pdftotext failed: ${result.stderr}');
              }
              return result.stdout as String;
            });
            final normalizedControl = controlText!.replaceAll(
              RegExp(r'\s+'),
              '',
            );
            expect(normalizedControl, contains('กิ๊'));
            expect(normalizedControl, contains('กี๊'));
            expect(normalizedControl, contains('กึ๊'));
            expect(normalizedControl, contains('กื๊'));
            expect(normalizedControl, contains('ปู่'));
            expect(normalizedControl, contains('ฟุ้ง'));
          }
          await writeArtifact(
            'reports-native-original.pdf',
            nativeControl.pdfs.first.bytes,
          );
          await writeArtifact(
            'reports-native-typed.pdf',
            nativeControl.pdfs.last.bytes,
          );
          final rasterized = await tester.runAsync(
            () => Process.run('pdftoppm', [
              '-png',
              '-r',
              '96',
              '-f',
              '1',
              '-l',
              '1',
              '-singlefile',
              '${evidence.path}/reports-original.pdf',
              '${evidence.path}/reports-raster',
            ]),
          );
          if (rasterized == null || rasterized.exitCode != 0) {
            throw StateError('pdftoppm could not rasterize the saved PDF.');
          }
          final typedRasterized = await tester.runAsync(
            () => Process.run('pdftoppm', [
              '-png',
              '-r',
              '96',
              '-f',
              '1',
              '-l',
              '1',
              '-singlefile',
              '${evidence.path}/reports-typed.pdf',
              '${evidence.path}/reports-typed-raster',
            ]),
          );
          if (typedRasterized == null || typedRasterized.exitCode != 0) {
            throw StateError('pdftoppm could not rasterize typed saved PDF.');
          }
          for (final control in nativeControl.pdfs) {
            final output = control.filename.contains('original')
                ? 'reports-native-original'
                : 'reports-native-typed';
            final result = await tester.runAsync(
              () => Process.run('pdftoppm', [
                '-png',
                '-r',
                '96',
                '-f',
                '1',
                '-l',
                '1',
                '-singlefile',
                '${evidence.path}/$output.pdf',
                '${evidence.path}/$output',
              ]),
            );
            if (result == null || result.exitCode != 0) {
              throw StateError('pdftoppm could not rasterize native control.');
            }
          }
        }
      },
    );

    test('missing file preflight uses its saved file name', () {
      final schema = _origSchema;
      final note = LocalNote(
        id: 'file-note',
        schema: schema,
        document: NoteDocument.fromJson({
          'page': {
            'width': 1000,
            'background': {'kind': 'blank'},
          },
          'items': [
            {
              'id': 'img_1',
              'kind': 'image',
              'x': 10,
              'y': 10,
              'width': 100,
              'height': 100,
              'file_id': 'missing-file-id',
              'name': 'lecture-slides.pdf',
            },
          ],
        }, schema: schema),
        title: 'File note',
        revision: 1,
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
        syncState: LocalSyncState.local,
        accountId: null,
      );
      final handler = ExportHandler(note: note, store: _MissingFileStore());
      expect(
        handler.issueTarget(
          const PdfPreflightIssue(
            kind: 'missing_file',
            refId: 'missing-file-id',
            message: 'missing',
          ),
        ),
        'lecture-slides.pdf',
      );
      handler.dispose();
    });

    test('public export never loads or captures Reports data', () async {
      var loads = 0;
      var captures = 0;
      final note = LocalNote(
        id: 'public-note',
        schema: _origSchema,
        document: _originalDoc(
          items: [
            {
              'id': 'report-card',
              'kind': 'reports_embed',
              'x': 20,
              'y': 80,
              'width': 300,
              'height': 100,
              'report_id': 'report',
              'project_slug': 'project',
              'report_slug': 'report',
              'dataset_id': 'dataset',
              'mode': 'live',
              'source': 'link',
            },
          ],
        ),
        title: 'Public note',
        revision: 1,
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
        syncState: LocalSyncState.local,
        accountId: null,
      );
      final handler = ExportHandler(
        note: note,
        store: _MissingFileStore(),
        audience: PdfAudience.public,
        loadReportsEmbed: (_) async {
          loads++;
          throw StateError('public source access is forbidden');
        },
        renderReportsChart:
            (_, {required partial, required snapshot, required size}) async {
              captures++;
              return Uint8List.fromList([1, 2, 3]);
            },
        renderPages: (_, _) async => [await _solidImage()],
      );

      await handler.build();

      expect(loads, 0);
      expect(captures, 0);
      expect(handler.stage, ExportStage.ready);
      expect(
        latin1.decode(handler.output!.pdfs.single.bytes, allowInvalid: true),
        isNot(contains('/Subtype /Image')),
      );
      handler.dispose();
    });

    test(
      'partial Reports rows need explicit continue and preview same PDF bytes',
      () async {
        const reference = ReportsCardReference(
          project: 'project',
          report: 'report',
          dataset: 'dataset',
        );
        const descriptor = DatasetDescriptor(
          datasetId: 'dataset',
          title: 'Visits',
          description: 'Visits by source',
          equation: null,
          fields: [
            FieldInfo(
              name: 'source',
              label: 'Source',
              type: 'string',
              role: 'dimension',
            ),
            FieldInfo(
              name: 'visits',
              label: 'Visits',
              type: 'integer',
              role: 'measure',
            ),
          ],
          filters: [],
          canView: true,
        );
        const page = DatasetPage(
          descriptor: descriptor,
          rows: [
            {'source': 'Direct', 'visits': 20},
          ],
          offset: 0,
          limit: 5000,
          totalRows: 2,
        );
        const reportData = ReportsEmbedData(
          state: ReportsEmbedState.readable,
          reference: reference,
          descriptor: descriptor,
          page: page,
          complete: false,
        );
        final note = LocalNote(
          id: 'partial-report-note',
          schema: _origSchema,
          document: _originalDoc(
            items: [
              {
                'id': 'report-card',
                'kind': 'reports_embed',
                'x': 20,
                'y': 80,
                'width': 500,
                'height': 300,
                'report_id': 'report',
                'project_slug': 'project',
                'report_slug': 'report',
                'dataset_id': 'dataset',
                'mode': 'snapshot',
                'source': 'link',
                'snapshot_id': 'snapshot-1',
                'captured_at': 1795520000,
              },
            ],
          ),
          title: 'Report note',
          revision: 1,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
          syncState: LocalSyncState.local,
          accountId: null,
        );
        final png = Uint8List.fromList(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==',
          ),
        );
        final partialFlags = <bool>[];
        Uint8List? previewInput;
        var loadCalls = 0;
        final handler = ExportHandler(
          note: note,
          store: _MissingFileStore(),
          loadReportsEmbed: (_) async {
            loadCalls++;
            if (loadCalls == 1) {
              return const ReportsEmbedData(
                state: ReportsEmbedState.unavailable,
                reference: null,
              );
            }
            return reportData;
          },
          renderReportsChart:
              (_, {required partial, required snapshot, required size}) async {
                partialFlags.add(partial);
                return png;
              },
          renderPages: (bytes, _) async {
            previewInput = Uint8List.fromList(bytes);
            return [await _solidImage()];
          },
        );

        await handler.build(placeholders: false);
        expect(handler.stage, ExportStage.preflight);
        expect(handler.preflight!.issues.map((issue) => issue.kind), [
          'failed_chart',
        ]);
        expect(handler.output!.pdfs, isEmpty);

        await handler.build(placeholders: false);
        expect(handler.stage, ExportStage.preflight);
        expect(handler.preflight!.issues.map((issue) => issue.kind), [
          'partial_chart',
        ]);

        await handler.build(placeholders: true);
        expect(handler.stage, ExportStage.ready);
        expect(loadCalls, 3);
        expect(partialFlags, [true, true]);
        expect(handler.output!.engine, 'pdf');
        expect(previewInput, orderedEquals(handler.output!.pdfs.single.bytes));
        expect(
          latin1.decode(handler.output!.pdfs.single.bytes, allowInvalid: true),
          contains('/Subtype/Image'),
        );
        handler.dispose();
      },
    );
    test('Both is limited to the saved transcription pair', () {
      final original = _pairedCandidate(
        id: 'n1',
        schema: _origSchema,
        accountId: 'account-a',
        serverNoteId: 'server-note-a',
      );
      final validTyped = _pairedCandidate(
        id: 'n1__typed',
        schema: _typedSchema,
        accountId: null,
      );
      final valid = ExportHandler(
        note: original,
        pairedNote: validTyped,
        store: _MissingFileStore(),
      );
      expect(valid.modes, contains(PdfExportMode.both));
      valid.dispose();

      final renamedTyped = ExportHandler(
        note: original,
        pairedNote: _pairedCandidate(
          id: 'n1__typed',
          schema: _typedSchema,
          title: 'Renamed typed view',
        ),
        store: _MissingFileStore(),
      );
      expect(renamedTyped.modes, contains(PdfExportMode.both));
      renamedTyped.dispose();

      final suffixedOriginal = ExportHandler(
        note: _pairedCandidate(id: 'note__typed', schema: _origSchema),
        pairedNote: _pairedCandidate(
          id: 'note__typed__typed',
          schema: _typedSchema,
        ),
        store: _MissingFileStore(),
      );
      expect(suffixedOriginal.modes, contains(PdfExportMode.both));
      suffixedOriginal.dispose();

      for (final unrelated in [
        _pairedCandidate(
          id: 'n1__typed',
          schema: _typedSchema,
          accountId: 'account-b',
        ),
        _pairedCandidate(
          id: 'n1__typed',
          schema: _typedSchema,
          serverNoteId: 'different-cloud-note',
        ),
        _pairedCandidate(id: 'custom-typed-id', schema: _typedSchema),
        _pairedCandidate(id: 'n1__typed', schema: _origSchema),
      ]) {
        final handler = ExportHandler(
          note: original,
          pairedNote: unrelated,
          store: _MissingFileStore(),
        );
        expect(
          handler.modes,
          isNot(contains(PdfExportMode.both)),
          reason:
              'unrelated ${unrelated.id}, ${unrelated.title}, '
              '${unrelated.accountId}, ${unrelated.serverNoteId}',
        );
        handler.dispose();
      }
    });

    testWidgets(
      'paired representation enables Original/Typed/Both, builds two PDFs, previews both, and zips both without companions',
      (tester) async {
        late LocalNote orig;
        late String savePath;
        await tester.runAsync(() async {
          orig = await store.save(
            LocalNoteDraft(
              id: 'n1',
              schema: _origSchema,
              document: _originalDoc(),
              title: 'Biology Notes',
            ),
          );
          await store.save(
            LocalNoteDraft(
              id: 'n1__typed',
              schema: _typedSchema,
              document: _typedDoc(),
              title: 'Biology Notes',
            ),
          );
          savePath = '${root.path}/out.zip';
        });

        final handler = ExportHandler(
          note: orig,
          store: store,
          saveLocation: (_) async => savePath,
        );
        addTearDown(handler.dispose);

        await tester.runAsync(() => handler.build());
        expect(handler.modes, const [
          PdfExportMode.original,
          PdfExportMode.typed,
          PdfExportMode.both,
        ]);
        expect(handler.mode, PdfExportMode.original);
        expect(handler.needsZip, isFalse);
        expect(handler.fileName, 'biology-notes-original.pdf');
        expect(handler.previewPdfs.length, 1);

        await tester.runAsync(() async {
          handler.choose(mode: PdfExportMode.both);
          while (handler.stage == ExportStage.working) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
        });

        expect(handler.stage, ExportStage.ready);
        expect(handler.output?.pdfs.length, 2);
        expect(handler.output?.companions, isEmpty);
        expect(handler.needsZip, isTrue);
        expect(handler.fileName, 'biology-notes.zip');
        expect(handler.previewPdfs.map((g) => g.filename).toList(), [
          'biology-notes-original.pdf',
          'biology-notes-typed.pdf',
        ]);
        expect(handler.pages.length, greaterThanOrEqualTo(2));
        await tester.runAsync(() async {
          for (var index = 0; index < handler.output!.pdfs.length; index++) {
            final document = await PdfDocument.openData(
              handler.output!.pdfs[index].bytes,
            );
            expect(
              handler.previewPdfs[index].pages.length,
              document.pages.length,
              reason: '${handler.output!.pdfs[index].filename} preview count',
            );
            await document.dispose();
          }
        });

        final saved = await tester.runAsync(() => handler.save());
        expect(saved, isTrue);
        final archive = ZipDecoder().decodeBytes(
          File(savePath).readAsBytesSync(),
        );
        final names = archive.files.map((f) => f.name).toSet();
        expect(names, {
          'biology-notes-original.pdf',
          'biology-notes-typed.pdf',
        });
        for (final f in archive.files) {
          expect(utf8.decode((f.content as List<int>).sublist(0, 5)), '%PDF-');
        }
      },
    );

    testWidgets(
      'renderPdfPages throws on invalid PDF and on empty/null render failures instead of silent ready',
      (tester) async {
        Object? pdfError;
        await tester.runAsync(() async {
          try {
            await renderPdfPages(Uint8List.fromList([1, 2, 3, 4]), 400);
          } catch (e) {
            pdfError = e;
          }
        });
        expect(pdfError, isNotNull);

        late LocalNote orig;
        await tester.runAsync(() async {
          orig = await store.save(
            LocalNoteDraft(
              id: 'n_fail',
              schema: _origSchema,
              document: _originalDoc(),
              title: 'Fail check',
            ),
          );
          await store.save(
            LocalNoteDraft(
              id: 'n_fail__typed',
              schema: _typedSchema,
              document: _typedDoc(),
              title: 'Fail check',
            ),
          );
        });

        final partialImages = <ui.Image>[];
        var call = 0;
        final handler = ExportHandler(
          note: orig,
          store: store,
          renderPages: (bytes, maxPixels) async {
            call++;
            if (call == 1) {
              final img = await _solidImage();
              partialImages.add(img);
              return [img];
            }
            // Second PDF fails in Both mode: must dispose PDF #1's image and mark failed.
            return const [];
          },
        )..mode = PdfExportMode.both;
        addTearDown(handler.dispose);

        await tester.runAsync(() => handler.build());
        expect(handler.stage, ExportStage.failed);
        expect(handler.pages, isEmpty);
        expect(partialImages.single.debugDisposed, isTrue);
      },
    );

    testWidgets(
      'rapid overlapping choose() discards stale build and disposes superseded images cleanly',
      (tester) async {
        late LocalNote orig;
        await tester.runAsync(() async {
          orig = await store.save(
            LocalNoteDraft(
              id: 'n_race',
              schema: _origSchema,
              document: _originalDoc(),
              title: 'Race check',
            ),
          );
        });

        late Completer<List<ui.Image>> slow;
        late Completer<List<ui.Image>> fast;
        late Completer<void> call1;
        late Completer<void> call2;
        late ui.Image staleImage;
        late ui.Image freshImage;
        var calls = 0;
        final handler = ExportHandler(
          note: orig,
          store: store,
          renderPages: (bytes, maxPixels) {
            calls++;
            if (calls == 1) {
              call1.complete();
              return slow.future;
            }
            call2.complete();
            return fast.future;
          },
        );
        addTearDown(handler.dispose);

        await tester.runAsync(() async {
          slow = Completer<List<ui.Image>>();
          fast = Completer<List<ui.Image>>();
          call1 = Completer<void>();
          call2 = Completer<void>();
          final firstBuild = handler.build();
          await call1.future.timeout(
            const Duration(seconds: 5),
            onTimeout: () => throw TimeoutException(
              'call1=${call1.isCompleted} calls=$calls stage=${handler.stage}',
            ),
          );

          final secondBuild = handler.choose(
            paper: PdfPaperSize.letter,
            orientation: PdfOrientation.landscape,
          );
          await call2.future.timeout(const Duration(seconds: 5));

          staleImage = await _solidImage(width: 100, height: 140);
          freshImage = await _solidImage(width: 240, height: 180);

          fast.complete([freshImage]);
          await secondBuild.timeout(const Duration(seconds: 5));
          expect(handler.stage, ExportStage.ready);
          expect(handler.pages, [freshImage]);
          expect(freshImage.debugDisposed, isFalse);

          slow.complete([staleImage]);
          await firstBuild.timeout(const Duration(seconds: 5));

          // Older slow run did not overwrite newer output and disposed its own image.
          expect(handler.stage, ExportStage.ready);
          expect(handler.pages, [freshImage]);
          expect(handler.paper, PdfPaperSize.letter);
          expect(handler.orientation, PdfOrientation.landscape);
          expect(staleImage.debugDisposed, isTrue);
          expect(freshImage.debugDisposed, isFalse);
        });
      },
    );

    testWidgets(
      'save cancel and write failure preserve ready stage without silent loss',
      (tester) async {
        late LocalNote orig;
        await tester.runAsync(() async {
          orig = await store.save(
            LocalNoteDraft(
              id: 'n_save',
              schema: _origSchema,
              document: _originalDoc(),
              title: 'Save test',
            ),
          );
        });

        String? targetPath;
        final handler = ExportHandler(
          note: orig,
          store: store,
          renderPages: (_, _) async => [await _solidImage()],
          saveLocation: (_) async => targetPath,
        );
        addTearDown(handler.dispose);
        await tester.runAsync(() => handler.build());
        expect(handler.stage, ExportStage.ready);

        // User cancels save dialog: remains ready with no error.
        targetPath = null;
        expect(await tester.runAsync(() => handler.save()), isFalse);
        expect(handler.stage, ExportStage.ready);
        expect(handler.saveError, isFalse);

        // Save path write failure: sets saveError while keeping ready stage for retry.
        targetPath = '${root.path}/missing_dir/cannot_write.pdf';
        expect(await tester.runAsync(() => handler.save()), isFalse);
        expect(handler.stage, ExportStage.ready);
        expect(handler.saveError, isTrue);

        // A failed platform save picker also reports the error and remains retryable.
        var pickerFails = true;
        final pickerHandler = ExportHandler(
          note: orig,
          store: store,
          renderPages: (_, _) async => [await _solidImage()],
          saveLocation: (_) async {
            if (pickerFails) throw StateError('save picker failed');
            return targetPath;
          },
        );
        addTearDown(pickerHandler.dispose);
        await tester.runAsync(() => pickerHandler.build());
        expect(await tester.runAsync(() => pickerHandler.save()), isFalse);
        expect(pickerHandler.stage, ExportStage.ready);
        expect(pickerHandler.saveError, isTrue);
        pickerFails = false;

        // Retry with valid path succeeds.
        final validPath = '${root.path}/ok.pdf';
        targetPath = validPath;
        expect(await tester.runAsync(() => handler.save()), isTrue);
        expect(handler.stage, ExportStage.saved);
        expect(handler.saveError, isFalse);
        expect(File(validPath).existsSync(), isTrue);
      },
    );

    testWidgets('owner invalidation clears a ready PDF and preview', (
      tester,
    ) async {
      final note = (await tester.runAsync(
        () => store.save(
          LocalNoteDraft(
            id: 'n_invalidate_ready',
            schema: _origSchema,
            document: _originalDoc(),
            title: 'Invalidate Ready Export',
          ),
        ),
      ))!;
      final handler = ExportHandler(
        note: note,
        store: store,
        renderPages: (_, _) async => [await _solidImage()],
      );
      addTearDown(handler.dispose);
      await tester.runAsync(() => handler.build());
      expect(handler.stage, ExportStage.ready);
      expect(handler.output?.pdfs, hasLength(1));
      expect(handler.pages, hasLength(1));

      handler.invalidate();
      expect(handler.stage, ExportStage.failed);
      expect(handler.output, isNull);
      expect(handler.preflight, isNull);
      expect(handler.pages, isEmpty);
      expect(await tester.runAsync(() => handler.save()), isFalse);
    });

    testWidgets(
      'native PDF save is single-flight and invalidates before write',
      (tester) async {
        final original = (await tester.runAsync(
          () => store.save(
            LocalNoteDraft(
              id: 'n_native_save',
              schema: _origSchema,
              document: _originalDoc(),
              title: 'Native PDF',
            ),
          ),
        ))!;
        const channel = MethodChannel('com.asodya.annotations/export');
        final started = Completer<MethodCall>();
        final pickerResult = Completer<Map<String, Object?>>();
        final cancelled = Completer<void>();
        final calls = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async {
            calls.add(call.method);
            if (call.method == 'saveExport') {
              if (!started.isCompleted) started.complete(call);
              return pickerResult.future;
            }
            if (call.method == 'cancelExport') {
              if (!pickerResult.isCompleted) {
                pickerResult.complete({'status': 'cancelled'});
              }
              if (!cancelled.isCompleted) cancelled.complete();
              return true;
            }
            if (call.method == 'commitExport') {
              fail('A cancelled picker must not commit');
            }
            fail('Unexpected native export call ${call.method}');
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          ),
        );

        final handler = ExportHandler(
          note: original,
          store: store,
          renderPages: (_, _) async => [await _solidImage()],
        );
        addTearDown(handler.dispose);
        await tester.runAsync(() => handler.build());
        expect(handler.stage, ExportStage.ready);

        late Future<bool> pendingSave;
        late MethodCall request;
        await tester.runAsync(() async {
          pendingSave = handler.save();
          request = await started.future.timeout(const Duration(seconds: 5));
        });
        final arguments = request.arguments as Map<Object?, Object?>;
        expect(arguments['mime_type'], 'application/pdf');
        expect(arguments['name'], 'native-pdf-original.pdf');
        expect(arguments['bytes'], isA<Uint8List>());
        expect(
          utf8.decode((arguments['bytes'] as Uint8List).take(5).toList()),
          '%PDF-',
        );
        expect(await tester.runAsync(() => handler.save()), isFalse);
        expect(calls.where((method) => method == 'saveExport'), hasLength(1));

        handler.invalidate();
        await tester.runAsync(() => cancelled.future);
        expect(calls, containsAll(['saveExport', 'cancelExport']));
        expect(await tester.runAsync(() => pendingSave), isFalse);
        expect(handler.stage, ExportStage.failed);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets(
      'native ZIP save sends the exact PDF and ZIP contract',
      (tester) async {
        final original = (await tester.runAsync(
          () => store.save(
            LocalNoteDraft(
              id: 'n_native_zip',
              schema: _origSchema,
              document: _originalDoc(),
              title: 'Native Bundle',
            ),
          ),
        ))!;
        await tester.runAsync(
          () => store.save(
            LocalNoteDraft(
              id: 'n_native_zip__typed',
              schema: _typedSchema,
              document: _typedDoc(),
              title: 'Native Bundle',
            ),
          ),
        );
        const channel = MethodChannel('com.asodya.annotations/export');
        Map<Object?, Object?>? request;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async {
            if (call.method != 'saveExport') {
              fail('Unexpected native export call ${call.method}');
            }
            request = call.arguments as Map<Object?, Object?>;
            return {'status': 'saved'};
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          ),
        );

        final handler = ExportHandler(
          note: original,
          pairedNote: await store.load('n_native_zip__typed'),
          store: store,
          renderPages: (_, _) async => [await _solidImage()],
        )..mode = PdfExportMode.both;
        addTearDown(handler.dispose);
        await tester.runAsync(() => handler.build());
        expect(handler.stage, ExportStage.ready);
        expect(handler.needsZip, isTrue);
        expect(await tester.runAsync(() => handler.save()), isTrue);
        expect(request?['mime_type'], 'application/zip');
        expect(request?['name'], 'native-bundle.zip');
        final bytes = request?['bytes'] as Uint8List;
        expect(bytes.take(2), orderedEquals([0x50, 0x4b]));
        final entries = ZipDecoder().decodeBytes(bytes).files;
        expect(entries.map((file) => file.name), [
          'native-bundle-original.pdf',
          'native-bundle-typed.pdf',
        ]);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'native Android commits a selected PDF destination once',
      (tester) async {
        final note = (await tester.runAsync(
          () => store.save(
            LocalNoteDraft(
              id: 'n_native_android_commit',
              schema: _origSchema,
              document: _originalDoc(),
              title: 'Android Commit',
            ),
          ),
        ))!;
        const channel = MethodChannel('com.asodya.annotations/export');
        final calls = <String>[];
        Map<Object?, Object?>? request;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async {
            calls.add(call.method);
            if (call.method == 'saveExport') {
              request = call.arguments as Map<Object?, Object?>;
              return {'status': 'selected'};
            }
            if (call.method == 'commitExport') return true;
            fail('Unexpected native export call ${call.method}');
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          ),
        );
        final handler = ExportHandler(
          note: note,
          store: store,
          renderPages: (_, _) async => [await _solidImage()],
        );
        addTearDown(handler.dispose);
        await tester.runAsync(() => handler.build());
        expect(await tester.runAsync(() => handler.save()), isTrue);
        expect(calls, ['saveExport', 'commitExport']);
        expect(request?['mime_type'], 'application/pdf');
        expect(handler.stage, ExportStage.saved);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets(
      'native write failure stays retryable with a fresh request',
      (tester) async {
        final note = (await tester.runAsync(
          () => store.save(
            LocalNoteDraft(
              id: 'n_native_retry',
              schema: _origSchema,
              document: _originalDoc(),
              title: 'Native Retry',
            ),
          ),
        ))!;
        const channel = MethodChannel('com.asodya.annotations/export');
        var failFirstCommit = true;
        final requestIds = <String>[];
        var commits = 0;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async {
            if (call.method == 'saveExport') {
              requestIds.add(
                (call.arguments as Map<Object?, Object?>)['request_id']
                    as String,
              );
              return {'status': 'selected'};
            }
            if (call.method == 'commitExport') {
              commits++;
              if (failFirstCommit) {
                failFirstCommit = false;
                throw PlatformException(
                  code: 'SAVE_WRITE_FAILED',
                  message: 'fixture write failure',
                );
              }
              return true;
            }
            fail('Unexpected native export call ${call.method}');
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          ),
        );
        final handler = ExportHandler(
          note: note,
          store: store,
          renderPages: (_, _) async => [await _solidImage()],
        );
        addTearDown(handler.dispose);
        await tester.runAsync(() => handler.build());
        expect(await tester.runAsync(() => handler.save()), isFalse);
        expect(handler.stage, ExportStage.ready);
        expect(handler.saveError, isTrue);
        expect(await tester.runAsync(() => handler.save()), isTrue);
        expect(handler.stage, ExportStage.saved);
        expect(handler.saveError, isFalse);
        expect(commits, 2);
        expect(requestIds, hasLength(2));
        expect(requestIds.toSet(), hasLength(2));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  });

  group('ExportDialog & NoteEditorPage integration', () {
    testWidgets(
      'NoteEditorPage loads paired note and ExportDialog switches Original/Typed/Both and retries failure',
      (tester) async {
        await tester.runAsync(() async {
          await store.save(
            LocalNoteDraft(
              id: 'n1',
              schema: _origSchema,
              document: _originalDoc(),
              title: 'Cell Cycle',
            ),
          );
          await store.save(
            LocalNoteDraft(
              id: 'n1__typed',
              schema: _typedSchema,
              document: _typedDoc(),
              title: 'Cell Cycle',
            ),
          );
        });

        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        SharedPreferences.setMockInitialValues({});
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1280, 900);
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          AnnotationsApp(
            key: UniqueKey(),
            trackingEnabled: false,
            service: fixtureService(),
            initialLocation: '/v1/write/n1',
            workspace: LocalWorkspace(
              store: store,
              catalog: ProjectTagCatalog(),
              profile: PlatformProfile.fullWriter,
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byKey(const Key('editor-more')).evaluate().isNotEmpty,
        );

        await tester.tap(find.byKey(const Key('editor-more')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('editor-export')));
        await _pumpUntil(
          tester,
          () =>
              find.byKey(const Key('export-save')).evaluate().isNotEmpty &&
              find.byKey(const Key('preview-page-0')).evaluate().isNotEmpty,
        );

        expect(find.byKey(const Key('export-dialog')), findsOneWidget);
        expect(find.byKey(const Key('export-mode')), findsOneWidget);

        await tester.tap(find.text(translate('exportBoth', 'en')));
        await _pumpUntil(
          tester,
          () =>
              find.text(translate('exportSaveZip', 'en')).evaluate().isNotEmpty,
        );

        expect(
          find.byKey(const Key('preview-file-cell-cycle-original.pdf')),
          findsOneWidget,
        );
        await tester.scrollUntilVisible(
          find.byKey(const Key('preview-file-cell-cycle-typed.pdf')),
          200,
          scrollable: find.descendant(
            of: find.byKey(const Key('export-preview')),
            matching: find.byType(Scrollable),
          ),
        );
        expect(
          find.byKey(const Key('preview-file-cell-cycle-typed.pdf')),
          findsOneWidget,
        );
        expect(find.text(translate('exportSaveZip', 'en')), findsOneWidget);
      },
    );

    testWidgets(
      'ExportDialog shows clear failed retry, scrollable preflight, and zero overflow across en/pt-BR/th phone & desktop',
      (tester) async {
        final now = DateTime.now();
        final missingFilesNote = LocalNote(
          id: 'n_pre',
          schema: _origSchema,
          document: _originalDoc(
            items: [
              for (var i = 0; i < 6; i++)
                {
                  'id': 'f_$i',
                  'kind': 'file',
                  'x': 20,
                  'y': 100 + i * 80,
                  'width': 300,
                  'height': 60,
                  'name': 'doc_$i.pdf',
                  'file_id': 'missing_$i',
                  'type': 'application/pdf',
                  'size': 100,
                },
              {
                'id': 'rep_priv',
                'kind': 'reports_embed',
                'x': 20,
                'y': 700,
                'width': 300,
                'height': 80,
                'report_id': 'chart_secret',
                'mode': 'live',
                'source': 'upload',
              },
            ],
          ),
          title: 'Preflight Note',
          revision: 1,
          createdAt: now,
          updatedAt: now,
          syncState: LocalSyncState.local,
          accountId: null,
        );
        final pairedTyped = LocalNote(
          id: 'n_pre__typed',
          schema: _typedSchema,
          document: _typedDoc(),
          title: 'Preflight Note',
          revision: 1,
          createdAt: now,
          updatedAt: now,
          syncState: LocalSyncState.local,
          accountId: null,
        );
        final missingStore = _MissingFileStore(pairedTyped);

        for (final locale in ['en', 'pt-BR', 'th']) {
          for (final brightness in [Brightness.light, Brightness.dark]) {
            for (final size in [const Size(1280, 800), const Size(390, 844)]) {
              tester.view.devicePixelRatio = 1;
              tester.view.physicalSize = size;
              addTearDown(tester.view.reset);

              var shouldFail = true;
              final handler = ExportHandler(
                note: missingFilesNote,
                store: missingStore,
                renderPages: (_, _) async {
                  if (shouldFail) throw StateError('render error');
                  return [await _solidImage()];
                },
                saveLocation: (_) async => '${root.path}/out_denied/f.zip',
              )..mode = PdfExportMode.both;
              addTearDown(handler.dispose);

              await tester.pumpWidget(
                _host(
                  ExportDialog(key: ValueKey(handler), handler: handler),
                  brightness: brightness,
                  locale: locale,
                ),
              );
              await _pumpUntil(
                tester,
                () => find
                    .byKey(const Key('export-preflight'))
                    .evaluate()
                    .isNotEmpty,
              );

              expect(
                tester.takeException(),
                isNull,
                reason: '$locale ${brightness.name} $size preflight',
              );
              expect(find.byKey(const Key('export-preflight')), findsOneWidget);
              expect(
                find.byKey(const Key('export-preflight-list')),
                findsOneWidget,
              );
              expect(
                handler.preflight!.issues.map((i) => i.kind),
                contains('failed_chart'),
              );
              expect(find.byKey(const Key('export-private')), findsOneWidget);
              expect(
                handler.stage,
                ExportStage.preflight,
                reason: 'Save must stay disabled in preflight stage',
              );
              expect(
                tester
                    .widget<AppButton>(find.byKey(const Key('export-save')))
                    .onPressed,
                isNull,
              );

              // Continue with placeholders -> hits render error -> shows Retry.
              await tester.tap(find.byKey(const Key('export-continue')));
              await _pumpUntil(
                tester,
                () => find
                    .byKey(const Key('export-failed'))
                    .evaluate()
                    .isNotEmpty,
              );
              expect(tester.takeException(), isNull);
              expect(find.byKey(const Key('export-failed')), findsOneWidget);
              expect(
                find.byKey(const Key('export-failed-retry')),
                findsOneWidget,
              );

              // Retry now builds placeholders -> ready -> triggers write failure banner.
              shouldFail = false;
              await tester.tap(find.byKey(const Key('export-failed-retry')));
              await _pumpUntil(
                tester,
                () =>
                    find.byKey(const Key('export-count')).evaluate().isNotEmpty,
              );
              expect(tester.takeException(), isNull);
              expect(find.byKey(const Key('export-count')), findsOneWidget);

              await tester.tap(find.byKey(const Key('export-save')));
              await _pumpUntil(
                tester,
                () => find
                    .byKey(const Key('export-save-error'))
                    .evaluate()
                    .isNotEmpty,
              );
              expect(tester.takeException(), isNull);
              expect(
                find.byKey(const Key('export-save-error')),
                findsOneWidget,
              );
            }
          }
        }
      },
    );

    testWidgets('the page count says 1 page, and 2 pages for two', (
      tester,
    ) async {
      final now = DateTime.now();
      LocalNote note(String id, DocumentSchema schema, NoteDocument doc) =>
          LocalNote(
            id: id,
            schema: schema,
            document: doc,
            title: 'Count',
            revision: 1,
            createdAt: now,
            updatedAt: now,
            syncState: LocalSyncState.local,
            accountId: null,
          );
      final handler = ExportHandler(
        note: note('c1', _origSchema, _originalDoc()),
        store: _MissingFileStore(note('c1__typed', _typedSchema, _typedDoc())),
        renderPages: (_, _) async => [await _solidImage()],
      );
      addTearDown(handler.dispose);
      await tester.pumpWidget(_host(ExportDialog(handler: handler)));
      Finder count() => find.byKey(const Key('export-count'));
      await _pumpUntil(tester, () => count().evaluate().isNotEmpty);
      expect(tester.widget<Text>(count()).data, '1 page');

      handler.choose(mode: PdfExportMode.both);
      await _pumpUntil(
        tester,
        () =>
            handler.stage == ExportStage.ready &&
            tester.widget<Text>(count()).data == '2 pages',
      );
    });

    testWidgets('an untitled note prints the title in the interface language', (
      tester,
    ) async {
      final now = DateTime.now();
      final titles = <String>[];
      final handler = ExportHandler(
        note: LocalNote(
          id: 'u1',
          schema: _origSchema,
          document: _originalDoc(),
          title: null,
          revision: 1,
          createdAt: now,
          updatedAt: now,
          syncState: LocalSyncState.local,
          accountId: null,
        ),
        store: _MissingFileStore(),
        mapper: _TitleSpy(titles),
        renderPages: (_, _) async => [await _solidImage()],
        untitledTitle: strings['untitledNote']![2],
      );
      addTearDown(handler.dispose);
      await tester.runAsync(() => handler.build());
      expect(titles, isNotEmpty);
      expect(titles.toSet(), {strings['untitledNote']![2]});
    });
  });
}

final class _TitleSpy extends PdfExportMapper {
  _TitleSpy(this.titles);
  final List<String> titles;

  @override
  Future<PdfExportOutput> export({
    required String title,
    required String slug,
    NoteDocument? original,
    NoteDocument? typed,
    required PdfExportOptions options,
    Set<String> availableFileIds = const {},
    Set<String> failedChartIds = const {},
    Set<String> partialChartIds = const {},
    Map<String, Uint8List> reportImages = const {},
    Map<String, Uint8List> attachments = const {},
    Map<String, TaskSummary> taskSummaries = const {},
    Map<String, QuizSummary> quizSummaries = const {},
    Map<String, List<List<String>>> csvTables = const {},
    Map<String, Uint8List> pdfPreviews = const {},
    pw.Font? baseFont,
    pw.Font? boldFont,
    pw.Font? italicFont,
    pw.Font? boldItalicFont,
    pw.Font? thaiFont,
    Uint8List? regularFontBytes,
    Uint8List? boldFontBytes,
  }) {
    titles.add(title);
    return super.export(
      title: title,
      slug: slug,
      original: original,
      typed: typed,
      options: options,
      availableFileIds: availableFileIds,
      failedChartIds: failedChartIds,
      partialChartIds: partialChartIds,
      reportImages: reportImages,
      attachments: attachments,
      taskSummaries: taskSummaries,
      quizSummaries: quizSummaries,
      csvTables: csvTables,
      pdfPreviews: pdfPreviews,
      baseFont: baseFont,
      boldFont: boldFont,
      italicFont: italicFont,
      boldItalicFont: boldItalicFont,
      thaiFont: thaiFont,
      regularFontBytes: regularFontBytes,
      boldFontBytes: boldFontBytes,
    );
  }
}
