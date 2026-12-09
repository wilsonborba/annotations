import 'package:annotations_shared/core/tracking_manifest.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../components/controls.dart';
import '../../components/icons.dart';
import '../../components/scope.dart';
import '../../components/shell.dart';
import '../../components/tokens.dart';
import '../../../../domain/services/instant_room_service.dart';

/// Opens or creates an Instant room by its code (annotations#44). The room
/// itself, with the shared editor, is [InstantRoomPage] at
/// /v1/instant/{code}.
class InstantPage extends StatefulWidget {
  final bool backToWorkspace;
  const InstantPage({super.key, this.backToWorkspace = false});
  @override
  State<InstantPage> createState() => _InstantPageState();
}

class _InstantPageState extends State<InstantPage> {
  final code = TextEditingController();

  /// True after a submit with a code that breaks the server rule.
  bool invalid = false;

  @override
  void dispose() {
    code.dispose();
    super.dispose();
  }

  /// Takes a code or a pasted room link. A code that the server would
  /// refuse shows the rule instead of a failed room (annotations#84).
  void openCode(String value) {
    trackSubmit(context, 'instant.room.open');
    final room = InstantRoomService.codeOf(value);
    if (room.isEmpty) return;
    if (!InstantRoomService.isValidCode(room)) {
      setState(() => invalid = true);
      return;
    }
    context.go('/v1/instant/${Uri.encodeComponent(room)}');
  }

  @override
  Widget build(BuildContext context) => ContentWidth(
    width: 980,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'ANNOTATIONS',
          style: TextStyle(
            fontSize: 11,
            letterSpacing: 1.7,
            fontWeight: FontWeight.w700,
            color: context.colors.textSecondary,
          ),
        ),
        const SizedBox(height: 20),
        Text(
          context.tr('roomTitle'),
          style: Theme.of(context).textTheme.headlineLarge,
        ),
        const SizedBox(height: 18),
        Text(
          context.tr('roomLead'),
          style: Theme.of(context).textTheme.bodyLarge,
        ),
        const SizedBox(height: 35),
        track(
          'instant.room.code',
          TextField(
            controller: code,
            decoration: InputDecoration(
              labelText: context.tr('roomCode'),
              errorText: invalid ? context.tr('roomCodeRule') : null,
            ),
            onChanged: (_) {
              if (invalid) setState(() => invalid = false);
            },
            onSubmitted: openCode,
          ),
          controller: code,
          sensitive: true,
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            track(
              'instant.room.open',
              AppButton.primary(
                label: context.tr('openRoom'),
                onPressed: () => openCode(code.text),
              ),
            ),
            if (widget.backToWorkspace)
              AppButton.subtle(
                key: const Key('instant-back-notes'),
                label: context.tr('backToNotes'),
                icon: AppIcons.chevronLeft,
                onPressed: () => context.go('/v1/write'),
              ),
          ],
        ),
        const SizedBox(height: 20),
        Text(context.tr('roomNote')),
      ],
    ),
  );
}
