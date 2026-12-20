// The Instant room page (annotations#44): opening a free code creates the
// room and shows the shared editor without login and without Undo or Redo;
// the remaining time warns near the expiry; a lost connection shows Try
// again; an expired room shows S02 and "This room has expired".
import 'package:annotations_shared/app.dart';
import 'package:annotations_shared/core/settings.dart';
import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/services/annotations_service.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/instant_room_share.dart';
import 'package:annotations_shared/domain/services/instant_room_service.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/paper_page.dart';
import 'package:annotations_shared/domain/services/editor_rules.dart';
import 'package:annotations_shared/presentation/frontend/components/qr_share.dart';
import 'package:annotations_shared/presentation/frontend/components/controls.dart';
import 'package:annotations_shared/presentation/frontend/components/icons.dart';
import 'package:annotations_shared/presentation/frontend/handlers/instant_room_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/text_handler.dart';
import 'package:annotations_shared/presentation/frontend/widgets/instant/instant_room_page.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_canvas.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_room_server.dart';

AnnotationsService serviceFor(FakeRoomServer server) => AnnotationsService(
  api: ApiAdapter(base: 'http://annotations.test', client: server.client()),
);

Future<void> openRoom(
  WidgetTester tester,
  FakeRoomServer server, {
  Size size = const Size(1280, 860),
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    AnnotationsApp(
      trackingEnabled: false,
      service: serviceFor(server),
      initialLocation: '/v1/instant/${server.code}',
    ),
  );
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> closeRoom(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets('a free code creates the room and shows the shared editor '
      'without login, Undo or Redo', (tester) async {
    final server = FakeRoomServer(code: 'river-lab', exists: false);
    await openRoom(tester, server);
    expect(server.calls.take(2), [
      'GET /instant/river-lab',
      'PUT /instant/river-lab',
    ]);
    expect(find.byKey(const Key('room-code')), findsOneWidget);
    expect(find.byKey(const Key('room-copy')), findsOneWidget);
    expect(find.byKey(const Key('room-qr')), findsOneWidget);
    expect(
      tester.widget<QrShareControl>(find.byKey(const Key('room-qr'))).url,
      InstantRoomPage.joinUri(server.code),
    );
    expect(find.text('river-lab'), findsOneWidget);
    expect(find.byKey(const Key('paper-status')), findsOneWidget);
    expect(find.byKey(const Key('room-state-shared')), findsOneWidget);
    expect(find.byKey(const Key('toolbar-undo')), findsNothing);
    expect(find.byKey(const Key('toolbar-redo')), findsNothing);
    expect(find.byKey(const Key('save-state-saved')), findsNothing);
    expect(find.text('Login'), findsNothing);
    expect(find.byKey(const Key('room-time')), findsOneWidget);
    await closeRoom(tester);
  });

  testWidgets(
    'active room QR and Copy share the exact join URL on phone and desktop',
    (tester) async {
      final previousSettings = Settings.current;
      Settings.use(const Settings(development: false));
      addTearDown(() => Settings.use(previousSettings));
      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      for (final size in [const Size(390, 844), const Size(1280, 860)]) {
        final server = FakeRoomServer(code: 'river-lab');
        await openRoom(tester, server, size: size);
        final expected = Uri.parse(
          'https://annotations.asodya.com/v1/instant/river-lab',
        );
        expect(find.byKey(const Key('room-qr')), findsOneWidget);
        expect(
          tester.widget<AppButton>(find.byKey(const Key('room-copy'))).icon,
          AppIcons.copy,
        );
        final control = tester.widget<QrShareControl>(
          find.byKey(const Key('room-qr')),
        );
        expect(control.url, expected);

        await tester.tap(find.byKey(const Key('room-qr')));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(QrCodeView), findsOneWidget);
        expect(
          tester.widget<QrCodeView>(find.byType(QrCodeView)).data,
          expected.toString(),
        );
        copiedText = null;
        await tester.tap(find.byKey(const Key('qr-copy-link')));
        await tester.pump(const Duration(milliseconds: 300));
        expect(copiedText, expected.toString());
        expect(find.byType(QrCodeView), findsOneWidget);
        await tester.tap(find.text('Close'));
        await tester.pump(const Duration(milliseconds: 300));

        copiedText = null;
        await tester.tap(find.byKey(const Key('room-copy')));
        await tester.pump(const Duration(milliseconds: 300));
        expect(copiedText, expected.toString());
        await closeRoom(tester);
      }
    },
  );

  testWidgets('near the expiry the time shows a warning', (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final server = FakeRoomServer(expiresAt: now + 90);
    await openRoom(tester, server);
    expect(find.byKey(const Key('room-time-warning')), findsOneWidget);
    expect(find.text('This room expires soon'), findsOneWidget);
    await closeRoom(tester);
  });

  testWidgets('a lost connection shows Try again; it reads the room again', (
    tester,
  ) async {
    final server = FakeRoomServer();
    await openRoom(tester, server);
    server.offline = true;
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.byKey(const Key('room-state-connectionLost')), findsOneWidget);
    expect(find.text('Connection lost'), findsOneWidget);
    server.offline = false;
    await tester.tap(find.byKey(const Key('room-retry')));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(server.calls.last, 'GET /instant/ROOM12');
    expect(find.byKey(const Key('room-state-shared')), findsOneWidget);
    await closeRoom(tester);
  });

  testWidgets('a disconnected room editor does not accept a new paper edit', (
    tester,
  ) async {
    final server = FakeRoomServer();
    await openRoom(tester, server);
    final initialScreen = tester.widget<PaperScreen>(find.byType(PaperScreen));
    final canvas = tester.getRect(find.byType(PaperCanvas));
    final tapPoint = canvas.topLeft + const Offset(160, 160);
    await tester.tapAt(tapPoint);
    await tester.pump();
    expect(initialScreen.text!.editing, isNotNull);

    server.offline = true;
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.byKey(const Key('room-state-connectionLost')), findsOneWidget);
    final screen = tester.widget<PaperScreen>(find.byType(PaperScreen));
    final paper = screen.handler;
    expect(screen.readOnly, isTrue);
    expect((paper.document.toJson()['items'] as List), isEmpty);
    expect(paper.view.value, isNotNull);

    await tester.tapAt(tapPoint);
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      tester.widget<PaperScreen>(find.byType(PaperScreen)).text!.editing,
      isNull,
    );
    expect((paper.document.toJson()['items'] as List), isEmpty);
    expect(server.calls.where((call) => call.contains('/items')), isEmpty);
    await closeRoom(tester);
  });

  testWidgets('an already open paper menu cannot edit after disconnect', (
    tester,
  ) async {
    final server = FakeRoomServer();
    await openRoom(tester, server);
    final paper = tester.widget<PaperScreen>(find.byType(PaperScreen)).handler;
    await tester.tap(find.byKey(const Key('paper-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('paper-grid')), findsOneWidget);

    server.offline = true;
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.byKey(const Key('room-state-connectionLost')), findsOneWidget);
    expect(find.byKey(const Key('paper-grid')), findsNothing);
    expect(paper.storedGuides.pattern.name, 'blank');
    final before = paper.document.toJson();
    final decision = paper.pickPattern(PaperPattern.grid);
    expect(decision.accepted, isFalse);
    expect(decision.error?.rule, EditorRule.editor);
    expect(decision.error?.code, 'editing_disabled');
    expect(decision.document.toJson(), before);
    expect(paper.document.toJson(), before);
    expect(paper.storedGuides.pattern.name, 'blank');
    await closeRoom(tester);
  });

  testWidgets('the Instant failed-save status offers an explicit retry', (
    tester,
  ) async {
    final server = FakeRoomServer();
    await openRoom(tester, server);
    final screen = tester.widget<PaperScreen>(find.byType(PaperScreen));
    final status = screen.status! as RoomStatus;
    (status.saveState as ValueNotifier<SaveState>).value = SaveState.failed;
    await tester.pump();
    expect(find.byKey(const Key('room-state-shared')), findsNothing);
    expect(find.byKey(const Key('save-state-failed')), findsOneWidget);
    expect(find.byKey(const Key('save-retry')), findsOneWidget);
    await closeRoom(tester);
  });

  testWidgets('an expired room shows S02 and This room has expired', (
    tester,
  ) async {
    final server = FakeRoomServer()..expired = true;
    await openRoom(tester, server);
    expect(find.byKey(const Key('room-expired')), findsOneWidget);
    expect(find.text('This room has expired'), findsOneWidget);
    expect(find.byKey(const Key('paper-status')), findsNothing);
    expect(find.byKey(const Key('room-copy')), findsNothing);
    expect(find.byKey(const Key('room-qr')), findsNothing);
    await closeRoom(tester);
  });

  testWidgets('the room expires while open: the editor goes and S02 shows', (
    tester,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final server = FakeRoomServer(expiresAt: now + 2);
    server.items['existing'] = {
      'id': 'existing',
      'kind': 'shape',
      'shape': 'rectangle',
      'color': '#DC2626FF',
      'line_width': 2,
      'opacity': 1,
      'x': 100,
      'y': 100,
      'width': 200,
      'height': 80,
    };
    server.itemRevisions['existing'] = 1;
    await openRoom(tester, server);
    final paper = tester.widget<PaperScreen>(find.byType(PaperScreen)).handler;
    paper.holding = true;
    expect(find.byKey(const Key('paper-status')), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.byKey(const Key('room-expired')), findsOneWidget);
    expect(find.byKey(const Key('paper-status')), findsNothing);
    expect((paper.document.toJson()['items'] as List), isEmpty);
    expect(paper.holding, isFalse);
    await closeRoom(tester);
  });

  testWidgets('an expired code shows the notice once; Open or create room '
      'opens a new room under the code (annotations#84)', (tester) async {
    final server = FakeRoomServer(code: 'test')..expired = true;
    await openRoom(tester, server);
    expect(find.byKey(const Key('room-expired')), findsOneWidget);
    expect(server.calls, ['GET /instant/test']);
    await tester.tap(find.byKey(const Key('room-reopen')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(server.calls, [
      'GET /instant/test',
      'GET /instant/test',
      'PUT /instant/test',
    ]);
    expect(find.byKey(const Key('room-expired')), findsNothing);
    expect(find.byKey(const Key('room-state-shared')), findsOneWidget);
    expect(find.byKey(const Key('paper-status')), findsOneWidget);
    await closeRoom(tester);
  });

  testWidgets('a room that expires while open is replaced by a new, empty '
      'room under the same code', (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final server = FakeRoomServer(code: 'test_123', expiresAt: now + 2);
    server.items['old'] = {
      'id': 'old',
      'kind': 'shape',
      'shape': 'rectangle',
      'color': '#DC2626FF',
      'line_width': 2,
      'opacity': 1,
      'x': 100,
      'y': 100,
      'width': 200,
      'height': 80,
    };
    server.itemRevisions['old'] = 1;
    await openRoom(tester, server);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.byKey(const Key('room-expired')), findsOneWidget);
    server.expired = true;
    await tester.tap(find.byKey(const Key('room-reopen')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byKey(const Key('room-expired')), findsNothing);
    final screen = tester.widget<PaperScreen>(find.byType(PaperScreen));
    final paper = screen.handler;
    expect((paper.document.toJson()['items'] as List), isEmpty);
    // Typing goes to the new room, not to the paper of the expired one.
    expect(screen.text?.paper, same(paper));
    expect(
      server.calls.where((c) => c == 'PUT /instant/test_123'),
      hasLength(1),
    );
    // The new room has its own lifetime, so it does not expire again.
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.byKey(const Key('room-expired')), findsNothing);
    expect(find.byKey(const Key('room-state-shared')), findsOneWidget);
    await closeRoom(tester);
  });

  testWidgets('a room link with a code the server refuses shows the rule '
      'and sends no request', (tester) async {
    final server = FakeRoomServer(code: 'a.b');
    await openRoom(tester, server);
    expect(find.byKey(const Key('room-code-rule')), findsOneWidget);
    expect(
      find.text('Use only A to Z, 0 to 9, hyphens or underscores.'),
      findsOneWidget,
    );
    expect(server.calls, isEmpty);
    await closeRoom(tester);
  });

  testWidgets('the room page refuses a code the server would refuse and '
      'takes a pasted room link', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1920, 1080);
    addTearDown(tester.view.reset);
    final server = FakeRoomServer(code: 'river-lab', exists: false);
    await tester.pumpWidget(
      AnnotationsApp(
        trackingEnabled: false,
        service: serviceFor(server),
        initialLocation: '/v1/instant',
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    final field = find.byType(TextField).first;
    await tester.enterText(field, 'my room');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(
      find.text('Use only A to Z, 0 to 9, hyphens or underscores.'),
      findsOneWidget,
    );
    expect(server.calls, isEmpty);
    await tester.enterText(
      field,
      'https://annotations.asodya.com/v1/instant/river-lab',
    );
    await tester.pump();
    expect(
      find.text('Use only A to Z, 0 to 9, hyphens or underscores.'),
      findsNothing,
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(server.calls.take(2), [
      'GET /instant/river-lab',
      'PUT /instant/river-lab',
    ]);
    expect(find.byKey(const Key('room-state-shared')), findsOneWidget);
    await closeRoom(tester);
  });

  test('the room code rule matches the server and links give their code', () {
    expect(InstantRoomService.isValidCode('test_123'), isTrue);
    expect(InstantRoomService.isValidCode('River-Lab'), isTrue);
    expect(InstantRoomService.isValidCode('a' * 100), isTrue);
    for (final bad in ['', 'my room', 'reunião', 'a.b', 'a/b', 'a' * 101]) {
      expect(InstantRoomService.isValidCode(bad), isFalse, reason: bad);
    }
    expect(InstantRoomService.codeOf(' test '), 'test');
    expect(
      InstantRoomService.codeOf(
        'https://annotations.asodya.com/v1/instant/test/',
      ),
      'test',
    );
  });

  testWidgets('a phone-sized browser gets compact mobile bar and full-screen '
      'options while keeping drawing and attachments available', (
    tester,
  ) async {
    final server = FakeRoomServer();
    server.items['ink'] = {
      'id': 'ink',
      'kind': 'shape',
      'shape': 'rectangle',
      'color': '#DC2626FF',
      'line_width': 2,
      'opacity': 1,
      'x': 100,
      'y': 100,
      'width': 200,
      'height': 80,
    };
    server.itemRevisions['ink'] = 1;
    await openRoom(tester, server, size: const Size(390, 844));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('paper-compact-bar')), findsOneWidget);
    expect(find.byKey(const Key('mobile-options-screen')), findsOneWidget);
    expect(find.byKey(const Key('mobile-mode-toggle')), findsOneWidget);
    expect(find.byKey(const Key('room-state-shared')), findsOneWidget);

    await tester.tap(find.byKey(const Key('mobile-options-screen')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mobile-options-page')), findsOneWidget);
    expect(find.byKey(const Key('mobile-opt-add-file')), findsOneWidget);
    expect(find.byKey(const Key('mobile-opt-add-link')), findsOneWidget);
    expect(find.byKey(const Key('mode-draw')), findsOneWidget);
    await tester.tap(find.byKey(const Key('mobile-options-close')));
    await tester.pumpAndSettle();
    await closeRoom(tester);
  });

  testWidgets('a desktop browser gets the full editor', (tester) async {
    final server = FakeRoomServer();
    await openRoom(tester, server);
    expect(find.byKey(const Key('mode-switch')), findsOneWidget);
    expect(find.byKey(const Key('paper-button')), findsOneWidget);
    await closeRoom(tester);
  });

  test('the join link is the room path, with no query or fragment', () {
    final uri = InstantRoomPage.joinUri('river lab/7');
    expect(uri.path, '/v1/instant/river%20lab%2F7');
    expect(uri.hasQuery && uri.query.isNotEmpty, isFalse);
    expect(uri.fragment, isEmpty);
  });

  test('production join links use only the configured public origin', () {
    Settings.use(const Settings(development: false));
    addTearDown(() => Settings.use(const Settings()));
    final uri = InstantRoomPage.joinUri('river lab/7');
    expect(uri.origin, 'https://annotations.asodya.com');
    expect(uri.path, '/v1/instant/river%20lab%2F7');
    expect(uri.userInfo, isEmpty);
    expect(uri.hasQuery && uri.query.isNotEmpty, isFalse);
    expect(uri.fragment, isEmpty);
  });

  test('a shared change to the open block closes it; other changes do not', () {
    Map<String, Object?> t(String id, String text) => {
      'id': id,
      'kind': 'text',
      'x': 96,
      'y': 32,
      'width': 320,
      'height': 32,
      'spans': [
        {'text': text},
      ],
    };
    final now = RoomShare.documentOf({
      'page': {
        'width': 1000,
        'background': {'kind': 'blank'},
      },
      'items': [t('a', 'mine'), t('b', 'other')],
    });
    InstantRoomDocument withItems(List<Map<String, Object?>> items) =>
        RoomShare.documentOf({...now.toJson(), 'items': items});
    bool closes(InstantRoomDocument next, String? open) =>
        InstantRoomHandler.changesOpenBlock(now, next, open);
    expect(closes(withItems([t('a', 'mine'), t('b', 'new')]), 'a'), isFalse);
    expect(closes(withItems([t('a', 'theirs'), t('b', 'other')]), 'a'), isTrue);
    expect(closes(withItems([t('b', 'other')]), 'a'), isTrue);
    expect(closes(withItems([t('a', 'theirs')]), null), isFalse);
  });

  testWidgets(
    'active IME composition blocks room receive from closing the open block '
    'while room expiry still clears it',
    (tester) async {
      final server = FakeRoomServer(code: 'ime-room');
      await openRoom(tester, server);
      final roomState = tester.state(find.byType(InstantRoomPage)) as dynamic;
      final InstantRoomHandler h = roomState.handler as InstantRoomHandler;
      final TextHandler text = h.text!;
      final canvas = find.byType(PaperCanvas);
      await tester.tapAt(tester.getCenter(canvas));
      await tester.pump();
      final openId = text.editing!;

      // First commit text so the block exists on the server.
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'hello\n',
          selection: TextSelection.collapsed(offset: 5),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump();

      // Start an active IME composition in the open QuillEditor.
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'hello nihon\n',
          selection: TextSelection.collapsed(offset: 11),
          composing: TextRange(start: 6, end: 11),
        ),
      );
      await tester.pump();
      expect(text.controller!.composing, isTrue);

      // Someone else changes the same block on the server while composing.
      server.items[openId] = {
        'id': openId,
        'kind': 'text',
        'x': 96,
        'y': 32,
        'width': 320,
        'height': 32,
        'spans': [
          {'text': 'remote overwrite'},
        ],
      };
      server.revision++;
      server.itemRevisions[openId] = (server.itemRevisions[openId] ?? 0) + 1;
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();

      // Because IME composition is active, the editor stays open.
      expect(text.editing, openId);
      expect(text.controller!.composing, isTrue);

      // Room expiry still forces close and clears content even while composing.
      h.room!.expire();
      h.share!.retry();
      await tester.pump(const Duration(milliseconds: 100));
      expect(text.editing, isNull);
      await closeRoom(tester);
    },
  );
}
