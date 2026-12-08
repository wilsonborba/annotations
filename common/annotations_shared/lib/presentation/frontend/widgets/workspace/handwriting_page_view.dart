import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../domain/models/note_document.dart';
import '../../../../domain/services/editor_files.dart';
import '../../../../domain/services/editor_rules.dart';
import '../../../../domain/services/note_autosave.dart';
import '../../../../domain/services/read_only_store.dart';
import '../../components/icons.dart';
import '../../components/scope.dart';
import '../../components/tokens.dart';
import '../../handlers/paper_handler.dart';
import '../paper/paper_canvas.dart';

/// One handwriting part of an Original page: nearby handwriting units that
/// read as one word, line or paragraph (annotations#73). Only units with a
/// stroke count. A shape alone is decoration and is never read as words
/// (Hippo D5).
final class HandwritingPart {
  const HandwritingPart({
    required this.number,
    required this.unitIds,
    required this.unitRects,
    required this.rect,
  });

  /// The reading order, from 1. The owner sees this number, never an id.
  final int number;

  /// The top-level units of the part, in document order.
  final List<String> unitIds;

  /// The rectangle of each unit, in page units.
  final Map<String, Rect> unitRects;

  /// The outside rectangle of the part, in page units.
  final Rect rect;

  /// The stable key of the part: its first unit.
  String get id => unitIds.first;

  /// The outside rectangle of the units of [ids] in this part, or null.
  Rect? boundsOf(Iterable<String> ids) {
    Rect? out;
    for (final id in ids) {
      final r = unitRects[id];
      if (r != null) out = out == null ? r : out.expandToInclude(r);
    }
    return out;
  }
}

/// Units nearer than these gaps join one part, in page units: a word gap
/// sideways, and an accent, a dot or a crossbar above a letter.
const handwritingJoinX = 24.0;
const handwritingJoinY = 8.0;

/// The handwriting parts of [document] in reading order: top to bottom by
/// line, then left to right.
List<HandwritingPart> handwritingParts(NoteDocument document) {
  final layout = DocumentLayout.of(document);
  if (layout == null) return const [];
  final ids = <String>[];
  final rects = <Rect>[];
  for (final id in layout.units) {
    if (!layout.isDrawing(id)) continue;
    if (!layout.withDescendants(id).any((d) => layout.kindOf(d) == 'stroke')) {
      continue;
    }
    final r = layout.rectOf(id);
    if (r == null) continue;
    ids.add(id);
    rects.add(
      Rect.fromLTRB(
        r.left.toDouble(),
        r.top.toDouble(),
        r.right.toDouble(),
        r.bottom.toDouble(),
      ),
    );
  }

  final parent = List<int>.generate(ids.length, (i) => i);
  int root(int i) {
    while (parent[i] != i) {
      parent[i] = parent[parent[i]];
      i = parent[i];
    }
    return i;
  }

  // A sweep from left to right: only units that start before the end of a
  // unit plus the join gap can be near it.
  final byLeft = List<int>.generate(ids.length, (i) => i)
    ..sort((a, b) => rects[a].left.compareTo(rects[b].left));
  for (var n = 0; n < byLeft.length; n++) {
    final a = rects[byLeft[n]];
    for (var m = n + 1; m < byLeft.length; m++) {
      final b = rects[byLeft[m]];
      if (b.left > a.right + handwritingJoinX) break;
      if (b.top <= a.bottom + handwritingJoinY &&
          a.top <= b.bottom + handwritingJoinY) {
        final ra = root(byLeft[n]), rb = root(byLeft[m]);
        if (ra != rb) parent[math.max(ra, rb)] = math.min(ra, rb);
      }
    }
  }

  final groups = <int, List<int>>{};
  for (var i = 0; i < ids.length; i++) {
    groups.putIfAbsent(root(i), () => []).add(i);
  }
  final clusters = [
    for (final members in groups.values)
      (
        members: members,
        rect: members
            .skip(1)
            .fold(
              rects[members.first],
              (Rect r, i) => r.expandToInclude(rects[i]),
            ),
      ),
  ]..sort((a, b) => a.rect.top.compareTo(b.rect.top));

  // Reading order: a part whose middle is inside the band of the first part
  // of a line is on that line.
  final ordered = <({List<int> members, Rect rect})>[];
  var line = <({List<int> members, Rect rect})>[];
  Rect? band;
  void endLine() {
    line.sort((a, b) => a.rect.left.compareTo(b.rect.left));
    ordered.addAll(line);
    line = [];
  }

  for (final c in clusters) {
    if (band != null &&
        c.rect.center.dy >= band.top &&
        c.rect.center.dy <= band.bottom) {
      line.add(c);
      continue;
    }
    endLine();
    band = c.rect;
    line.add(c);
  }
  endLine();

  return [
    for (var n = 0; n < ordered.length; n++)
      HandwritingPart(
        number: n + 1,
        unitIds: [for (final i in ordered[n].members) ids[i]],
        unitRects: {for (final i in ordered[n].members) ids[i]: rects[i]},
        rect: ordered[n].rect,
      ),
  ];
}

