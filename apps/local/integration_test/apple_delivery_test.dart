import 'dart:convert';
import 'dart:io';

import 'package:annotations_shared/core/features.dart';
import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/core/settings.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/device_workspace_io.dart';
import 'package:annotations_shared/domain/services/krilla_pdf_backend.dart';
import 'package:annotations_shared/domain/services/paddle_ocr_runtime.dart';
import 'package:annotations_shared/domain/services/pdf_export_mapper.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import 'package:annotations_local/main.dart' as application;
import 'apple_ocr_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Apple native startup and sign-in entry', (tester) async {
    await application.main();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(MaterialApp), findsOneWidget);
    final pad =
        defaultTargetPlatform == TargetPlatform.iOS && await readIsPad();
    final expected = defaultTargetPlatform == TargetPlatform.macOS || pad
        ? PlatformProfile.fullWriter
        : PlatformProfile.phone;
    expect(AppFeatures.current.profile, expected);
    expect(Settings.current.apiBase, startsWith('http://127.0.0.1:65535'));
    if (find.byKey(const Key('intro-skip')).evaluate().isNotEmpty) {
      await tester.tap(find.byKey(const Key('intro-skip')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    // Fresh hosted QA only: exercise the shipped OS bridge, never an injected store.
    const secure = MethodChannel('com.asodya.annotations/secure_storage');
    final existing = await secure.invokeMapMethod<String, dynamic>('read');
    if (existing != null) {
      throw StateError(
        'Refusing disposable Keychain probe with an existing session',
      );
    }
    const disposable = {
      'session_id': 'synthetic-apple-qa-session',
      'csrf_token': 'synthetic-apple-qa-csrf',
    };
    try {
      await secure.invokeMethod<void>('write', disposable);
      final stored = await secure.invokeMapMethod<String, dynamic>('read');
      if (stored?['session_id'] != disposable['session_id'] ||
          stored?['csrf_token'] != disposable['csrf_token']) {
        throw StateError(
          'Native Keychain round-trip did not preserve the disposable entry',
        );
      }
    } finally {
      await secure.invokeMethod<void>('delete');
    }
    if (await secure.invokeMapMethod<String, dynamic>('read') != null) {
      throw StateError('Native Keychain did not clear the disposable entry');
    }
    debugPrint('Native Keychain disposable add/read/delete passed.');
    expect(find.byKey(const Key('bar-sign-in')), findsOneWidget);
    await tester.tap(find.byKey(const Key('bar-sign-in')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const Key('sign-in-start')), findsOneWidget);
    if (Platform.isIOS) {
      await binding.takeScreenshot(
        pad ? 'iPad-sign-in-portrait' : 'iPhone-sign-in-portrait',
      );
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
      ]);
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(AppFeatures.current.profile, expected);
      final size = tester.view.physicalSize / tester.view.devicePixelRatio;
      expect(
        size.width,
        greaterThan(size.height),
        reason: 'Actual simulator must rotate.',
      );
      await binding.takeScreenshot(
        pad ? 'iPad-sign-in-landscape' : 'iPhone-sign-in-landscape',
      );
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
      ]);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    expect(tester.takeException(), isNull);
    // Extended feature checks remain opt-in; no QA fixture enters the app build.
    if (!const bool.fromEnvironment('APPLE_EXTENDED_FEATURE_QA')) return;
    final workspace = await openDeviceWorkspace(expected);
    final id = await workspace.createNote();
    expect(await workspace.store.load(id), isNotNull);
    await workspace.store.close();
    final reopened = await openDeviceWorkspace(expected);
    expect(await reopened.store.load(id), isNotNull);
    await reopened.store.close();

    expect(
      await KrillaPdfBackend.isAvailable(),
      isTrue,
      reason: 'The actual Apple process must link the Krilla C ABI.',
    );
    final font = await rootBundle.load(
      'packages/annotations_shared/lib/presentation/frontend/assets/fonts/IBMPlexSansThai-Regular.ttf',
    );
    final pdf = await PdfExportMapper().export(
      title: 'Synthetic Apple text export',
      slug: 'apple-fixture',
      typed: NoteDocument.fromJson({
        'blocks': [
          {
            'id': 'p1',
            'kind': 'paragraph',
            'spans': [
              {'text': 'English, Português: ação. ภาษาไทย กิ๊ กี๊'},
            ],
          },
        ],
      }, schema: DocumentSchema('note-typed', 1)),
      options: const PdfExportOptions(mode: PdfExportMode.typed),
      regularFontBytes: font.buffer.asUint8List(),
    );
    expect(pdf.pdfs.single.bytes.take(5).toList(), utf8.encode('%PDF-'));
    expect(pdf.pdfs.single.bytes.length, greaterThan(1000));
    final parsed = await PdfDocument.openData(pdf.pdfs.single.bytes);
    try {
      final text = await parsed.pages.first.loadText();
      expect(text!.fullText, contains('English'));
      expect(text.fullText, contains('Português'));
      expect(text.fullText, contains('ภาษาไทย'));
    } finally {
      parsed.dispose();
    }
    final support = await getApplicationSupportDirectory();
    final fixture = File('${support.path}/synthetic-apple-ocr.tar.gz');
    await fixture.writeAsBytes(base64Decode(syntheticAppleOcrArchive));
    const runtime = PaddleOcrLocalRuntime();
    expect(
      await runtime.isAvailable(),
      isTrue,
      reason: 'The packaged Apple ONNX runtime must initialize.',
    );
    for (final language in ['en', 'th']) {
      final result = await runtime.recognize(
        modelFile: fixture,
        language: language,
        onStage: (_) {},
        selectedInkDocument: {
          'page': {
            'width': 1000,
            'background': {'kind': 'blank'},
          },
          'items': [
            {
              'id': 'stroke1',
              'kind': 'stroke',
              'tool': 'round',
              'brush_version': 1,
              'width': 4,
              'color': '#000000FF',
              'opacity': 1,
              'samples': {'count': 2, 'data': 'AQAUFBQUAAo'},
              'nodes': [
                {
                  'x': 100,
                  'y': 100,
                  'mode': 'independent',
                  'corner': false,
                  'sample': 0,
                },
                {
                  'x': 180,
                  'y': 100,
                  'mode': 'independent',
                  'corner': false,
                  'sample': 1,
                },
              ],
            },
          ],
        },
      );
      expect(
        jsonEncode(result.document),
        contains(language == 'th' ? 'กขค' : 'abc'),
      );
    }
    // This synthetic model proves ABI/inference/CTC and Unicode transport only.
    // It does not prove handwriting accuracy or production model authorization.
    await fixture.delete();
    expect(tester.takeException(), isNull);
  });
}
