// Type and Draw modes, the four pens, tool settings and shapes
// (annotations#28): editing starts in Type mode, the switch keeps content
// and history, a mouse draws with the fixed width, a setting change never
// reshapes earlier strokes and reaches only selected ink, each tool keeps
// its settings, ink over text never opens a text cursor, and a finger draws
// only with its option on.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:annotations_shared/core/draw_settings.dart';
import 'package:annotations_shared/domain/models/ink.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/draw_tools.dart';
import 'package:annotations_shared/domain/services/editor_rules.dart';
import 'package:annotations_shared/domain/services/ink_outline.dart';
import 'package:annotations_shared/domain/services/note_history.dart';
import 'package:annotations_shared/domain/services/object_selection.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/presentation/frontend/components/draw_controls.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/handlers/draw_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/point_edit_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/text_handler.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_screen.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design_goldens_test.dart' show loadAppFonts;
import 'fixtures.dart';
import 'paper_canvas_test.dart'
    show handlerFor, schema, setWindow, stroke, text;

/// A page with a text block, two strokes and a rectangle.
NoteDocument drawNote() => NoteDocument.fromJson({
  'page': {
    'width': 1000,
    'background': {'kind': 'grid', 'spacing': 24, 'visibility': 0.5},
  },
  'items': [
    text('title', 40, 40, 520, 32, [
      {'text': 'Cell structure', 'size': 24, 'bold': true},
    ]),
    text('body', 40, 104, 424, 48, [
      {'text': 'The membrane controls what enters the cell.'},
    ]),
    stroke('ink1', 40, 260, length: 300, width: 4),
    stroke('ink2', 40, 320, length: 220, width: 6, color: '#FF1744FF'),
    {
      'id': 'box',
      'kind': 'shape',
      'shape': 'rectangle',
      'color': '#3D5AFEFF',
      'line_width': 2,
      'opacity': 1,
      'x': 600,
      'y': 240,
      'width': 200,
      'height': 120,
    },
  ],
}, schema: schema);