/// How much of a part is selected.
enum HandwritingPartState { none, some, all }

/// A read-only view of an Original page for the handwriting conversion
/// (annotations#73). The page keeps its layout and the handwriting parts are
/// marked on it. With [onToggle], a tap on a part selects or clears it.
/// Nothing on the page can be edited and no editor tool is shown.
class HandwritingPageView extends StatefulWidget {
  const HandwritingPageView({
    super.key,
    required this.noteId,
    required this.document,
    required this.files,
    required this.parts,
    required this.selected,
    this.onToggle,
    this.focus = const {},
    this.marksAll = true,
  });

  final String noteId;
  final NoteDocument document;

  /// The files of the note, read only (image blocks on the page).
  final EditorFiles files;
  final List<HandwritingPart> parts;

  /// The selected unit ids.
  final Set<String> selected;
  final ValueChanged<HandwritingPart>? onToggle;

  /// The units of the current passage in the review step. The view scrolls
  /// to them and marks them as the current source.
  final Set<String> focus;

  /// False: only parts with a selected unit are marked (check and review).
  final bool marksAll;

  @override
  State<HandwritingPageView> createState() => _HandwritingPageViewState();
}

class _HandwritingPageViewState extends State<HandwritingPageView> {
  late final PaperHandler _paper =
      PaperHandler(
          noteId: widget.noteId,
          document: widget.document,
          autosave: NoteAutosave(ReadOnlyNoteStore(local: widget.files)),
        )
        ..editingEnabled = false
        ..hover.addListener(_noHover)
        ..view.addListener(_firstView);

  bool _revealed = false;

  // The editor hover frame marks every object; this view marks only the
  // handwriting parts, with its own marks.
  void _noHover() {
    if (_paper.hover.value != null) _paper.hover.value = null;
  }

  void _firstView() {
    if (_revealed || _paper.view.value == null) return;
    _revealed = true;
    _paper.view.removeListener(_firstView);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _reveal(widget.focus.isEmpty ? widget.selected : widget.focus);
    });
  }

  void _reveal(Set<String> units) {
    Rect? target;
    for (final part in widget.parts) {
      final r = part.boundsOf(part.unitIds.where(units.contains));
      if (r != null) target = target == null ? r : target.expandToInclude(r);
    }
    if (target != null) _paper.revealRect(target);
  }

  @override
  void didUpdateWidget(HandwritingPageView old) {
    super.didUpdateWidget(old);
    if (widget.focus.isNotEmpty && !_sameSet(old.focus, widget.focus)) {
      _reveal(widget.focus);
    }
  }

  static bool _sameSet(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);

  @override
  void dispose() {
    _paper.view.removeListener(_firstView);
    _paper.hover.removeListener(_noHover);
    _paper.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PaperCanvas(
    key: const Key('handwriting-page'),
    handler: _paper,
    foreground: (context, view) => Stack(
      children: [
        for (final part in widget.parts) ..._marks(context, view, part),
      ],
    ),
  );

  List<Widget> _marks(BuildContext context, PaperView view, HandwritingPart p) {
    final chosen = [
      for (final id in p.unitIds)
        if (widget.selected.contains(id)) id,
    ];
    if (!widget.marksAll && chosen.isEmpty) return const [];
    final state = chosen.isEmpty
        ? HandwritingPartState.none
        : chosen.length == p.unitIds.length
        ? HandwritingPartState.all
        : HandwritingPartState.some;
    final current = widget.focus.isEmpty
        ? state != HandwritingPartState.none
        : p.unitIds.any(widget.focus.contains);
    final outer = _target(
      view.rectToScreen(widget.marksAll ? p.rect : p.boundsOf(chosen)!),
    );
    final inner = widget.marksAll && state == HandwritingPartState.some
        ? view.rectToScreen(p.boundsOf(chosen)!).inflate(3)
        : null;
    return [
      Positioned.fromRect(
        rect: outer,
        child: HandwritingPartMark(
          key: Key('transcription-source-${p.id}'),
          part: p,
          state: state,
          current: current,
          inner: inner?.shift(-outer.topLeft),
          onTap: widget.onToggle == null ? null : () => widget.onToggle!(p),
        ),
      ),
    ];
  }

  // Each mark is at least 32 pixels each way, so a dot is still a target.
  static Rect _target(Rect r) {
    final grown = r.inflate(6);
    const least = 32.0;
    return Rect.fromCenter(
      center: grown.center,
      width: math.max(grown.width, least),
      height: math.max(grown.height, least),
    );
  }
}

