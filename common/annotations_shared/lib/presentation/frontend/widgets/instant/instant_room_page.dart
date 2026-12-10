/// The Instant room at /v1/instant/{code} (annotations#44): the shared paper
/// editor, the room code with Copy link, the remaining time with a warning
/// near the expiry, the sharing state (Connecting, Sharing, Shared,
/// Connection lost with Try again), refused text to review or copy, and at
/// the expiry the S02 picture with "This room has expired". There is no Undo
/// or Redo: the Instant editor has no history.
library;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/tracking.dart';
import '../../../../core/tracking_manifest.dart';
import '../../../../dal/local/read_path.dart';
import '../../../../domain/services/instant_room_service.dart';
import '../../../../domain/services/instant_session_api.dart';
import '../../../../domain/services/note_autosave.dart';
import '../../components/controls.dart';
import '../../components/icons.dart';
import '../../components/landing_image.dart';
import '../../components/qr_share.dart';
import '../../components/save_state.dart';
import '../../components/scope.dart';
import '../../components/shell.dart';
import '../../components/theme.dart';
import '../../components/tokens.dart';
import '../../handlers/instant_room_handler.dart';
import '../../handlers/text_handler.dart';
import '../paper/paper_screen.dart';
import 'visitor_history.dart';

class InstantRoomPage extends StatefulWidget {
  final String code;
  const InstantRoomPage({super.key, required this.code});

  /// The link that opens the room [code]: Copy link uses it, and the QR
  /// share control of annotations#65 takes the same link.
  static Uri joinUri(String code) =>
      publicAppUri(pathSegments: ['v1', 'instant', code]);

  /// Mobile browsers and phones use compact full-screen options instead of
  /// cramped inline toolbars while keeping drawing and attachments enabled.
  static bool typedOnly(BuildContext context) => false;

  @override
  State<InstantRoomPage> createState() => _InstantRoomPageState();
}

class _InstantRoomPageState extends State<InstantRoomPage> {
  InstantRoomHandler? handler;
  InstantSessionApi? _sessionApi;

  /// The text flow of the editor, owned here so the room can close an open
  /// block that a shared change replaced.
  TextHandler? _text;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (handler == null) {
      handler = InstantRoomHandler(
        _sessionApi = InstantSessionApi(
          AppScope.of(context).service.api,
          AppScope.of(context).installed,
        ),
        widget.code,
        readPath: readPath,
      );
      handler!.open();
    }
  }

  /// Opens a new room under this code after the expiry. The text flow
  /// belongs to the old paper, so it goes with it.
  void _replace() {
    handler?.text = null;
    _text?.dispose();
    _text = null;
    handler?.open(replace: true);
  }

  @override
  void dispose() {
    handler?.text = null;
    _text?.dispose();
    handler?.dispose();
    _sessionApi?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: handler!,
    builder: (context, _) => _body(context, handler!),
  );

  Widget _body(BuildContext context, InstantRoomHandler h) {
    if (h.opening) {
      return const Center(child: CircularProgressIndicator());
    }
    if (h.expired) return RoomExpiredView(onOpen: _replace);
    if (h.error is InvalidRoomCode) return const RoomCodeRuleView();
    final paper = h.paper;
    if (paper == null) {
      return LoadError(
        reference: ClientErrors.referenceOf(h.error),
        retry: h.open,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RoomHeader(code: widget.code, handler: h),
        if (h.conflicts.isNotEmpty) RoomConflicts(handler: h),
        Expanded(
          child: PaperScreen(
            handler: paper,
            text: _text ??= h.text = TextHandler(
              paper: paper,
              preferences: AppScope.of(context).preferences,
            ),
            typedOnly: InstantRoomPage.typedOnly(context),
            compactMobileOptions: true,
            mobileRoomOptions: _MobileRoomOptionsCard(
              code: widget.code,
              handler: h,
            ),
            readOnly: h.sharing == InstantSharingState.connectionLost,
            status: RoomStatus(
              state: h.sharing,
              saveState: h.share!.state,
              onRetry: h.retry,
            ),
          ),
        ),
      ],
    );
  }
}

