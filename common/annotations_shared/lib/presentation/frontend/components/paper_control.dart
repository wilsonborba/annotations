import 'dart:async';

import 'package:flutter/widgets.dart';

/// A control on the page, such as the Open button of a card or a button of
/// the menu near the selection (annotations#88). A press on it belongs to
/// the control: the page does not select, move, draw or box-select with it.
///
/// The page gets every pointer event of its area through one listener, and
/// the deepest listener hears an event first, so the control marks the
/// press before the page reads it.
class PaperControl extends StatelessWidget {
  const PaperControl({super.key, required this.child});

  final Widget child;

  static final _claimed = <int>{};

  /// True when the press [pointer] started on a control.
  static bool claimed(int pointer) => _claimed.contains(pointer);

  /// The page reads the claim of the last event after the control, so the
  /// claim ends when every listener has heard that event.
  static void _release(int pointer) =>
      scheduleMicrotask(() => _claimed.remove(pointer));

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (e) => _claimed.add(e.pointer),
    onPointerUp: (e) => _release(e.pointer),
    onPointerCancel: (e) => _release(e.pointer),
    child: child,
  );
}