/// The mark of one handwriting part: its frame, its number and, in the select
/// step, the tap that selects or clears it.
class HandwritingPartMark extends StatefulWidget {
  const HandwritingPartMark({
    super.key,
    required this.part,
    required this.state,
    required this.current,
    this.inner,
    this.onTap,
  });

  final HandwritingPart part;
  final HandwritingPartState state;

  /// Selected, or the source of the current passage: the strong mark.
  final bool current;

  /// The frame of the selected units when only some are selected, relative
  /// to this mark.
  final Rect? inner;
  final VoidCallback? onTap;

  @override
  State<HandwritingPartMark> createState() => _HandwritingPartMarkState();
}

class _HandwritingPartMarkState extends State<HandwritingPartMark> {
  bool _hovered = false;
  bool _focused = false;

  HandwritingPart get part => widget.part;
  HandwritingPartState get state => widget.state;
  bool get current => widget.current;
  Rect? get inner => widget.inner;
  VoidCallback? get onTap => widget.onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = context
        .tr('transcriptionPart')
        .replaceAll('{n}', '${part.number}');
    final status = context.tr(switch (state) {
      HandwritingPartState.all => 'transcriptionPartSelected',
      HandwritingPartState.some => 'transcriptionPartPartly',
      HandwritingPartState.none => 'transcriptionPartNotSelected',
    });
    // With only some units selected, the inner frame is the strong mark.
    // Hover and keyboard focus thicken the frame: a highlight fill would be
    // solid (H7) and hide the writing.
    final strong = current && inner == null;
    final frame = Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: strong || _focused ? c.selectionOutline : c.control,
          width: (strong ? 2 : 1) + (_hovered || _focused ? 1 : 0),
        ),
      ),
    );
    final badge = Container(
      key: Key('transcription-part-number-${part.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: current ? c.selection : c.surface,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: current ? c.selectionOutline : c.control),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (state == HandwritingPartState.all) ...[
            AppIcon(
              AppIcons.checkmarkCircle,
              size: 12,
              color: current ? c.onSelection : c.icon,
            ),
            const SizedBox(width: 4),
          ],
          Text(
            '${part.number}',
            style: TextStyle(
              fontSize: 12,
              height: 1.2,
              fontWeight: FontWeight.w600,
              color: current ? c.onSelection : c.text,
            ),
          ),
        ],
      ),
    );
    final mark = Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(child: frame),
        if (inner != null)
          Positioned.fromRect(
            rect: inner!,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: c.selectionOutline, width: 2),
              ),
            ),
          ),
        // The number sits left of the part, in the margin, so it never
        // covers the writing or the number of the line above.
        Positioned(
          left: -4,
          top: 0,
          bottom: 0,
          child: FractionalTranslation(
            translation: const Offset(-1, 0),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [badge],
            ),
          ),
        ),
      ],
    );
    return Semantics(
      container: true,
      button: onTap != null,
      selected: state == HandwritingPartState.all,
      label: '$label, $status',
      excludeSemantics: true,
      child: onTap == null
          ? IgnorePointer(child: mark)
          : MouseRegion(
              cursor: SystemMouseCursors.click,
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  borderRadius: BorderRadius.circular(6),
                  hoverColor: Colors.transparent,
                  highlightColor: Colors.transparent,
                  splashColor: Colors.transparent,
                  focusColor: Colors.transparent,
                  onHover: (value) => setState(() => _hovered = value),
                  onFocusChange: (value) => setState(() => _focused = value),
                  onTap: onTap,
                  child: mark,
                ),
              ),
            ),
    );
  }
}
