import 'dart:io';

import 'package:annotations_shared/dal/local/native_open/native_open_io.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/presentation/frontend/handlers/attachment_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:annotations_shared/presentation/frontend/widgets/typed/note_screen.dart';

import 'attachment_fixtures.dart';
import 'paper_canvas_test.dart' show desktop, host, setWindow;

/// annotations#89: on Android, Open gives a stored file to the apps of the
/// device with Android's standard open request.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel(NativeOpen.channelName);
  late Directory dir;
  late List<MethodCall> calls;
  Object? answer;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('native_open_');
    calls = [];
    answer = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (answer case final Exception e) throw e;
      return answer;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
    dir.deleteSync(recursive: true);
  });

  LocalAttachment stored(String name, String type, {String id = 'f1'}) {
    final store = Directory('${dir.path}/store')..createSync(recursive: true);
    final f = File('${store.path}/$id')..writeAsBytesSync(pdfBytes);
    return LocalAttachment(
      id: id,
      name: name,
      type: type,
      size: pdfBytes.length,
      path: f.path,
    );
  }

  NativeOpen opener() => NativeOpen(cache: () async => Directory(dir.path));

  group('NativeOpen', () {
    test('copies the file under its own name to the shared folder and asks '
        'Android to open it with its type', () async {
      final file = stored('Lab report.pdf', 'application/pdf');
      expect(await opener().open(file), isTrue);
      final call = calls.single;
      expect(call.method, 'openFile');
      final path = (call.arguments as Map)['path'] as String;
      expect(path, '${dir.path}/open_files/Lab report.pdf');
      expect((call.arguments as Map)['mime_type'], 'application/pdf');
      expect(File(path).readAsBytesSync(), pdfBytes);
      // The stored file stays where it is.
      expect(File(file.path).existsSync(), isTrue);
    });

    test('only the last opened file stays shared', () async {
      await opener().open(stored('a.pdf', 'application/pdf', id: 'a'));
      await opener().open(stored('b.png', 'image/png', id: 'b'));
      final shared = Directory(
        '${dir.path}/open_files',
      ).listSync().map((e) => e.path.split('/').last);
      expect(shared, ['b.png']);
    });

    test('a name never leaves the shared folder', () async {
      await opener().open(stored('../../etc/passwd', 'text/plain'));
      expect(
        (calls.single.arguments as Map)['path'],
        '${dir.path}/open_files/passwd',
      );
      expect(safeFileName(r'..\..\x.pdf'), 'x.pdf');
      expect(safeFileName('.hidden'), 'hidden');
      expect(safeFileName('a\u0000b\n.txt'), 'ab.txt');
      expect(safeFileName('../'), 'file');
    });

    test(
      'false when no app opens it, the call fails or the file is gone',
      () async {
        answer = false;
        expect(
          await opener().open(stored('a.pdf', 'application/pdf')),
          isFalse,
        );
        answer = PlatformException(code: 'INVALID_PATH');
        expect(
          await opener().open(stored('a.pdf', 'application/pdf')),
          isFalse,
        );
        answer = true;
        final gone = LocalAttachment(
          id: 'x',
          name: 'x.pdf',
          type: 'application/pdf',
          size: 1,
          path: '${dir.path}/missing',
        );
        calls.clear();
        expect(await opener().open(gone), isFalse);
        expect(calls, isEmpty);
      },
    );

    test('only the Android app opens files this way', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(NativeOpen.supported, isTrue);
      for (final apple in [TargetPlatform.macOS, TargetPlatform.iOS]) {
        debugDefaultTargetPlatformOverride = apple;
        expect(NativeOpen.supported, isTrue);
      }
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      expect(NativeOpen.supported, isFalse);
    });
  });

  group('AttachmentHandler.open', () {
    late FileStore store;
    late PaperHandler paper;
    late AttachmentHandler files;
    late List<Uri> launched;

    setUp(() {
      store = FileStore();
      final file = stored('Lab report.pdf', 'application/pdf', id: 'f-lab');
      store.files[file.id] = (file, Uint8List.fromList(pdfBytes));
      paper = PaperHandler(
        noteId: 'n1',
        document: NoteDocument.fromJson({
          'page': {
            'width': 1000,
            'background': {'kind': 'blank'},
          },
          'items': [
            {
              'id': 'c1',
              'kind': 'file_card',
              'x': 80,
              'y': 80,
              'width': 320,
              'height': 80,
              'file_id': 'f-lab',
            },
          ],
        }, schema: DocumentSchema('note-original', 1)),
        autosave: NoteAutosave(store),
      );
      launched = [];
      files = AttachmentHandler(
        paper: paper,
        launch: (uri) async {
          launched.add(uri);
          return true;
        },
      );
      // The app cache of the Android app.
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async =>
            call.method == 'getTemporaryDirectory' ? dir.path : null,
      );
    });
    tearDown(() {
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      files.dispose();
      paper.dispose();
    });

    test(
      'Android: Open asks Android to open the file, not a file:// link',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        expect(await files.open('c1'), isTrue);
        expect(launched, isEmpty);
        expect(
          (calls.single.arguments as Map)['path'],
          '${dir.path}/open_files/Lab report.pdf',
        );
      },
    );

    test('Android: false when no app on the device opens the file', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      answer = false;
      expect(await files.open('c1'), isFalse);
      expect(launched, isEmpty);
    });

    testWidgets('the reader opens a picture with a tap (#89)', (tester) async {
      final png = File('${dir.path}/store/f-pic')..writeAsBytesSync(previewPng);
      store.files['f-pic'] = (
        LocalAttachment(
          id: 'f-pic',
          name: 'Leaf.png',
          type: 'image/png',
          size: previewPng.length,
          path: png.path,
        ),
        previewPng,
      );
      final reader = PaperHandler(
        noteId: 'n2',
        document: NoteDocument.fromJson({
          'page': {
            'width': 1000,
            'background': {'kind': 'blank'},
          },
          'items': [
            {
              'id': 'p1',
              'kind': 'image',
              'x': 100,
              'y': 100,
              'width': 400,
              'height': 300,
              'file_id': 'f-pic',
            },
          ],
        }, schema: DocumentSchema('note-original', 1)),
        autosave: NoteAutosave(store),
      );
      addTearDown(reader.dispose);
      await setWindow(tester, desktop);
      await tester.pumpWidget(host(NoteReader(handler: reader)));
      await tester.pumpAndSettle();
      final at = reader.view.value!.toScreen(const Offset(300, 250));
      await tester.runAsync(() async {
        await tester.tapAt(at);
        for (var i = 0; i < 50 && calls.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      expect(
        (calls.single.arguments as Map)['path'],
        '${dir.path}/open_files/Leaf.png',
      );
      expect((calls.single.arguments as Map)['mime_type'], 'image/png');
    });

    test('Linux keeps the system opener with the stored file', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      expect(await files.open('c1'), isTrue);
      expect(calls, isEmpty);
      expect(launched.single.toFilePath(), '${dir.path}/store/f-lab');
    });
  });
}
