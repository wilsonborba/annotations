import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../domain/models/local_note.dart';
import '../../../domain/services/note_autosave.dart';
import '../../../domain/services/note_sync_service.dart';
import 'controls.dart';
import 'icons.dart';
import 'scope.dart';
import 'theme.dart';
import 'tokens.dart';

/// Immutable snapshot driving [EditorSyncStatusPill] and its menu panel.
@immutable
class SyncStatusSnapshot {
  const SyncStatusSnapshot({
    required this.noteSyncState,
    required this.isWebCloud,
    required this.hasWebConflict,
    required this.syncing,
    required this.canSync,
    required this.autoSyncAvailable,
    required this.autoSyncEnabled,
    required this.cloudRevision,
    required this.conflictPolicy,
    required this.canDeleteEverywhere,
  });

  final LocalSyncState? noteSyncState;
  final bool isWebCloud;
  final bool hasWebConflict;
  final bool syncing;
  final bool canSync;
  final bool autoSyncAvailable;
  final bool autoSyncEnabled;
  final int? cloudRevision;
  final SyncConflictPolicy conflictPolicy;
  final bool canDeleteEverywhere;

  @override
  bool operator ==(Object other) =>
      other is SyncStatusSnapshot &&
      other.noteSyncState == noteSyncState &&
      other.isWebCloud == isWebCloud &&
      other.hasWebConflict == hasWebConflict &&
      other.syncing == syncing &&
      other.canSync == canSync &&
      other.autoSyncAvailable == autoSyncAvailable &&
      other.autoSyncEnabled == autoSyncEnabled &&
      other.cloudRevision == cloudRevision &&
      other.conflictPolicy == conflictPolicy &&
      other.canDeleteEverywhere == canDeleteEverywhere;

  @override
  int get hashCode => Object.hash(
    noteSyncState,
    isWebCloud,
    hasWebConflict,
    syncing,
    canSync,
    autoSyncAvailable,
    autoSyncEnabled,
    cloudRevision,
    conflictPolicy,
    canDeleteEverywhere,
  );
}

/// Interactive corner save & cloud sync status pill for Draw and Typed editors.
class EditorSyncStatusPill extends StatefulWidget {
  const EditorSyncStatusPill({
    super.key,
    required this.saveState,
    required this.onRetrySave,
    required this.snapshot,
    this.onSyncNow,
    this.onAutoSyncChanged,
    required this.onConflictPolicyChanged,
    this.onDeleteEverywhere,
  });

  final ValueListenable<SaveState> saveState;
  final VoidCallback onRetrySave;
  final SyncStatusSnapshot snapshot;
  final VoidCallback? onSyncNow;
  final ValueChanged<bool>? onAutoSyncChanged;
  final ValueChanged<SyncConflictPolicy> onConflictPolicyChanged;
  final VoidCallback? onDeleteEverywhere;

  @override
  State<EditorSyncStatusPill> createState() => _EditorSyncStatusPillState();
}

class _EditorSyncStatusPillState extends State<EditorSyncStatusPill> {
  final MenuController _menuController = MenuController();
  late final ValueNotifier<SyncStatusSnapshot> _snapshotNotifier =
      ValueNotifier<SyncStatusSnapshot>(widget.snapshot);