/// The room code, Copy link and the remaining time. Near the expiry the
/// time shows as a warning with "This room expires soon" (C1.1).
class RoomHeader extends StatelessWidget {
  final String code;
  final InstantRoomHandler handler;
  const RoomHeader({super.key, required this.code, required this.handler});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final left = handler.remaining.inSeconds;
    final time = '${left ~/ 60}:${(left % 60).toString().padLeft(2, '0')}';
    final soon = handler.nearExpiry;
    final phone = MediaQuery.sizeOf(context).width < 600;
    final qr = QrShareControl(
      key: const Key('room-qr'),
      url: InstantRoomPage.joinUri(code),
      caption: context.tr('qrInstantCaption'),
      labelKey: 'qrRoom',
    );
    return Container(
      key: const Key('room-header'),
      padding: EdgeInsets.fromLTRB(phone ? 10 : 16, 8, phone ? 10 : 16, 8),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 16,
        runSpacing: 8,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppIconButton(
                key: const Key('room-back'),
                icon: AppIcons.chevronLeft,
                label: context.tr('openRoom'),
                onPressed: () => context.go('/v1/instant'),
              ),
              const SizedBox(width: 4),
              AppIcon(AppIcons.peopleGroup, color: c.icon),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  code,
                  key: const Key('room-code'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              const SizedBox(width: 12),
              track(
                'instant.room.copy',
                AppButton(
                  key: const Key('room-copy'),
                  label: context.tr('copy'),
                  icon: AppIcons.copy,
                  onPressed: () async {
                    await Clipboard.setData(
                      ClipboardData(
                        text: InstantRoomPage.joinUri(code).toString(),
                      ),
                    );
                    if (context.mounted) {
                      showAppToast(context, context.tr('copied'));
                    }
                  },
                ),
              ),
              if (!phone) qr,
            ],
          ),
          VisitorHistoryButton(
            key: ValueKey('visitor-$code-${handler.room?.expiresAt}'),
            code: code,
          ),
          if (phone) qr,
          Semantics(
            liveRegion: soon,
            child: Row(
              key: Key(soon ? 'room-time-warning' : 'room-time'),
              mainAxisSize: MainAxisSize.min,
              children: [
                if (soon)
                  // A warning is a mark with a dark icon, as the save state.
                  Container(
                    width: 24,
                    height: 24,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: c.warning,
                      borderRadius: BorderRadius.circular(appRadius),
                    ),
                    child: AppIcon(
                      AppIcons.clock,
                      size: 16,
                      color: c.onWarning,
                    ),
                  )
                else
                  AppIcon(AppIcons.clock, size: 18, color: c.iconSecondary),
                const SizedBox(width: 8),
                Text(time, style: Theme.of(context).textTheme.labelLarge),
                if (soon) ...[
                  const SizedBox(width: 8),
                  Text(context.tr('roomExpiresSoon')),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Connecting, Sharing, Shared, or Connection lost with Try again (C1.4).
class RoomStatus extends StatelessWidget {
  final InstantSharingState state;
  final ValueListenable<SaveState> saveState;
  final VoidCallback onRetry;
  const RoomStatus({
    super.key,
    required this.state,
    required this.saveState,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    if (state != InstantSharingState.connectionLost) {
      return ValueListenableBuilder<SaveState>(
        valueListenable: saveState,
        builder: (context, value, _) => value == SaveState.failed
            ? SaveStateView(state: value, onRetry: onRetry)
            : _roomState(context),
      );
    }
    return _roomState(context);
  }

  Widget _roomState(BuildContext context) {
    final c = context.colors;
    final lost = state == InstantSharingState.connectionLost;
    final (icon, label) = switch (state) {
      InstantSharingState.connecting => (AppIcons.clock, 'roomConnecting'),
      InstantSharingState.sharing => (AppIcons.clock, 'roomSharing'),
      InstantSharingState.shared => (AppIcons.checkmarkCircle, 'roomShared'),
      InstantSharingState.connectionLost => (
        AppIcons.alertDiamond,
        'roomConnectionLost',
      ),
      InstantSharingState.expired => (AppIcons.clock, 'roomHasExpired'),
    };
    return Semantics(
      liveRegion: true,
      container: true,
      child: Row(
        key: Key('room-state-${state.name}'),
        mainAxisSize: MainAxisSize.min,
        children: [
          if (lost)
            Container(
              width: 24,
              height: 24,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: c.danger,
                borderRadius: BorderRadius.circular(appRadius),
              ),
              child: AppIcon(icon, size: 16, color: c.onDanger),
            )
          else
            AppIcon(icon, size: 18, color: c.iconSecondary),
          const SizedBox(width: 8),
          Text(
            context.tr(label),
            style: Theme.of(context).textTheme.labelMedium!.copyWith(
              color: lost ? c.text : c.textSecondary,
            ),
          ),
          if (lost) ...[
            const SizedBox(width: 8),
            AppButton(
              key: const Key('room-retry'),
              label: context.tr('retry'),
              onPressed: onRetry,
            ),
          ],
        ],
      ),
    );
  }
}

/// Text that the server refused because someone changed the same block
/// first (C1.5): kept here to read or copy until it is closed.
class RoomConflicts extends StatelessWidget {
  final InstantRoomHandler handler;
  const RoomConflicts({super.key, required this.handler});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      key: const Key('room-conflicts'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.subtle,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(context.tr('roomRefused'))),
              AppButton(
                key: const Key('room-conflicts-close'),
                label: context.tr('close'),
                onPressed: handler.dismissConflicts,
              ),
            ],
          ),
          for (final (i, conflict) in handler.conflicts.indexed)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      conflict.text ?? '',
                      key: Key('room-conflict-$i'),
                    ),
                  ),
                  AppButton(
                    label: context.tr('copyText'),
                    onPressed: () => Clipboard.setData(
                      ClipboardData(text: conflict.text ?? ''),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// The expired room (C1.7): the S02 picture and "This room has expired".
/// The content is gone from the editor; nothing extends or saves the room.
class _MobileRoomOptionsCard extends StatelessWidget {
  const _MobileRoomOptionsCard({required this.code, required this.handler});

  final String code;
  final InstantRoomHandler handler;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(appPanelRadius),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${context.tr('instant')} · $code',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 10),
          RoomStatus(
            state: handler.sharing,
            saveState: handler.share!.state,
            onRetry: handler.retry,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              AppButton(
                label: context.tr('copy'),
                icon: AppIcons.copy,
                onPressed: () async {
                  await Clipboard.setData(
                    ClipboardData(
                      text: InstantRoomPage.joinUri(code).toString(),
                    ),
                  );
                  if (context.mounted) {
                    showAppToast(context, context.tr('copied'));
                  }
                },
              ),
              QrShareControl(
                url: InstantRoomPage.joinUri(code),
                caption: context.tr('qrInstantCaption'),
                labelKey: 'qrRoom',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class RoomExpiredView extends StatelessWidget {
  /// Opens a new room under the same code (annotations#84).
  final VoidCallback onOpen;
  const RoomExpiredView({super.key, required this.onOpen});

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const StatePicture('S02'),
          const SizedBox(height: 12),
          Text(
            context.tr('roomHasExpired'),
            key: const Key('room-expired'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 18),
          track(
            'instant.room.reopen',
            AppButton(
              key: const Key('room-reopen'),
              label: context.tr('openRoom'),
              onPressed: onOpen,
            ),
          ),
        ],
      ),
    ),
  );
}

/// A room link whose code breaks the server rule: the rule, and the way
/// back to the room page (annotations#84).
class RoomCodeRuleView extends StatelessWidget {
  const RoomCodeRuleView({super.key});

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            context.tr('roomCodeRule'),
            key: const Key('room-code-rule'),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 18),
          AppButton(
            label: context.tr('openRoom'),
            onPressed: () => context.go('/v1/instant'),
          ),
        ],
      ),
    ),
  );
}
