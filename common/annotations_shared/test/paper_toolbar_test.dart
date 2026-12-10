// The editor toolbar (annotations#31): one widget test per B7 rule and
// behavior, plus long-press names on touch.
import 'dart:io';

import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/models/toolbar_placement.dart';
import 'package:annotations_shared/domain/services/draw_tools.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:annotations_shared/domain/services/object_selection.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/controls.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/handlers/draw_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/attachment_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/point_edit_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/text_handler.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_screen.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design_goldens_test.dart' show loadAppFonts;
import 'draw_modes_test.dart' show drawNote;
import 'fixtures.dart';
import 'paper_canvas_test.dart' show MemoryStore, handlerFor, setWindow;

void main() {
  setUpAll(loadAppFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  late PaperHandler paper;
  late TextHandler texts;
  late DrawHandler draw;
  late PointEditHandler points;
  late Preferences preferences;

  Future<void> pump(
    WidgetTester tester, {
    NoteDocument? document,
    Size size = const Size(1280, 900),
    double textScale = 1,
    Brightness brightness = Brightness.light,
    PlatformProfile? profile,
    Size? paperScreenSize,
    bool typedOnly = false,
    Future<void> Function(
      BuildContext context,
      PaperHandler handler,
      AttachmentHandler attachments,
    )?
    onAddReport,
    Future<void> Function(
      BuildContext context,
      PaperHandler handler,
      AttachmentHandler attachments,
    )?
    onAddTaskCard,
    Future<void> Function(
      BuildContext context,
      PaperHandler handler,
      AttachmentHandler attachments,
    )?
    onCreateReport,
  }) async {
    await setWindow(tester, size);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    paper = handlerFor(document ?? drawNote());
    preferences = Preferences();
    await preferences.load();
    texts = TextHandler(paper: paper, preferences: preferences);
    draw = DrawHandler(
      paper: paper,
      preferences: preferences,
      onDrawMode: texts.end,
    );
    points = PointEditHandler(draw: draw);
    addTearDown(texts.dispose);
    addTearDown(points.dispose);
    addTearDown(draw.dispose);
    await tester.pumpWidget(
      AppScope(
        preferences: preferences,
        service: fixtureService(),
        workspace: profile == null
            ? null
            : LocalWorkspace(
                store: MemoryStore(),
                catalog: ProjectTagCatalog(),
                profile: profile,
              ),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: appTheme(brightness),
          localizationsDelegates:
              FlutterQuillLocalizations.localizationsDelegates,
          home: Material(
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox.fromSize(
                size: paperScreenSize,
                child: PaperScreen(
                  handler: paper,
                  text: texts,
                  draw: draw,
                  points: points,
                  typedOnly: typedOnly,
                  onAddReport: onAddReport,
                  onAddTaskCard: onAddTaskCard,
                  onCreateReport: onCreateReport,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  Finder byKey(String key) => find.byKey(Key(key));

  Alignment place(WidgetTester tester) =>
      tester.widget<Align>(byKey('toolbar-place')).alignment as Alignment;

  Axis axis(WidgetTester tester) => tester
      .widget<Flex>(
        find
            .descendant(of: byKey('paper-toolbar'), matching: find.byType(Flex))
            .first,
      )
      .direction;

  Future<void> finish(WidgetTester tester) async {
    texts.end();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  }

  Future<void> toDraw(WidgetTester tester) async {
    await tester.tap(byKey('mode-draw'));
    await tester.pump();
  }

  testWidgets('rule 1: it starts at the top', (tester) async {
    await pump(tester);
    expect(place(tester), Alignment.topCenter);
    expect(axis(tester), Axis.horizontal);
    await tester.pump();
    // The page starts below the docked toolbar, so nothing is hidden.
    final toolbar = tester.getRect(byKey('paper-toolbar'));
    expect(
      paper.view.value!.toScreen(Offset.zero).dy,
      greaterThan(toolbar.bottom),
    );
    await finish(tester);
  });

  testWidgets(
    'docked clearance follows the wrapped toolbar at phone and desktop sizes',
    (tester) async {
      for (final (size, scale) in [
        (const Size(390, 844), 1.0),
        (const Size(390, 844), 1.3),
        (const Size(900, 844), 1.3),
      ]) {
        await pump(tester, size: size, textScale: scale);
        await tester.pumpAndSettle();

        final toolbar = tester.getRect(byKey('paper-toolbar'));
        final insets = paper.toolbarInsets;
        expect(insets.top, closeTo(toolbar.height + 24, 0.1));
        expect(
          paper.view.value!.toScreen(Offset.zero).dy,
          greaterThan(toolbar.bottom),
        );
        for (final key in [
          'mode-type',
          'mode-draw',
          'toolbar-undo',
          'toolbar-redo',
          'toolbar-position',
        ]) {
          expect(
            byKey(key),
            findsOneWidget,
            reason: 'width=${size.width}, scale=$scale',
          );
        }
        await finish(tester);
      }
    },
  );

  testWidgets('expanded toolbar remeasures after a settled resize', (
    tester,
  ) async {
    await pump(tester, size: const Size(900, 844));
    await toDraw(tester);
    await tester.tap(byKey('toolbar-collapse'));
    await tester.pumpAndSettle();
    var toolbar = tester.getRect(byKey('paper-toolbar'));
    expect(paper.toolbarInsets.top, closeTo(toolbar.height + 24, 0.1));

    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    toolbar = tester.getRect(byKey('paper-toolbar'));
    expect(paper.toolbarInsets.top, closeTo(toolbar.height + 24, 0.1));
    expect(byKey('toolbar-expand'), findsOneWidget);

    await tester.tap(byKey('toolbar-expand'));
    await tester.pumpAndSettle();
    toolbar = tester.getRect(byKey('paper-toolbar'));
    expect(paper.toolbarInsets.top, closeTo(toolbar.height + 24, 0.1));
    expect(
      paper.view.value!.toScreen(Offset.zero).dy,
      greaterThan(toolbar.bottom),
    );
    await finish(tester);
  });

  testWidgets('Add menu reaches the owner-scoped Reports action', (
    tester,
  ) async {
    var invoked = false;
    await pump(
      tester,
      onAddReport: (context, handler, attachments) async {
        invoked = true;
      },
    );
    await tester.tap(byKey('add-menu'));
    await tester.pumpAndSettle();
    expect(byKey('add-reports-embed'), findsOneWidget);
    await tester.tap(byKey('add-reports-embed'));
    await tester.pumpAndSettle();
    expect(invoked, isTrue);
    await finish(tester);
  });

  testWidgets('Add menu reaches the create-chart action separately', (
    tester,
  ) async {
    var invoked = false;
    await pump(
      tester,
      onCreateReport: (context, handler, attachments) async {
        invoked = true;
      },
    );
    await tester.tap(byKey('add-menu'));
    await tester.pumpAndSettle();
    expect(byKey('create-reports-chart'), findsOneWidget);
    await tester.tap(byKey('create-reports-chart'));
    await tester.pumpAndSettle();
    expect(invoked, isTrue);
    await finish(tester);
  });

  testWidgets('Add menu reaches the existing task-card action', (tester) async {
    var invoked = false;
    await pump(
      tester,
      onAddTaskCard: (context, handler, attachments) async {
        invoked = true;
      },
    );
    await tester.tap(byKey('add-menu'));
    await tester.pumpAndSettle();
    expect(byKey('add-task-card'), findsOneWidget);
    await tester.tap(byKey('add-task-card'));
    await tester.pumpAndSettle();
    expect(invoked, isTrue);
    await finish(tester);
  });

  testWidgets('rule 2: the position menu docks at every edge or floats', (
    tester,
  ) async {
    await pump(tester);
    for (final (edge, align, dir) in const [
      (ToolbarEdge.left, Alignment.centerLeft, Axis.vertical),
      (ToolbarEdge.right, Alignment.centerRight, Axis.vertical),
      (ToolbarEdge.bottom, Alignment.bottomCenter, Axis.horizontal),
      (ToolbarEdge.top, Alignment.topCenter, Axis.horizontal),
    ]) {
      await tester.tap(byKey('toolbar-position'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('toolbar-at-${edge.name}'));
      await tester.pumpAndSettle();
      expect(place(tester), align, reason: edge.name);
      expect(axis(tester), dir, reason: edge.name);
    }
    await finish(tester);
  });

  testWidgets('rule 2: the move handle floats it and docks it near an edge', (
    tester,
  ) async {
    await pump(tester);
    final handle = tester.getCenter(byKey('toolbar-move'));
    await tester.dragFrom(handle, const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(preferences.toolbar.edge, ToolbarEdge.floating);
    // Tool buttons are not a drag handle: dragging one does not move it.
    final before = tester.getTopLeft(byKey('paper-toolbar'));
    await tester.drag(byKey('mode-type'), const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(byKey('paper-toolbar')), before);
    // A drop near the right edge docks there.
    await tester.dragFrom(
      tester.getCenter(byKey('toolbar-move')),
      Offset(1270.0 - tester.getCenter(byKey('toolbar-move')).dx, 0),
    );
    await tester.pumpAndSettle();
    expect(preferences.toolbar.edge, ToolbarEdge.right);
    await finish(tester);
  });

  testWidgets('rule 3: the controls follow the mode and the selection', (
    tester,
  ) async {
    await pump(tester);
    expect(byKey('draw-tool-round'), findsNothing, reason: 'Type mode');
    await toDraw(tester);
    for (final tool in DrawTool.values) {
      expect(
        byKey('draw-tool-${tool.name}'),
        findsOneWidget,
        reason: tool.name,
      );
    }
    expect(byKey('edit-points'), findsNothing);
    paper.select(ObjectSelection(['ink1']));
    await tester.pump();
    expect(byKey('edit-points'), findsOneWidget);
    await tester.tap(byKey('edit-points'));
    await tester.pump();
    expect(byKey('point-edit-panel'), findsOneWidget);
    expect(byKey('draw-tool-round'), findsNothing);
    await finish(tester);
  });

  testWidgets('the selection tool selects the drawing under the pointer', (
    tester,
  ) async {
    await pump(tester);
    await toDraw(tester);
    await tester.tap(byKey('draw-tool-select'));
    await tester.pump();
    await tester.tapAt(paper.view.value!.toScreen(const Offset(190, 262)));
    await tester.pump();
    expect(paper.selection.value.ids, ['ink1']);
    await tester.tapAt(paper.view.value!.toScreen(const Offset(700, 700)));
    await tester.pump();
    expect(paper.selection.value.isEmpty, isTrue);
    await finish(tester);
  });

  testWidgets('rule 4: tapping the active tool opens its settings', (
    tester,
  ) async {
    await pump(tester);
    await toDraw(tester);
    await tester.tap(byKey('draw-tool-round'));
    await tester.pumpAndSettle();
    expect(byKey('draw-settings'), findsOneWidget);
    // Rule 5 (outside tap): closes without drawing.
    final count = (paper.document.toJson()['items'] as List).length;
    await tester.tapAt(const Offset(640, 700));
    await tester.pumpAndSettle();
    expect(byKey('draw-settings'), findsNothing);
    expect((paper.document.toJson()['items'] as List).length, count);
    await finish(tester);
  });

  testWidgets('rule 6: collapse keeps the active tool and the danger mark', (
    tester,
  ) async {
    await pump(tester);
    await toDraw(tester);
    draw.selectTool(DrawTool.eraser);
    draw.setDangerous(true);
    await tester.pump();
    await tester.tap(byKey('toolbar-collapse'));
    await tester.pump();
    expect(byKey('toolbar-expand'), findsOneWidget);
    expect(byKey('draw-tool-eraser'), findsOneWidget);
    expect(byKey('draw-tool-round'), findsNothing);
    expect(byKey('toolbar-danger'), findsOneWidget);
    expect(byKey('eraser-danger-state'), findsOneWidget);
    await tester.tap(byKey('toolbar-expand'));
    await tester.pump();
    expect(byKey('draw-tool-round'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('rule 7: the placement is kept on this device', (tester) async {
    await pump(tester);
    await tester.tap(byKey('toolbar-position'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('toolbar-at-left'));
    await tester.pumpAndSettle();
    final again = Preferences();
    await again.load();
    expect(again.toolbar.edge, ToolbarEdge.left);
    await finish(tester);
  });

  testWidgets('rule 8: the keyboard moves it up and it comes back', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(byKey('toolbar-position'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('toolbar-at-bottom'));
    await tester.pumpAndSettle();
    final bottom = tester.getBottomLeft(byKey('paper-toolbar')).dy;
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    final up = tester.getBottomLeft(byKey('paper-toolbar')).dy;
    expect(up, lessThanOrEqualTo(900 - 300));
    tester.view.resetViewInsets();
    await tester.pump();
    expect(tester.getBottomLeft(byKey('paper-toolbar')).dy, bottom);
    expect(preferences.toolbar.edge, ToolbarEdge.bottom);
    await finish(tester);
  });

  testWidgets('a floating toolbar stays inside the screen after a resize', (
    tester,
  ) async {
    await pump(tester);
    await preferences.saveToolbar(
      const ToolbarPlacement(edge: ToolbarEdge.floating, x: 1, y: 1),
    );
    await pump(tester, size: const Size(700, 500));
    final r = tester.getRect(byKey('paper-toolbar'));
    expect(r.right, lessThanOrEqualTo(700));
    expect(r.bottom, lessThanOrEqualTo(500));
    await finish(tester);
  });

  testWidgets('narrow screens: More keeps the active tool visible', (
    tester,
  ) async {
    await pump(tester, size: const Size(420, 800));
    await toDraw(tester);
    expect(byKey('toolbar-more'), findsOneWidget);
    draw.selectTool(DrawTool.select);
    await tester.pump();
    expect(byKey('draw-tool-select'), findsOneWidget);
    await tester.tap(byKey('toolbar-more'));
    await tester.pumpAndSettle();
    final hidden = DrawTool.values.firstWhere(
      (t) => tester.any(byKey('toolbar-more-${t.name}')),
    );
    await tester.tap(byKey('toolbar-more-${hidden.name}'));
    await tester.pumpAndSettle();
    expect(draw.tools.active, hidden);
    expect(byKey('draw-tool-${hidden.name}'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('Notes has Undo and Redo; Instant has neither', (tester) async {
    await pump(tester);
    await toDraw(tester);
    expect(byKey('toolbar-undo'), findsOneWidget);
    draw.selectTool(DrawTool.eraser);
    await tester.pump();
    await tester.dragFrom(
      paper.view.value!.toScreen(const Offset(190, 240)),
      const Offset(0, 40),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(paper.canUndo, isTrue);
    await tester.tap(byKey('toolbar-undo'));
    await tester.pump();
    expect(paper.canRedo, isTrue);
    await tester.tap(byKey('toolbar-redo'));
    await tester.pump();
    expect(paper.canUndo, isTrue);
    await finish(tester);
    final room = NoteDocument.fromJson({
      'page': {
        'width': 1000,
        'background': {'kind': 'blank'},
      },
      'items': [],
    }, schema: DocumentSchema('instant-room', 1));
    await pump(tester, document: room);
    expect(byKey('toolbar-undo'), findsNothing);
    expect(byKey('toolbar-redo'), findsNothing);
    await finish(tester);
  });

  testWidgets('touch: a long press shows the name and runs nothing', (
    tester,
  ) async {
    await pump(tester);
    await toDraw(tester);
    final g = await tester.startGesture(
      tester.getCenter(byKey('draw-tool-flat')),
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('Flat pen'), findsOneWidget);
    expect(draw.tools.active, DrawTool.round, reason: 'the tool did not run');
    await g.up();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Flat pen'), findsNothing);
    expect(draw.tools.active, DrawTool.round);
    await finish(tester);
  });

  testWidgets(
    'narrow fullWriter keeps mode, move, dock, Focus and view lock reachable',
    (tester) async {
      await pump(
        tester,
        size: const Size(390, 844),
        profile: PlatformProfile.fullWriter,
      );
      expect(byKey('toolbar-expand'), findsOneWidget);
      expect(byKey('toolbar-move'), findsOneWidget);
      expect(byKey('toolbar-position'), findsOneWidget);
      expect(byKey('mode-type'), findsOneWidget);
      expect(byKey('mode-draw'), findsOneWidget);
      expect(byKey('view-lock'), findsOneWidget);
      expect(byKey('focus-start'), findsOneWidget);
      expect(byKey('paper-status-options-expand'), findsOneWidget);
      expect(find.bySemanticsLabel('Show view controls'), findsOneWidget);
      expect(byKey('paper-button'), findsNothing);
      expect(byKey('zoom-in'), findsNothing);
      expect(byKey('finger-settings'), findsNothing);
      final compactStatusHeight = tester.getRect(byKey('paper-status')).height;

      await tester.tap(byKey('toolbar-position'));
      await tester.pumpAndSettle();
      expect(byKey('toolbar-at-top'), findsOneWidget);
      expect(byKey('toolbar-at-bottom'), findsOneWidget);
      expect(byKey('toolbar-at-left'), findsOneWidget);
      expect(byKey('toolbar-at-right'), findsOneWidget);
      expect(byKey('toolbar-at-floating'), findsOneWidget);
      await tester.tap(byKey('toolbar-at-bottom'));
      await tester.pumpAndSettle();
      expect(place(tester), Alignment.bottomCenter);
      await tester.tap(byKey('toolbar-position'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('toolbar-at-top'));
      await tester.pumpAndSettle();

      await tester.tap(byKey('mode-draw'));
      await tester.pump();
      expect(byKey('mode-type'), findsOneWidget);
      expect(byKey('mode-draw'), findsOneWidget);
      expect(byKey('draw-tool-round'), findsOneWidget);
      expect(byKey('toolbar-expand'), findsOneWidget);

      await tester.tap(byKey('paper-status-options-expand'));
      await tester.pump();
      final expandedStatusHeight = tester.getRect(byKey('paper-status')).height;
      expect(expandedStatusHeight, greaterThan(compactStatusHeight));
      expect(byKey('paper-button'), findsOneWidget);
      expect(byKey('zoom-in'), findsOneWidget);
      expect(byKey('zoom-out'), findsOneWidget);
      expect(byKey('finger-settings'), findsOneWidget);
      await tester.tap(byKey('paper-button'));
      await tester.pumpAndSettle();
      expect(byKey('paper-grid'), findsOneWidget);
      await tester.tap(byKey('paper-grid'));
      await tester.pumpAndSettle();
      expect(paper.guides.pattern.name, 'grid');
      if (tester.any(byKey('paper-grid'))) {
        await tester.tap(byKey('paper-button'));
        await tester.pumpAndSettle();
      }
      expect(byKey('paper-grid'), findsNothing);
      final zoomBefore = paper.view.value!.zoom;
      await tester.tap(byKey('zoom-in'));
      await tester.pumpAndSettle();
      expect(paper.view.value!.zoom, greaterThan(zoomBefore));
      await tester.tap(byKey('finger-settings'));
      await tester.pumpAndSettle();
      expect(byKey('finger-navigation'), findsOneWidget);
      await tester.tap(byKey('finger-navigation'));
      await tester.pumpAndSettle();
      expect(preferences.fingerNavigation, isFalse);

      await tester.tap(byKey('focus-start'));
      await tester.pump();
      expect(byKey('paper-status'), findsNothing);
      expect(byKey('view-lock'), findsOneWidget);
      expect(byKey('toolbar-exit-focus'), findsOneWidget);
      expect(find.bySemanticsLabel('Exit Focus'), findsOneWidget);
      for (final key in [
        'paper-toolbar',
        'toolbar-move',
        'toolbar-position',
        'toolbar-expand',
        'mode-type',
        'mode-draw',
        'draw-tool-round',
      ]) {
        expect(byKey(key), findsNothing, reason: '$key is hidden in Focus');
      }
      final exitRect = tester.getRect(byKey('toolbar-exit-focus'));
      final lockRect = tester.getRect(byKey('view-lock'));
      expect(exitRect.left, lessThan(100));
      expect(lockRect.left - exitRect.right, lessThan(24));
      await tester.tap(byKey('view-lock'));
      expect(paper.locked, isTrue);
      await tester.tap(byKey('toolbar-exit-focus'));
      await tester.pump();
      expect(byKey('paper-toolbar'), findsNothing);
      await tester.tap(byKey('view-lock'));
      await tester.pump();
      await tester.tap(byKey('toolbar-exit-focus'));
      await tester.pump();
      expect(byKey('paper-status-options-collapse'), findsOneWidget);
      expect(byKey('paper-status'), findsOneWidget);
      expect(byKey('paper-button'), findsOneWidget);
      expect(byKey('zoom-in'), findsOneWidget);
      expect(byKey('finger-settings'), findsOneWidget);
      expect(byKey('view-lock'), findsOneWidget);

      // A compact fullWriter keeps its icon exit affordance when the toolbar
      // is docked vertically, where its extent is based on height.
      await tester.tap(byKey('toolbar-position'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('toolbar-at-left'));
      await tester.pumpAndSettle();
      expect(place(tester), Alignment.centerLeft);
      await tester.tap(byKey('focus-start'));
      await tester.pump();
      expect(byKey('toolbar-exit-focus'), findsOneWidget);
      expect(find.bySemanticsLabel('Exit Focus'), findsOneWidget);
      expect(
        tester.getRect(byKey('toolbar-exit-focus')).height,
        greaterThanOrEqualTo(36),
      );
      await tester.tap(byKey('toolbar-exit-focus'));
      await tester.pump();
      expect(byKey('paper-status'), findsOneWidget);
      expect(place(tester), Alignment.centerLeft);
      await finish(tester);
    },
  );

  testWidgets('narrow fullWriter collapse choices survive resizing', (
    tester,
  ) async {
    await pump(
      tester,
      size: const Size(390, 844),
      profile: PlatformProfile.fullWriter,
    );
    // Expanding is a deliberate choice; resizing must not reset it.
    final collapsedToolbarHeight = tester
        .getRect(byKey('paper-toolbar'))
        .height;
    await tester.tap(byKey('toolbar-expand'));
    await tester.pump();
    expect(
      tester.getRect(byKey('paper-toolbar')).height,
      greaterThan(collapsedToolbarHeight),
    );
    await toDraw(tester);
    expect(byKey('toolbar-more'), findsOneWidget);
    await tester.tap(byKey('paper-status-options-expand'));
    await tester.pump();
    await tester.tap(byKey('paper-status-options-collapse'));
    await tester.pump();

    await setWindow(tester, const Size(1280, 900));
    await tester.pumpAndSettle();
    expect(byKey('toolbar-collapse'), findsOneWidget);
    expect(byKey('paper-button'), findsOneWidget);

    await setWindow(tester, const Size(390, 844));
    await tester.pumpAndSettle();
    expect(byKey('toolbar-more'), findsOneWidget);
    expect(byKey('toolbar-expand'), findsNothing);
    expect(byKey('paper-status-options-expand'), findsOneWidget);
    expect(byKey('paper-button'), findsNothing);

    // An explicit collapse survives a second resize as well.
    await tester.tap(byKey('toolbar-position'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('toolbar-collapse-entry'));
    await tester.pumpAndSettle();
    expect(byKey('toolbar-expand'), findsOneWidget);
    await setWindow(tester, const Size(1280, 900));
    await tester.pumpAndSettle();
    expect(byKey('toolbar-expand'), findsOneWidget);
    await setWindow(tester, const Size(390, 844));
    await tester.pumpAndSettle();
    expect(byKey('toolbar-expand'), findsOneWidget);
    await finish(tester);
  });

  testWidgets(
    'lock moves only in normal unlocked state and restores its saved position',
    (tester) async {
      await pump(tester);
      final initial = tester.getRect(byKey('view-lock')).topLeft;
      await tester.drag(byKey('view-lock'), const Offset(160, -90));
      await tester.pumpAndSettle();
      final adjusted = tester.getRect(byKey('view-lock')).topLeft;
      expect((adjusted - initial).distance, greaterThan(100));
      expect(preferences.pageLockPosition, isNotNull);
      await tester.tap(byKey('view-lock'));
      await tester.pump();
      await tester.drag(byKey('view-lock'), const Offset(100, -60));
      await tester.pumpAndSettle();
      expect(tester.getRect(byKey('view-lock')).topLeft, adjusted);
      expect(paper.locked, isTrue);
      await tester.tap(byKey('view-lock'));
      await tester.pump();
      await tester.tap(byKey('focus-start'));
      await tester.pump();
      final focused = tester.getRect(byKey('view-lock')).topLeft;
      expect(focused.dx, lessThan(150));
      await tester.drag(byKey('view-lock'), const Offset(100, -60));
      await tester.pumpAndSettle();
      expect(tester.getRect(byKey('view-lock')).topLeft, focused);
      expect(paper.locked, isFalse);
      await tester.tap(byKey('view-lock'));
      await tester.pump();
      await tester.drag(byKey('view-lock'), const Offset(100, -60));
      await tester.pumpAndSettle();
      expect(tester.getRect(byKey('view-lock')).topLeft, focused);
      expect(paper.locked, isTrue);
      final exit = tester.widget<AppIconButton>(byKey('toolbar-exit-focus'));
      expect(exit.onPressed, isNull);
      await tester.tap(byKey('view-lock'));
      await tester.pump();
      await tester.tap(byKey('toolbar-exit-focus'));
      await tester.pumpAndSettle();
      expect(tester.getRect(byKey('view-lock')).topLeft, adjusted);
      final saved = preferences.pageLockPosition;
      await finish(tester);
      await pump(tester);
      expect(preferences.pageLockPosition, saved);
      expect(
        (tester.getRect(byKey('view-lock')).topLeft - adjusted).distance,
        lessThan(1),
      );
      await finish(tester);
    },
  );

  testWidgets(
    'lock preserves the selected blue pen and can include editing controls',
    (tester) async {
      await pump(tester);
      draw.setMode(SelectionTool.draw);
      draw.selectTool(DrawTool.brush);
      draw.change(const InkStyleChange(color: '#0044FFFF', width: 4));
      await tester.pump();
      paper.locked = true;
      draw.selectTool(DrawTool.flat);
      draw.setMode(SelectionTool.type);
      draw.change(const InkStyleChange(color: '#FF0000FF', width: 12));
      expect(draw.tools.active, DrawTool.brush);
      expect(draw.mode, SelectionTool.draw);
      expect(draw.style.color, '#0044FFFF');
      expect(draw.style.width, 4);
      paper.locked = false;
      await tester.pump();
      await tester.tap(byKey('finger-settings'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('lock-editing-controls'));
      await tester.pumpAndSettle();
      expect(preferences.lockEditingControls, isFalse);
      paper.locked = true;
      draw.selectTool(DrawTool.flat);
      expect(draw.tools.active, DrawTool.flat);
      expect(paper.locked, isTrue);
      await finish(tester);
    },
  );

  testWidgets('narrow fullWriter typed-only Focus retains compact controls', (
    tester,
  ) async {
    await pump(
      tester,
      size: const Size(390, 844),
      profile: PlatformProfile.fullWriter,
      typedOnly: true,
    );
    expect(byKey('toolbar-move'), findsOneWidget);
    expect(byKey('toolbar-position'), findsOneWidget);
    expect(byKey('toolbar-expand'), findsOneWidget);
    await tester.tap(byKey('focus-start'));
    await tester.pump();
    expect(byKey('paper-status'), findsNothing);
    for (final key in [
      'paper-toolbar',
      'toolbar-move',
      'toolbar-position',
      'toolbar-expand',
    ]) {
      expect(byKey(key), findsNothing);
    }
    expect(byKey('view-lock'), findsOneWidget);
    expect(byKey('toolbar-exit-focus'), findsOneWidget);
    expect(find.bySemanticsLabel('Exit Focus'), findsOneWidget);
    await tester.tap(byKey('toolbar-exit-focus'));
    await tester.pump();
    expect(byKey('paper-status'), findsOneWidget);
    expect(byKey('toolbar-expand'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('narrow fullWriter follows constrained screen width', (
    tester,
  ) async {
    await pump(
      tester,
      size: const Size(1280, 900),
      paperScreenSize: const Size(390, 844),
      profile: PlatformProfile.fullWriter,
    );
    expect(byKey('toolbar-expand'), findsOneWidget);
    expect(byKey('paper-status-options-expand'), findsOneWidget);
    expect(byKey('paper-button'), findsNothing);
    expect(byKey('focus-start'), findsOneWidget);
    expect(byKey('view-lock'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('fullWriter-wide and phone profile keep their existing density', (
    tester,
  ) async {
    await pump(
      tester,
      size: const Size(390, 844),
      profile: PlatformProfile.phone,
    );
    expect(byKey('toolbar-expand'), findsNothing);
    expect(byKey('paper-status-options-expand'), findsNothing);
    expect(byKey('paper-button'), findsOneWidget);
    expect(byKey('zoom-in'), findsOneWidget);
    await finish(tester);

    await pump(
      tester,
      size: const Size(1280, 900),
      profile: PlatformProfile.fullWriter,
    );
    expect(byKey('toolbar-expand'), findsNothing);
    expect(byKey('toolbar-collapse'), findsOneWidget);
    expect(byKey('paper-status-options-expand'), findsNothing);
    expect(byKey('paper-button'), findsOneWidget);
    expect(byKey('zoom-in'), findsOneWidget);
    await finish(tester);
  });

  // Review images for the manager (ANNOTATIONS_REVIEW_DIR).
  final review = Platform.environment['ANNOTATIONS_REVIEW_DIR'];
  for (final (mode, brightness) in const [
    ('light', Brightness.light),
    ('dark', Brightness.dark),
  ]) {
    testWidgets('review images, $mode', skip: review == null, (tester) async {
      Future<void> shot(String name) => expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('$review/toolbar_${name}_$mode.png'),
      );
      await pump(tester, brightness: brightness, size: const Size(1000, 640));
      await shot('type_top');
      await toDraw(tester);
      await shot('draw_top');
      await tester.tap(byKey('toolbar-position'));
      await tester.pumpAndSettle();
      await shot('position_menu');
      await tester.tap(byKey('toolbar-at-left'));
      await tester.pumpAndSettle();
      await shot('draw_left');
      draw.selectTool(DrawTool.eraser);
      draw.setDangerous(true);
      await tester.pump();
      if (tester.any(byKey('toolbar-collapse'))) {
        await tester.tap(byKey('toolbar-collapse'));
      } else {
        // A short side keeps Collapse in the position menu.
        await tester.tap(byKey('toolbar-position'));
        await tester.pumpAndSettle();
        await tester.tap(byKey('toolbar-collapse-entry'));
      }
      await tester.pumpAndSettle();
      await shot('collapsed_danger');
      await tester.tap(byKey('toolbar-expand'));
      draw.selectTool(DrawTool.round);
      await tester.pump();
      await pump(tester, brightness: brightness, size: const Size(420, 640));
      await toDraw(tester);
      await shot('narrow_more');
      await finish(tester);
    });
  }
}