  @override
  void didUpdateWidget(covariant EditorSyncStatusPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.snapshot != _snapshotNotifier.value) {
      _snapshotNotifier.value = widget.snapshot;
    }
  }

  @override
  void dispose() {
    _snapshotNotifier.dispose();
    super.dispose();
  }

  void _openMenu() {
    if (MediaQuery.sizeOf(context).width < 640) {
      if (_menuController.isOpen) _menuController.close();
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: context.colors.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(appPanelRadius),
          ),
        ),
        builder: (sheetContext) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: ValueListenableBuilder<SyncStatusSnapshot>(
              valueListenable: _snapshotNotifier,
              builder: (_, snap, _) => SyncStatusPanel(
                snapshot: snap,
                saveState: widget.saveState,
                onSyncNow: () {
                  Navigator.of(sheetContext).pop();
                  widget.onSyncNow?.call();
                },
                onAutoSyncChanged: widget.onAutoSyncChanged,
                onConflictPolicyChanged: widget.onConflictPolicyChanged,
                onDeleteEverywhere: widget.onDeleteEverywhere == null
                    ? null
                    : () {
                        Navigator.of(sheetContext).pop();
                        widget.onDeleteEverywhere?.call();
                      },
              ),
            ),
          ),
        ),
      );
      return;
    }
    if (_menuController.isOpen) {
      _menuController.close();
    } else {
      _menuController.open();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return ValueListenableBuilder<SaveState>(
      valueListenable: widget.saveState,
      builder: (context, state, _) {
        final failed = state == SaveState.failed;
        final snap = widget.snapshot;
        final (icon, label) = switch (state) {
          SaveState.saving => (AppIcons.clock, context.tr('saveSaving')),
          SaveState.saved =>
            snap.hasWebConflict
                ? (AppIcons.alertTriangle, context.tr('cloudConflictTitle'))
                : snap.syncing
                ? (AppIcons.cloud, context.tr('syncMenuSyncing'))
                : (AppIcons.checkmarkCircle, context.tr('saveSaved')),
          SaveState.failed => (AppIcons.alertDiamond, context.tr('saveFailed')),
        };
        final subtleBg = snap.hasWebConflict
            ? (c.isDark ? const Color(0xFF2D1E08) : const Color(0xFFFFF4E5))
            : snap.autoSyncAvailable && snap.autoSyncEnabled && !failed
            ? (c.isDark ? const Color(0xFF17290D) : const Color(0xFFEBF9DE))
            : c.subtle;
        final subtleBorder = snap.hasWebConflict
            ? c.warning
            : snap.autoSyncAvailable && snap.autoSyncEnabled && !failed
            ? (c.isDark ? const Color(0xFF3A6C17) : const Color(0xFF9ED876))
            : c.border;

        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            MenuAnchor(
              controller: _menuController,
              alignmentOffset: const Offset(0, 6),
              menuChildren: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: SizedBox(
                    width: 316,
                    child: ValueListenableBuilder<SyncStatusSnapshot>(
                      valueListenable: _snapshotNotifier,
                      builder: (_, latest, _) => SyncStatusPanel(
                        snapshot: latest,
                        saveState: widget.saveState,
                        onSyncNow: () {
                          _menuController.close();
                          widget.onSyncNow?.call();
                        },
                        onAutoSyncChanged: widget.onAutoSyncChanged,
                        onConflictPolicyChanged: widget.onConflictPolicyChanged,
                        onDeleteEverywhere: widget.onDeleteEverywhere == null
                            ? null
                            : () {
                                _menuController.close();
                                widget.onDeleteEverywhere?.call();
                              },
                      ),
                    ),
                  ),
                ),
              ],
              builder: (context, _, _) => Material(
                color: subtleBg,
                borderRadius: BorderRadius.circular(appRadius),
                child: InkWell(
                  key: const Key('editor-sync-status-button'),
                  onTap: _openMenu,
                  borderRadius: BorderRadius.circular(appRadius),
                  child: Semantics(
                    button: true,
                    liveRegion: true,
                    container: true,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(appRadius),
                        border: Border.all(color: subtleBorder),
                      ),
                      child: Row(
                        key: Key('save-state-${state.name}'),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (failed)
                            Container(
                              width: 20,
                              height: 20,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: c.danger,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: AppIcon(icon, size: 14, color: c.onDanger),
                            )
                          else if (snap.syncing && !snap.hasWebConflict)
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: c.textSecondary,
                              ),
                            )
                          else if (snap.hasWebConflict)
                            AppIcon(icon, size: 16, color: c.warning)
                          else
                            AppIcon(
                              icon,
                              size: 16,
                              color:
                                  snap.autoSyncAvailable && snap.autoSyncEnabled
                                  ? (c.isDark
                                        ? const Color(0xFF8DFF3E)
                                        : const Color(0xFF1E5C00))
                                  : c.iconSecondary,
                            ),
                          const SizedBox(width: 6),
                          Text(
                            label,
                            style: text.labelMedium!.copyWith(
                              color: failed ? c.text : c.textSecondary,
                            ),
                          ),
                          if (!failed &&
                              snap.autoSyncAvailable &&
                              snap.autoSyncEnabled &&
                              !snap.syncing &&
                              !snap.hasWebConflict) ...[
                            const SizedBox(width: 6),
                            Text(
                              context.tr('autoSyncShort'),
                              style: text.labelSmall!.copyWith(
                                color: c.isDark
                                    ? const Color(0xFF8DFF3E)
                                    : const Color(0xFF1E5C00),
                              ),
                            ),
                          ],
                          const SizedBox(width: 4),
                          AppIcon(
                            AppIcons.chevronDown,
                            size: 14,
                            color: c.iconSecondary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (failed) ...[
              const SizedBox(width: 6),
              AppButton(
                key: const Key('save-retry'),
                label: context.tr('saveRetry'),
                onPressed: widget.onRetrySave,
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Interactive status menu shown inside the corner popover or mobile bottom sheet.
class SyncStatusPanel extends StatelessWidget {
  const SyncStatusPanel({
    super.key,
    required this.snapshot,
    required this.saveState,
    this.onSyncNow,
    this.onAutoSyncChanged,
    required this.onConflictPolicyChanged,
    this.onDeleteEverywhere,
  });

  final SyncStatusSnapshot snapshot;
  final ValueListenable<SaveState> saveState;
  final VoidCallback? onSyncNow;
  final ValueChanged<bool>? onAutoSyncChanged;
  final ValueChanged<SyncConflictPolicy> onConflictPolicyChanged;
  final VoidCallback? onDeleteEverywhere;

  String _syncSummary(BuildContext context) {
    if (snapshot.hasWebConflict) {
      return context.tr('cloudConflictTitle');
    }
    if (snapshot.syncing) {
      return context.tr('syncMenuSyncing');
    }
    if (snapshot.isWebCloud) {
      final rev = snapshot.cloudRevision;
      final revText = rev != null && rev > 0
          ? context.tr('syncMenuCloudRevision', {'revision': '$rev'})
          : context.tr('stateSynced');
      final modeText = snapshot.autoSyncEnabled
          ? context.tr('syncMenuAutoMode')
          : context.tr('syncMenuManualMode');
      return '$revText · $modeText';
    }
    final state = snapshot.noteSyncState;
    if (state == LocalSyncState.synced) {
      final rev = snapshot.cloudRevision;
      final revText = rev != null && rev > 0
          ? context.tr('syncMenuCloudRevision', {'revision': '$rev'})
          : context.tr('stateSynced');
      final modeText = snapshot.autoSyncEnabled
          ? context.tr('syncMenuAutoMode')
          : context.tr('syncMenuManualMode');
      return '$revText · $modeText';
    }
    if (state == LocalSyncState.changed) {
      final modeText = snapshot.autoSyncEnabled
          ? context.tr('syncMenuAutoMode')
          : context.tr('syncMenuManualMode');
      return '${context.tr('stateChanged')} · $modeText';
    }
    return context.tr('syncMenuLocalOnly');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final syncLabel = snapshot.canSync
        ? context.tr('syncNow')
        : context.tr('signInToSync');
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            AppIcon(AppIcons.cloud, size: 18, color: c.icon),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                context.tr('syncStatusTitle'),
                style: text.titleSmall,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ValueListenableBuilder<SaveState>(
          valueListenable: saveState,
          builder: (context, savedState, _) {
            final localLabel = switch (savedState) {
              SaveState.saving => context.tr('saveSaving'),
              SaveState.saved => context.tr('saveSaved'),
              SaveState.failed => context.tr('saveFailed'),
            };
            return Text(
              '$localLabel · ${_syncSummary(context)}',
              key: const Key('sync-menu-status'),
              style: text.bodySmall,
            );
          },
        ),
        const SizedBox(height: 12),
        AppButton.subtle(
          key: const Key('sync-menu-sync-now'),
          icon: AppIcons.cloud,
          label: snapshot.syncing ? context.tr('syncMenuSyncing') : syncLabel,
          onPressed: snapshot.syncing ? null : onSyncNow,
        ),
        const SizedBox(height: 10),
        Container(height: 1, color: c.border),
        const SizedBox(height: 6),
        SwitchListTile(
          key: const Key('sync-menu-auto-sync'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          value: snapshot.autoSyncAvailable && snapshot.autoSyncEnabled,
          onChanged: snapshot.autoSyncAvailable && onAutoSyncChanged != null
              ? onAutoSyncChanged
              : null,
          title: Text(
            context.tr('syncMenuAutoSyncAllDevices'),
            style: text.labelLarge,
          ),
          subtitle: Text(
            snapshot.autoSyncAvailable
                ? context.tr('autoSyncSubtitle')
                : context.tr('syncMenuAutoSyncNeedsFirstSync'),
            style: text.bodySmall,
          ),
        ),
        const SizedBox(height: 6),
        Container(height: 1, color: c.border),
        const SizedBox(height: 10),
        Column(
          key: const Key('sync-menu-conflict-policy'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              context.tr('syncConflictPolicyHeading'),
              style: text.labelMedium,
            ),
            const SizedBox(height: 4),
            _PolicyOption(
              optionKey: const Key('sync-policy-most-recent'),
              label: context.tr('syncPolicyMostRecent'),
              selected:
                  snapshot.conflictPolicy == SyncConflictPolicy.mostRecent,
              onTap: () =>
                  onConflictPolicyChanged(SyncConflictPolicy.mostRecent),
            ),
            _PolicyOption(
              optionKey: const Key('sync-policy-ask'),
              label: context.tr('syncPolicyAsk'),
              selected: snapshot.conflictPolicy == SyncConflictPolicy.ask,
              onTap: () => onConflictPolicyChanged(SyncConflictPolicy.ask),
            ),
            if (snapshot.conflictPolicy == SyncConflictPolicy.overrideCloud)
              _PolicyOption(
                optionKey: const Key('sync-policy-override'),
                label: context.tr('syncPolicyAlwaysOverride'),
                selected: true,
                onTap: () =>
                    onConflictPolicyChanged(SyncConflictPolicy.overrideCloud),
              ),
            if (snapshot.conflictPolicy == SyncConflictPolicy.pullCloud)
              _PolicyOption(
                optionKey: const Key('sync-policy-pull'),
                label: context.tr('syncPolicyAlwaysPull'),
                selected: true,
                onTap: () =>
                    onConflictPolicyChanged(SyncConflictPolicy.pullCloud),
              ),
          ],
        ),
        if (snapshot.canDeleteEverywhere && onDeleteEverywhere != null) ...[
          const SizedBox(height: 8),
          Container(height: 1, color: c.border),
          const SizedBox(height: 10),
          AppButton.danger(
            key: const Key('sync-menu-delete-everywhere'),
            icon: AppIcons.delete,
            label: context.tr('deleteEverywhere'),
            onPressed: onDeleteEverywhere,
          ),
        ],
      ],
    );
  }
}

class _PolicyOption extends StatelessWidget {
  const _PolicyOption({
    required this.optionKey,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final Key optionKey;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return InkWell(
      key: optionKey,
      borderRadius: BorderRadius.circular(appRadius),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Row(
          children: [
            Container(
              width: 16,
              height: 16,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? c.accent : c.control,
                  width: selected ? 5 : 1.5,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                style: text.bodySmall!.copyWith(
                  color: c.text,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