void main() {
  setUpAll(loadAppFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('drawing tools (domain)', () {
    test('the round pen is the first tool and each tool keeps its own', () {
      final tools = DrawTools.initial();
      expect(tools.active, DrawTool.round);
      final changed = tools
          .changed(DrawTool.round, const InkStyleChange(width: 9))
          .changed(DrawTool.flat, const InkStyleChange(color: '#FF1744FF'));
      expect(changed.pen(InkTool.round).width, 9);
      expect(changed.pen(InkTool.round).color, '#000000FF');
      expect(changed.pen(InkTool.flat).color, '#FF1744FF');
      expect(changed.pen(InkTool.flat).width, const DrawSettings().flatWidth);
      expect(changed.pen(InkTool.brush).width, const DrawSettings().brushWidth);
      // Only the flat pen has a tip angle.
      expect(
        changed
            .changed(DrawTool.round, const InkStyleChange(tipAngle: 1))
            .pen(InkTool.round)
            .tipAngle,
        isNull,
      );
      final back = DrawTools.fromJson(
        jsonDecode(jsonEncode(changed.withActive(DrawTool.shapes).toJson())),
      );
      expect(back.active, DrawTool.shapes);
      expect(back.pen(InkTool.round).width, 9);
      expect(back.pen(InkTool.flat).color, '#FF1744FF');
      expect(
        back.pen(InkTool.flat).tipAngle,
        const DrawSettings().flatTipAngle,
      );
    });

    test('a damaged device value keeps the first settings', () {
      final tools = DrawTools.fromJson({
        'active': 'laser',
        'round': {'width': -2, 'color': 'red', 'opacity': 3},
        'shapes': {'shape': 'star'},
      });
      expect(tools.active, DrawTool.round);
      expect(tools.pen(InkTool.round).width, const DrawSettings().roundWidth);
      expect(tools.pen(InkTool.round).color, '#000000FF');
      expect(tools.pen(InkTool.round).opacity, 1);
      expect(tools.shape.kind, ShapeKind.rectangle);
      expect(DrawTools.fromJson('x').active, DrawTool.round);
    });

    test('a shape drag gives a geometric shape; a click gives none', () {
      const style = ShapeStyle(color: '#000000FF', lineWidth: 2);
      final rect = shapeFromDrag(
        'r',
        ShapeKind.rectangle,
        const InkVec(300, 200),
        const InkVec(100, 120),
        style,
      )!;
      expect(
        [rect['x'], rect['y'], rect['width'], rect['height']],
        [100, 120, 200, 80],
      );
      final circle = shapeFromDrag(
        'c',
        ShapeKind.circle,
        const InkVec(100, 100),
        const InkVec(160, 140),
        style,
      )!;
      expect(circle['radius'], 30);
      expect(circle['center'], {'x': 130, 'y': 130});
      final triangle = shapeFromDrag(
        't',
        ShapeKind.triangle,
        const InkVec(0, 0),
        const InkVec(100, 50),
        style,
      )!;
      expect(triangle['points'], [
        {'x': 50, 'y': 0},
        {'x': 100, 'y': 50},
        {'x': 0, 'y': 50},
      ]);
      expect(
        shapeFromDrag(
          'x',
          ShapeKind.rectangle,
          const InkVec(10, 10),
          const InkVec(12, 11),
          style,
        ),
        isNull,
      );
      for (final shape in [rect, circle, triangle]) {
        expect(const EditorRules().addInk(drawNote(), shape).accepted, isTrue);
      }
    });

    test('selected ink is the strokes and shapes of the selection', () {
      final layout = DocumentLayout.of(drawNote())!;
      expect(selectedInk(layout, ObjectSelection(['body', 'ink2', 'box'])), [
        'ink2',
        'box',
      ]);
      expect(selectedInk(layout, ObjectSelection(['title'])), isEmpty);
    });
  });

  group('Type and Draw on the paper', () {
    late PaperHandler paper;
    late TextHandler texts;
    late DrawHandler draw;
    late PointEditHandler points;
    late Preferences preferences;
    var ids = 0;

    Future<void> pump(
      WidgetTester tester, {
      NoteDocument? document,
      Brightness brightness = Brightness.light,
      Size size = const Size(1280, 900),
      Preferences? prefs,
    }) async {
      await setWindow(tester, size);
      ids = 0;
      paper = handlerFor(document ?? drawNote());
      preferences = prefs ?? Preferences();
      texts = TextHandler(
        paper: paper,
        preferences: preferences,
        newId: () => 'text${ids++}',
      );
      draw = DrawHandler(
        paper: paper,
        preferences: preferences,
        onDrawMode: texts.end,
        newId: () => 'new${ids++}',
      );
      points = PointEditHandler(draw: draw);
      addTearDown(texts.dispose);
      addTearDown(draw.dispose);
      addTearDown(points.dispose);
      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: fixtureService(),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: appTheme(brightness),
            localizationsDelegates:
                FlutterQuillLocalizations.localizationsDelegates,
            home: MediaQuery(
              data: MediaQueryData(size: size),
              child: Material(
                child: PaperScreen(
                  handler: paper,
                  text: texts,
                  draw: draw,
                  points: points,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    Offset screenOf(double x, double y) =>
        paper.view.value!.toScreen(Offset(x, y));

    Finder byKey(String key) => find.byKey(Key(key));

    Map<String, Object?>? item(String id) {
      for (final it in paper.document.toJson()['items'] as List) {
        if ((it as Map)['id'] == id) return it.cast<String, Object?>();
      }
      return null;
    }

    List<Map<String, Object?>> items() => [
      for (final it in paper.document.toJson()['items'] as List)
        (it as Map).cast<String, Object?>(),
    ];

    NotesEditor notes() => paper.session as NotesEditor;

    /// A drag on the page with [kind] through [points] (page units).
    Future<void> drag(
      WidgetTester tester,
      List<Offset> points, {
      PointerDeviceKind kind = PointerDeviceKind.mouse,
      int pointer = 1,
    }) async {
      final g = await tester.createGesture(kind: kind, pointer: pointer);
      await g.down(screenOf(points.first.dx, points.first.dy));
      await tester.pump();
      for (final p in points.skip(1)) {
        await g.moveTo(screenOf(p.dx, p.dy));
        await tester.pump();
      }
      await g.up();
      await tester.pump();
    }

    List<Offset> line(double x, double y, {double length = 200}) => [
      for (var i = 0; i <= 10; i++)
        Offset(x + length * i / 10, y + (i.isEven ? 0 : 8)),
    ];

    Future<void> finish(WidgetTester tester) async {
      texts.end();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    }

    Future<void> toDraw(WidgetTester tester) async {
      await tester.tap(byKey('mode-draw'));
      await tester.pump();
    }

    testWidgets(
      'Draw Select exposes Group and Ungroup directly for multi-selection',
      (tester) async {
        await pump(tester);
        await toDraw(tester);
        draw.selectTool(DrawTool.select);
        paper.select(ObjectSelection(['ink1', 'ink2']));
        await tester.pump();
        expect(byKey('selection-group'), findsOneWidget);
        await tester.tap(byKey('selection-group'));
        await tester.pump();
        expect(byKey('selection-ungroup'), findsOneWidget);
        await tester.tap(byKey('selection-ungroup'));
        await tester.pump();
        expect(paper.selection.value.ids, containsAll(['ink1', 'ink2']));
        await finish(tester);
      },
    );

    testWidgets('editing starts in Type mode with the switch visible', (
      tester,
    ) async {
      await pump(tester);
      expect(draw.mode, SelectionTool.type);
      expect(byKey('mode-switch'), findsOneWidget);
      expect(byKey('draw-tools'), findsNothing);
      // A mouse drag in Type mode draws nothing.
      await drag(tester, line(60, 600));
      expect(items(), hasLength(5));
      await toDraw(tester);
      expect(draw.mode, SelectionTool.draw);
      expect(paper.tool, SelectionTool.draw);
      expect(byKey('mode-switch'), findsOneWidget);
      expect(byKey('draw-tools'), findsOneWidget);
      expect(draw.tools.active, DrawTool.round);
      expect(
        tester.getSemantics(byKey('mode-draw')).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      await finish(tester);
    });

    testWidgets('switching modes keeps content, selection and history', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      await drag(tester, line(60, 600));
      expect(notes().stepsBack, 1);
      paper.select(ObjectSelection(['ink1']));
      final before = jsonEncode(paper.document.toJson());
      for (var i = 0; i < 3; i++) {
        await tester.tap(byKey('mode-type'));
        await tester.pump();
        await toDraw(tester);
      }
      expect(jsonEncode(paper.document.toJson()), before);
      expect(notes().stepsBack, 1);
      expect(notes().stepsForward, 0);
      expect(paper.selection.value, ObjectSelection(['ink1']));
      // The document has no mode: it is local editor state.
      expect(before.contains('draw'), isFalse);
      notes().undo();
      expect(items(), hasLength(5));
      await finish(tester);
    });

    testWidgets('a mouse without pressure draws with the fixed width', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      draw.selectTool(DrawTool.brush);
      await drag(tester, line(60, 600));
      final s = item('new0')!;
      expect(s['tool'], 'brush');
      expect(s['width'], const DrawSettings().brushWidth);
      final samples = cols(s['samples']);
      expect(samples.pressure, isNull);
      expect((samples.x as List).length, 11);
      // The outline has the selected width everywhere.
      final outline = strokeOutline(
        DocumentItem.fromJson(s, family: DocumentFamily.original) as StrokeItem,
      )!;
      final widths = <double>{};
      for (final piece in outline.pieces) {
        final ys = piece.map((v) => v.y);
        widths.add(
          (ys.reduce((a, b) => a > b ? a : b) -
                  ys.reduce((a, b) => a < b ? a : b))
              .roundToDouble(),
        );
      }
      expect(widths.reduce((a, b) => a > b ? a : b), lessThanOrEqualTo(14));
      expect(
        Brushes.of('brush', 1)!.widthScale(null),
        1,
        reason: 'no pressure is the selected width',
      );
      expect(notes().stepsBack, 1, reason: 'one stroke is one step');
      expect(paper.activeInk.value, isNull);
      await finish(tester);
    });

    testWidgets('a pen stores its pressure; the eraser end draws nothing', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      draw.selectTool(DrawTool.brush);
      final points = line(60, 600);
      final start = screenOf(points.first.dx, points.first.dy);
      tester.binding.handlePointerEvent(
        PointerDownEvent(
          pointer: 7,
          kind: PointerDeviceKind.stylus,
          position: start,
          pressure: 0.2,
          pressureMin: 0,
          pressureMax: 1,
        ),
      );
      for (final (i, p) in points.skip(1).indexed) {
        tester.binding.handlePointerEvent(
          PointerMoveEvent(
            pointer: 7,
            kind: PointerDeviceKind.stylus,
            position: screenOf(p.dx, p.dy),
            pressure: 0.2 + i * 0.07,
            pressureMin: 0,
            pressureMax: 1,
            timeStamp: Duration(milliseconds: 8 * (i + 1)),
          ),
        );
      }
      tester.binding.handlePointerEvent(
        PointerUpEvent(
          pointer: 7,
          kind: PointerDeviceKind.stylus,
          position: screenOf(points.last.dx, points.last.dy),
          pressureMin: 0,
          pressureMax: 1,
        ),
      );
      await tester.pump();
      final pressure = cols(item('new0')!['samples']).pressure as List;
      expect(pressure.first, 200);
      expect(pressure[5], greaterThan(pressure.first as int));
      await drag(tester, line(60, 700), kind: PointerDeviceKind.invertedStylus);
      expect(items(), hasLength(6));
      await finish(tester);
    });

    testWidgets('a pen setting change never changes earlier strokes', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      await drag(tester, line(60, 600));
      final first = jsonEncode(item('new0'));
      final steps = notes().stepsBack;
      draw.change(const InkStyleChange(width: 12, color: '#3D5AFEFF'));
      draw.change(const InkStyleChange(opacity: 0.5));
      expect(jsonEncode(item('new0')), first);
      expect(notes().stepsBack, steps, reason: 'tool settings are no step');
      await drag(tester, line(60, 700));
      final second = item('new1')!;
      expect(second['width'], 12);
      expect(second['color'], '#3D5AFEFF');
      expect(second['opacity'], 0.5);
      expect(jsonEncode(item('new0')), first);
      await finish(tester);
    });

    testWidgets('with ink selected a change reaches only that ink', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      final ink1 = jsonEncode(item('ink1'));
      final body = jsonEncode(item('body'));
      final tool = draw.tools.pen(InkTool.round);
      paper.select(ObjectSelection(['ink2', 'box', 'body']));
      expect(draw.editsSelection, isTrue);
      expect(draw.style.width, 6, reason: 'the panel shows the selection');
      // A slider drag shows its value and changes nothing until its end.
      draw.change(const InkStyleChange(width: 9), done: false);
      expect(draw.style.width, 9);
      expect(item('ink2')!['width'], 6);
      draw.change(const InkStyleChange(width: 10));
      expect(item('ink2')!['width'], 10);
      expect(item('box')!['line_width'], 10);
      expect(notes().stepsBack, 1, reason: 'one change is one step');
      draw.change(const InkStyleChange(color: '#00C853FF'));
      expect(item('ink2')!['color'], '#00C853FF');
      expect(item('box')!['color'], '#00C853FF');
      expect(notes().stepsBack, 2);
      // Unselected ink, text and the tool settings stay.
      expect(jsonEncode(item('ink1')), ink1);
      expect(jsonEncode(item('body')), body);
      expect(draw.tools.pen(InkTool.round).width, tool.width);
      expect(draw.tools.pen(InkTool.round).color, tool.color);
      // The shape keeps its form: the tool and brush version of a stroke
      // stay, so the line is not reshaped.
      expect(item('ink2')!['tool'], 'round');
      expect(item('ink2')!['nodes'], isNotEmpty);
      notes().undo();
      expect(item('ink2')!['color'], '#FF1744FF');
      expect(item('ink2')!['width'], 10);
      await finish(tester);
    });

    testWidgets('Apply pen style reshapes only the selected strokes', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      final ink1 = jsonEncode(item('ink1'));
      final box = jsonEncode(item('box'));
      draw.selectTool(DrawTool.flat);
      final flat = draw.tools.pen(InkTool.flat);
      // Without selected strokes there is no action.
      expect(draw.applyPenStyle(DrawTool.flat), isNull);
      paper.select(ObjectSelection(['ink2', 'box']));
      expect(draw.selectedStrokeIds, ['ink2']);
      final nodes = item('ink2')!['nodes'];
      final steps = notes().stepsBack;
      // The panel of a pen offers the action; the shapes panel does not.
      await tester.pump();
      await tester.tap(byKey('draw-tool-flat'));
      await tester.pumpAndSettle();
      expect(byKey('apply-pen-style'), findsOneWidget);
      await tester.tap(byKey('apply-pen-style'));
      await tester.pumpAndSettle();
      final ink2 = item('ink2')!;
      expect(ink2['tool'], 'flat');
      expect(ink2['width'], flat.width);
      expect(ink2['color'], flat.color);
      expect(ink2['nodes'], nodes, reason: 'the points stay, the look changes');
      expect(notes().stepsBack, steps + 1, reason: 'one Undo step');
      // Shapes, unselected ink and the tool settings stay.
      expect(jsonEncode(item('box')), box);
      expect(jsonEncode(item('ink1')), ink1);
      expect(draw.tools.pen(InkTool.flat).width, flat.width);
      notes().undo();
      expect(item('ink2')!['tool'], 'round');
      await tester.tapAt(const Offset(5, 635));
      await tester.pumpAndSettle();
      await tester.tap(byKey('draw-tool-shapes'));
      await tester.pump();
      await tester.tap(byKey('draw-tool-shapes'));
      await tester.pumpAndSettle();
      expect(byKey('apply-pen-style'), findsNothing);
      await finish(tester);
    });

    testWidgets('Edit points: a converted rectangle moves one corner only', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      paper.select(ObjectSelection(['box']));
      expect(draw.editAsPath()?.accepted, isTrue);
      await tester.pump();
      expect(points.active, isTrue);
      expect(byKey('point-edit-panel'), findsOneWidget);
      final before = [
        for (final n in item('box')!['nodes'] as List) Map.of(n as Map),
      ];
      final steps = notes().stepsBack;
      // Drag the top right corner; the outline previews, the release commits.
      await drag(tester, [
        const Offset(800, 240),
        const Offset(820, 230),
        const Offset(840, 220),
      ]);
      final after = item('box')!['nodes'] as List;
      expect((after[1] as Map)['x'], 84000);
      expect((after[1] as Map)['y'], 22000);
      for (final k in [0, 2, 3]) {
        expect(after[k], before[k], reason: 'node $k stays');
      }
      expect(notes().stepsBack, steps + 1, reason: 'one drag is one step');
      notes().undo();
      expect((item('box')!['nodes'] as List)[1], before[1]);
      await tester.tap(byKey('point-done'));
      await tester.pump();
      expect(points.active, isFalse);
      await finish(tester);
    });

    testWidgets('a point edit that makes the group overlap a block is red', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      expect(
        paper
            .apply(
              HistoryCommand(CommandKind.group),
              (rules, d) => rules.group(d, ['body', 'ink2'], 'g1'),
            )
            .accepted,
        isTrue,
      );
      paper.select(ObjectSelection(['g1']));
      await tester.pump();
      // The group is selected; a tap on its drawing selects that member.
      final start = InkVec.hundredths(
        (((item('ink2')!['nodes'] as List).first as Map)['x'] as int),
        (((item('ink2')!['nodes'] as List).first as Map)['y'] as int),
      );
      await drag(tester, [Offset(start.x + 2, start.y)]);
      expect(points.target, 'ink2');
      final last = points.storedNodes.last.point;
      final stored = jsonEncode(item('ink2'));
      final steps = notes().stepsBack;
      // Pulling the end up into the title makes the group overlap that block.
      await drag(tester, [
        Offset(last.x, last.y),
        Offset(last.x, last.y - 120),
        const Offset(300, 56),
      ]);
      expect(jsonEncode(item('ink2')), stored);
      expect(notes().stepsBack, steps);
      expect(points.rejected?.code, 'group_overlap');
      expect(byKey('point-edit-rejected'), findsOneWidget);
      await finish(tester);
    });

    for (final zoom in [0.7, 1.6, 2.4]) {
      testWidgets('Draw Select yields an actual dot drag at zoom $zoom', (
        tester,
      ) async {
        await pump(tester);
        await toDraw(tester);
        paper.zoomTo(zoom, focal: screenOf(40, 260));
        await tester.pump();
        draw.selectTool(DrawTool.select);
        paper.select(ObjectSelection(['ink1']));
        await tester.pump();
        await tester.tap(byKey('edit-points'));
        await tester.pump();
        final before = points.storedNodes.first;
        final steps = notes().stepsBack;
        await drag(tester, [
          Offset(before.x / 100, before.y / 100),
          Offset(before.x / 100 + 40, before.y / 100 + 24),
        ]);
        expect(points.storedNodes.first.x, before.x + 4000);
        expect(points.storedNodes.first.y, before.y + 2400);
        expect(paper.selection.value.isEmpty, isTrue);
        expect(notes().stepsBack, steps + 1);
        final reopened = NoteDocument.fromJson(
          paper.document.toJson(),
          schema: paper.document.schema,
        );
        expect(reopened.toJson(), paper.document.toJson());
        paper.undo();
        expect(points.storedNodes.first.x, before.x);
        expect(points.storedNodes.first.y, before.y);
        await finish(tester);
      });
    }

    for (final kind in [
      PointerDeviceKind.mouse,
      PointerDeviceKind.stylus,
      PointerDeviceKind.touch,
    ]) {
      testWidgets('$kind release relocation never adds an ink segment', (
        tester,
      ) async {
        await pump(tester);
        await toDraw(tester);
        if (kind == PointerDeviceKind.touch) {
          await preferences.setFingerDrawing(true);
        }
        final start = screenOf(400, 600);
        void send(PointerEvent event) =>
            tester.binding.handlePointerEvent(event);
        send(
          PointerDownEvent(
            pointer: 81,
            kind: kind,
            position: start,
            buttons: kPrimaryMouseButton,
          ),
        );
        send(
          PointerMoveEvent(
            pointer: 81,
            kind: kind,
            position: screenOf(500, 650),
            buttons: kPrimaryMouseButton,
          ),
        );
        send(
          PointerMoveEvent(
            pointer: 81,
            kind: kind,
            position: screenOf(0, 0),
            buttons: kPrimaryMouseButton,
            synthesized: true,
          ),
        );
        send(PointerUpEvent(pointer: 81, kind: kind, position: screenOf(0, 0)));
        await tester.pump();
        final samples = cols(item('new0')!['samples']);
        expect(samples.x, [40000, 50000]);
        expect(samples.y, [60000, 65000]);
        // A separate stroke may deliberately cross to the same origin.
        await drag(
          tester,
          [const Offset(500, 650), const Offset(0, 0)],
          kind: kind,
          pointer: 82,
        );
        final intentional = cols(item('new1')!['samples']);
        expect((intentional.x as List).last, 0);
        expect((intentional.y as List).last, 0);
        expect(items().length, 7);
        final reopened = NoteDocument.fromJson(
          paper.document.toJson(),
          schema: paper.document.schema,
        );
        expect(reopened.toJson(), paper.document.toJson());
        await finish(tester);
      });
    }

    testWidgets('every point command works with keys and buttons', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      paper.select(ObjectSelection(['ink1']));
      await tester.pump();
      await tester.tap(byKey('edit-points'));
      await tester.pump();
      expect(points.target, 'ink1');
      final count = points.storedNodes.length;
      // Tab selects a point; arrows move it; Shift moves 10 units.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(points.node, 0);
      final x0 = points.storedNodes.first.x;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(points.storedNodes.first.x, x0 + 100);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      // Buttons: add a point after the selected one, make it a corner.
      await tester.tap(byKey('point-add'));
      await tester.pump();
      expect(points.storedNodes.length, count + 1);
      expect(points.node, 1);
      await tester.tap(byKey('point-corner'));
      await tester.pump();
      expect(points.storedNodes[1].corner, isTrue);
      await tester.tap(byKey('point-smooth'));
      await tester.pump();
      expect(points.storedNodes[1].mode, NodeMode.smooth);
      // Delete removes it again; Escape ends point editing.
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pump();
      expect(points.storedNodes.length, count);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(points.active, isFalse);
      await finish(tester);
    });

    Future<void> eraserPanel(WidgetTester tester) async {
      if (draw.tools.active != DrawTool.eraser) {
        await tester.tap(byKey('draw-tool-eraser'));
        await tester.pump();
      }
      await tester.tap(byKey('draw-tool-eraser'));
      await tester.pumpAndSettle();
    }

    testWidgets('the normal eraser over text changes nothing', (tester) async {
      await pump(tester);
      await toDraw(tester);
      final before = jsonEncode(paper.document.toJson());
      await tester.tap(byKey('draw-tool-eraser'));
      await tester.pump();
      // Across the title and the body text, away from every drawing.
      await drag(tester, [
        const Offset(60, 50),
        const Offset(300, 60),
        const Offset(300, 120),
        const Offset(60, 130),
      ]);
      expect(jsonEncode(paper.document.toJson()), before);
      await finish(tester);
    });

    testWidgets('partial erasing cuts a stroke live; one Undo step', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      await tester.tap(byKey('draw-tool-eraser'));
      await tester.pump();
      expect(draw.tools.eraser.mode, EraserMode.partialStroke);
      final before = jsonEncode(paper.document.toJson());
      final steps = notes().stepsBack;
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await g.down(screenOf(190, 240));
      await tester.pump();
      await g.moveTo(screenOf(190, 280));
      await tester.pump();
      // Live: the stroke is already cut while the button is down.
      expect(item('ink1'), isNull);
      expect(byKey('eraser-circle'), findsOneWidget);
      await g.up();
      await tester.pump();
      expect(byKey('eraser-circle'), findsNothing);
      final pieces = items().where((it) => it['tool'] == 'round').length;
      expect(pieces, greaterThanOrEqualTo(2));
      expect(notes().stepsBack, steps + 1);
      notes().undo();
      expect(jsonEncode(paper.document.toJson()), before);
      await finish(tester);
    });

    testWidgets('a cancelled erase restores the page and leaves no step', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      await tester.tap(byKey('draw-tool-eraser'));
      await tester.pump();
      final before = jsonEncode(paper.document.toJson());
      final steps = notes().stepsBack;
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await g.down(screenOf(190, 240));
      await g.moveTo(screenOf(190, 280));
      await tester.pump();
      expect(item('ink1'), isNull);
      await g.cancel();
      await tester.pump();
      expect(jsonEncode(paper.document.toJson()), before);
      expect(notes().stepsBack, steps);
      await finish(tester);
    });

    testWidgets('the eraser end of a pen erases with the normal eraser', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      expect(draw.tools.active, DrawTool.round);
      await drag(tester, [
        const Offset(190, 240),
        const Offset(190, 280),
      ], kind: PointerDeviceKind.invertedStylus);
      expect(item('ink1'), isNull);
      expect(item('title'), isNotNull);
      await finish(tester);
    });

    testWidgets('delete anything: warning, red state, whole objects, reset', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      await eraserPanel(tester);
      expect(draw.dangerous, isFalse, reason: 'off at first');
      await tester.tap(byKey('eraser-dangerous-on'));
      await tester.pumpAndSettle();
      expect(draw.dangerous, isTrue);
      expect(byKey('eraser-danger-warning'), findsOneWidget);
      expect(find.textContaining('Undo brings them back'), findsOneWidget);
      expect(byKey('eraser-danger-state'), findsOneWidget);
      await tester.tapAt(const Offset(5, 635));
      await tester.pumpAndSettle();
      expect(byKey('eraser-danger-state'), findsOneWidget);
      // The title is removed whole; the body under nothing stays.
      final steps = notes().stepsBack;
      await drag(tester, [const Offset(80, 68), const Offset(90, 68)]);
      expect(item('title'), isNull);
      expect(item('body'), isNotNull);
      expect(notes().stepsBack, steps + 1);
      notes().undo();
      expect(item('title'), isNotNull);
      // Leaving the eraser turns delete anything off.
      draw.selectTool(DrawTool.round);
      await tester.pump();
      expect(draw.dangerous, isFalse);
      expect(byKey('eraser-danger-state'), findsNothing);
      draw.selectTool(DrawTool.eraser);
      expect(draw.dangerous, isFalse);
      await finish(tester);
    });

    testWidgets('delete anything hides the line choice and restores it', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      draw.setEraser(mode: EraserMode.wholeStroke);
      await eraserPanel(tester);
      expect(byKey('eraser-mode-wholeStroke'), findsOneWidget);
      await tester.tap(byKey('eraser-dangerous-on'));
      await tester.pumpAndSettle();
      expect(byKey('eraser-mode-wholeStroke'), findsNothing);
      expect(byKey('eraser-mode-partialStroke'), findsNothing);
      await tester.tap(byKey('eraser-dangerous-off'));
      await tester.pumpAndSettle();
      expect(byKey('eraser-mode-wholeStroke'), findsOneWidget);
      // The previous choice comes back.
      expect(draw.tools.eraser.mode, EraserMode.wholeStroke);
      await finish(tester);
    });

    testWidgets('Instant: the delete anything warning promises no Undo', (
      tester,
    ) async {
      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: fixtureService(),
          child: MaterialApp(
            home: Material(
              child: EraserSettingsPanel(
                eraser: const EraserSettings(radius: 8),
                dangerous: true,
                warning: true,
                instant: true,
                onMode: (_) {},
                onRadius: (_, _) {},
                onDangerous: (_) {},
                onCloseWarning: () {},
              ),
            ),
          ),
        ),
      );
      expect(find.textContaining('Undo'), findsNothing);
      expect(find.textContaining('for everyone in this room'), findsOneWidget);
    });

    testWidgets('each tool remembers its settings on this device', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      draw.change(const InkStyleChange(width: 5, color: '#FF1744FF'));
      draw.selectTool(DrawTool.flat);
      draw.change(const InkStyleChange(tipAngle: 1.2, width: 14));
      draw.selectTool(DrawTool.highlighter);
      expect(draw.style.opacity, const DrawSettings().highlighterOpacity);
      draw.selectTool(DrawTool.round);
      expect(draw.style.width, 5);
      expect(draw.style.color, '#FF1744FF');
      draw.selectTool(DrawTool.flat);
      expect(draw.style.width, 14);
      expect(draw.style.tipAngle, 1.2);
      await drag(tester, line(60, 600));
      expect(item('new0')!['tool'], 'flat');
      expect(item('new0')!['tip_angle'], 1.2);
      // Another editor on this device starts with the same tools.
      final again = Preferences();
      await again.load();
      expect(again.drawTools.active, DrawTool.flat);
      expect(again.drawTools.pen(InkTool.round).width, 5);
      expect(again.drawTools.pen(InkTool.flat).tipAngle, 1.2);
      await finish(tester);
    });

    testWidgets('ink over text never opens a text cursor in Draw mode', (
      tester,
    ) async {
      await pump(tester);
      // An open block closes when Draw mode starts.
      await tester.tapAt(screenOf(60, 110));
      await tester.pump();
      await tester.pump();
      expect(texts.editing, 'body');
      await toDraw(tester);
      expect(texts.editing, isNull);
      // A click on text draws a dot and opens nothing.
      await drag(tester, [const Offset(60, 110)]);
      await tester.pump();
      expect(texts.editing, isNull);
      expect(item('new0')!['kind'], 'stroke');
      // A stroke across the text block is ink; the text stays.
      final body = jsonEncode(item('body'));
      await drag(tester, line(50, 110, length: 380));
      await tester.pump();
      expect(texts.editing, isNull);
      expect(item('new1')!['kind'], 'stroke');
      expect(jsonEncode(item('body')), body);
      expect(find.byType(QuillEditor), findsNothing);
      await finish(tester);
    });

    testWidgets('a finger draws only when finger drawing is on', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      expect(preferences.fingerDrawing, isFalse);
      await drag(tester, line(60, 600), kind: PointerDeviceKind.touch);
      expect(items(), hasLength(5));
      await preferences.setFingerDrawing(true);
      final scroll = paper.view.value!.scroll;
      await drag(tester, line(60, 600), kind: PointerDeviceKind.touch);
      expect(items(), hasLength(6));
      expect(paper.view.value!.scroll, scroll, reason: 'drawing never pans');
      // A second finger stops the stroke: nothing is stored.
      final a = await tester.createGesture(
        kind: PointerDeviceKind.touch,
        pointer: 21,
      );
      await a.down(screenOf(60, 700));
      await a.moveTo(screenOf(120, 720));
      await tester.pump();
      expect(draw.isDrawing, isTrue);
      final b = await tester.createGesture(
        kind: PointerDeviceKind.touch,
        pointer: 22,
      );
      await b.down(screenOf(300, 700));
      await tester.pump();
      expect(draw.isDrawing, isFalse);
      expect(paper.activeInk.value, isNull);
      await a.up();
      await b.up();
      await tester.pump();
      expect(items(), hasLength(6));
      await finish(tester);
    });

    testWidgets('switching modes during a stroke cancels it safely', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      final g = await tester.createGesture(kind: PointerDeviceKind.stylus);
      await g.down(screenOf(60, 600));
      await g.moveTo(screenOf(120, 610));
      await tester.pump();
      expect(paper.activeInk.value, isNotNull);
      draw.setMode(SelectionTool.type);
      expect(paper.activeInk.value, isNull);
      await g.moveTo(screenOf(180, 620));
      await g.up();
      await tester.pump();
      expect(items(), hasLength(5));
      expect(notes().stepsBack, 0);
      await finish(tester);
    });

    testWidgets('the highlighter is broad and transparent', (tester) async {
      await pump(tester);
      await toDraw(tester);
      draw.selectTool(DrawTool.highlighter);
      await drag(tester, line(40, 120, length: 300));
      final h = item('new0')!;
      expect(h['tool'], 'highlighter');
      expect(h['width'], const DrawSettings().highlighterWidth);
      expect(h['opacity'], const DrawSettings().highlighterOpacity);
      expect(item('body')!['spans'], isNotEmpty);
      await finish(tester);
    });

    testWidgets('shapes: draw, choose the kind, Edit as path', (tester) async {
      await pump(tester);
      await toDraw(tester);
      await tester.tap(byKey('draw-tool-shapes'));
      await tester.pump();
      expect(draw.tools.active, DrawTool.shapes);
      await drag(tester, [const Offset(100, 500), const Offset(300, 620)]);
      final rect = item('new0')!;
      expect(rect['shape'], 'rectangle');
      expect(
        [rect['x'], rect['y'], rect['width'], rect['height']],
        [100, 500, 200, 120],
      );
      // Tapping the active tool opens its settings with the shape choice.
      await tester.tap(byKey('draw-tool-shapes'));
      await tester.pumpAndSettle();
      expect(byKey('draw-settings'), findsOneWidget);
      expect(byKey('edit-as-path'), findsNothing);
      await tester.tap(byKey('shape-circle'));
      await tester.pumpAndSettle();
      expect(draw.tools.shape.kind, ShapeKind.circle);
      await tester.tapAt(const Offset(5, 890));
      await tester.pumpAndSettle();
      expect(items(), hasLength(6), reason: 'closing the panel draws nothing');
      await drag(tester, [const Offset(400, 500), const Offset(480, 560)]);
      expect(item('new1')!['shape'], 'circle');
      // A tiny drag adds nothing.
      await drag(tester, [const Offset(600, 500), const Offset(601, 501)]);
      expect(items(), hasLength(7));
      // Edit as path for one selected shape: one step, then point editing.
      paper.select(ObjectSelection(['new0']));
      await tester.tap(byKey('draw-tool-shapes'));
      await tester.pumpAndSettle();
      expect(byKey('edit-as-path'), findsOneWidget);
      final steps = notes().stepsBack;
      await tester.tap(byKey('edit-as-path'));
      await tester.pumpAndSettle();
      expect(item('new0')!['shape'], 'path');
      expect(item('new0')!['nodes'], hasLength(4));
      expect(notes().stepsBack, steps + 1);
      expect(draw.pathEditing.value, 'new0');
      expect(draw.pathTarget, isNull, reason: 'a path is no geometric shape');
      await finish(tester);
    });

    testWidgets('the panel sets colors, the custom color and the preview', (
      tester,
    ) async {
      await pump(tester);
      await toDraw(tester);
      await tester.tap(byKey('draw-tool-round'));
      await tester.pumpAndSettle();
      expect(byKey('draw-settings'), findsOneWidget);
      expect(byKey('draw-preview'), findsOneWidget);
      expect(byKey('draw-tip-angle'), findsNothing);
      for (final (name, _) in const DrawSettings().colors) {
        expect(byKey('ink-color-$name'), findsOneWidget);
      }
      await tester.tap(byKey('ink-color-colorBlue'));
      await tester.pumpAndSettle();
      expect(draw.tools.pen(InkTool.round).color, '#3D5AFEFF');
      await tester.tap(byKey('ink-color-custom'));
      await tester.pumpAndSettle();
      expect(byKey('custom-color'), findsOneWidget);
      final hue = tester.getRect(byKey('custom-hue'));
      await tester.tapAt(Offset(hue.left + hue.width * 0.4, hue.bottom - 14));
      await tester.pumpAndSettle();
      final custom = draw.tools.pen(InkTool.round).color;
      expect(custom, isNot('#3D5AFEFF'));
      expect(isInkColor(custom), isTrue);
      expect(const DrawSettings().colors.any((c) => c.$2 == custom), isFalse);
      // The flat pen shows its tip angle.
      await tester.tapAt(const Offset(5, 890));
      await tester.pumpAndSettle();
      await tester.tap(byKey('draw-tool-flat'));
      await tester.pump();
      await tester.tap(byKey('draw-tool-flat'));
      await tester.pumpAndSettle();
      expect(byKey('draw-tip-angle'), findsOneWidget);
      await finish(tester);
    });

    // Review images for the manager (H7). Not golden checks: they are
    // written only when ANNOTATIONS_REVIEW_DIR is set.
    final review = Platform.environment['ANNOTATIONS_REVIEW_DIR'];
    for (final brightness in Brightness.values) {
      final mode = brightness.name;
      Future<void> shot(WidgetTester tester, String name) async {
        await tester.pump();
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('$review/draw_${name}_$mode.png'),
        );
      }

      Future<void> close(WidgetTester tester) async {
        await tester.tapAt(const Offset(5, 635));
        await tester.pumpAndSettle();
      }

      Future<void> panel(WidgetTester tester, DrawTool tool) async {
        if (draw.tools.active != tool) {
          await tester.tap(byKey('draw-tool-${tool.name}'));
          await tester.pump();
        }
        await tester.tap(byKey('draw-tool-${tool.name}'));
        await tester.pumpAndSettle();
      }

      testWidgets('review images, $mode', skip: review == null, (tester) async {
        debugDisableShadows = false;
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        await pump(tester, brightness: brightness, size: const Size(1000, 640));
        await shot(tester, 'mode_type');
        await toDraw(tester);
        // Marks of every pen, then the shapes.
        draw.change(const InkStyleChange(width: 3));
        await drag(tester, line(60, 420, length: 160));
        draw.selectTool(DrawTool.flat);
        await drag(tester, line(260, 420, length: 160));
        draw.selectTool(DrawTool.brush);
        await drag(tester, line(460, 420, length: 160));
        draw.selectTool(DrawTool.highlighter);
        await drag(tester, line(40, 116, length: 300));
        draw.selectTool(DrawTool.round);
        await shot(tester, 'mode_draw');
        for (final tool in [
          DrawTool.round,
          DrawTool.flat,
          DrawTool.brush,
          DrawTool.highlighter,
        ]) {
          await panel(tester, tool);
          await shot(tester, 'settings_${tool.name}');
          await close(tester);
        }
        await panel(tester, DrawTool.round);
        draw.change(const InkStyleChange(color: '#7B1FA2FF'));
        await tester.pump();
        await tester.tap(byKey('ink-color-custom'));
        await tester.pumpAndSettle();
        await shot(tester, 'colors_custom');
        await close(tester);
        draw.selectTool(DrawTool.shapes);
        for (final (kind, x) in [
          (ShapeKind.rectangle, 680.0),
          (ShapeKind.circle, 800.0),
          (ShapeKind.triangle, 880.0),
        ]) {
          draw.selectShape(kind);
          await drag(tester, [Offset(x, 400), Offset(x + 90, 470)]);
        }
        await tester.pumpAndSettle();
        await shot(tester, 'shapes');
        await panel(tester, DrawTool.shapes);
        await shot(tester, 'shapes_settings');
        await close(tester);
        paper.select(ObjectSelection(['box']));
        await panel(tester, DrawTool.shapes);
        await shot(tester, 'shapes_selected');
        await close(tester);
        paper.select(ObjectSelection(['ink2']));
        await panel(tester, DrawTool.brush);
        await shot(tester, 'apply_pen_style');
        await close(tester);
        await panel(tester, DrawTool.eraser);
        await shot(tester, 'eraser');
        await tester.tap(byKey('eraser-dangerous-on'));
        await tester.pumpAndSettle();
        await shot(tester, 'eraser_dangerous');
        await close(tester);
        await shot(tester, 'eraser_dangerous_toolbar');
        draw.selectTool(DrawTool.round);
        await close(tester);
        paper.select(ObjectSelection(['ink1']));
        await tester.pump();
        await shot(tester, 'edit_points_entry');
        paper.select(ObjectSelection(['box']));
        draw.editAsPath();
        await tester.pump();
        points.selectNode(1);
        points.makeSmooth();
        await tester.pump();
        await shot(tester, 'edit_points');
        await close(tester);
        await finish(tester);
        debugDisableShadows = true;
        debugDefaultTargetPlatformOverride = null;
      });
    }

    testWidgets(
      'stylus WebKit all-zero pressure keeps fixed width and pointerCancel '
      'commits a sampled stroke',
      (tester) async {
        await pump(tester);
        await toDraw(tester);
        draw.selectTool(DrawTool.brush);
        await tester.pump();

        // Simulate iPadOS Safari Apple Pencil reporting pressure 0.0 for all samples.
        tester.binding.handlePointerEvent(
          PointerDownEvent(
            pointer: 91,
            kind: PointerDeviceKind.stylus,
            position: screenOf(80, 620),
            pressure: 0,
            pressureMin: 0,
            pressureMax: 1,
          ),
        );
        for (var i = 1; i <= 4; i++) {
          tester.binding.handlePointerEvent(
            PointerMoveEvent(
              pointer: 91,
              kind: PointerDeviceKind.stylus,
              position: screenOf(80 + i * 25, 620),
              pressure: 0,
              pressureMin: 0,
              pressureMax: 1,
              timeStamp: Duration(milliseconds: 8 * i),
            ),
          );
        }
        tester.binding.handlePointerEvent(
          PointerUpEvent(
            pointer: 91,
            kind: PointerDeviceKind.stylus,
            position: screenOf(180, 620),
            pressureMin: 0,
            pressureMax: 1,
          ),
        );
        await tester.pump();

        final stroke0 = item('new0')!;
        expect(
          cols(stroke0['samples']).pressure,
          isNull,
          reason:
              'all-zero WebKit stylus pressure must not squash width to 0.4x',
        );

        // Simulate Safari firing pointerCancel mid-stroke instead of pointerUp.
        tester.binding.handlePointerEvent(
          PointerDownEvent(
            pointer: 92,
            kind: PointerDeviceKind.stylus,
            position: screenOf(80, 680),
            pressure: 0.4,
            pressureMin: 0,
            pressureMax: 1,
          ),
        );
        tester.binding.handlePointerEvent(
          PointerMoveEvent(
            pointer: 92,
            kind: PointerDeviceKind.stylus,
            position: screenOf(140, 685),
            pressure: 0.5,
            pressureMin: 0,
            pressureMax: 1,
            timeStamp: const Duration(milliseconds: 8),
          ),
        );
        tester.binding.handlePointerEvent(
          PointerMoveEvent(
            pointer: 92,
            kind: PointerDeviceKind.stylus,
            position: screenOf(200, 690),
            pressure: 0.6,
            pressureMin: 0,
            pressureMax: 1,
            timeStamp: const Duration(milliseconds: 16),
          ),
        );
        tester.binding.handlePointerEvent(
          PointerCancelEvent(
            pointer: 92,
            kind: PointerDeviceKind.stylus,
            position: screenOf(200, 690),
          ),
        );
        await tester.pump();

        expect(item('new1'), isNotNull);
        await finish(tester);
      },
    );

    testWidgets(
      'finger drawing blocks navigation immediately and two fingers cancel '
      'the stroke to navigate',
      (tester) async {
        await pump(tester);
        await toDraw(tester);
        await preferences.setFingerDrawing(true);
        await tester.pump();

        // Single finger starts drawing and blocks navigation on pointerDown.
        final f1 = await tester.createGesture(
          kind: PointerDeviceKind.touch,
          pointer: 101,
        );
        await f1.down(screenOf(120, 620));
        expect(draw.isDrawing, isTrue);
        expect(paper.navigationBlocked, isTrue);

        // Second finger cancels the finger stroke and unblocks navigation.
        final f2 = await tester.createGesture(
          kind: PointerDeviceKind.touch,
          pointer: 102,
        );
        await f2.down(screenOf(320, 620));
        await tester.pump();
        expect(draw.isDrawing, isFalse);
        expect(paper.navigationBlocked, isFalse);

        final scrollBefore = paper.view.value!.scroll;
        await f1.moveTo(screenOf(120, 500));
        await f2.moveTo(screenOf(320, 500));
        await tester.pump();
        await f1.up();
        await f2.up();
        await tester.pump();
        expect(items(), hasLength(5), reason: 'cancelled finger stroke is not saved');
        expect(paper.view.value!.scroll.dy, greaterThan(scrollBefore.dy));
        await finish(tester);
      },
    );
  });
}
