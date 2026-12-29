import 'package:asodya_ui/asodya_ui.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/features.dart';
import '../../../../core/settings.dart';
import '../../../../core/tracking_manifest.dart';

import '../../../../dal/remote/api_adapter.dart';
import '../../../../dal/remote/app_release_api_adapter.dart';
import '../../../../domain/models/local_note.dart';
import '../../../../domain/services/installed_account.dart';
import '../../../../domain/services/linux_app_updater.dart';
import '../../../../domain/services/local_workspace.dart';
import '../../../../domain/services/note_sync_service.dart';
import '../../components/controls.dart';
import '../../components/icons.dart';
import '../../components/scope.dart';
import '../../components/theme.dart' show appRadius;
import '../../components/tokens.dart';
import '../../handlers/workspace_handler.dart';
import '../landing/landing_blocks.dart' show isPhone;

AsodyaColorTokens _workspaceTokens(BuildContext context) {
  final theme = Theme.of(context);
  return theme.extension<AsodyaThemeExtension>()?.colors ??
      (theme.brightness == Brightness.dark
          ? AsodyaColors.darkTokens
          : AsodyaColors.lightTokens);
}

String _formatSyncClock(DateTime dt) {
  final local = dt.toLocal();
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  return '$hh:$mm';
}

/// `/v1/write`: the writer workspace of an installed app. Own notes only,
/// no public feed (A2/F1); "Untitled note" until named (D1.1).
class WorkspacePage extends StatefulWidget {
  const WorkspacePage({super.key, this.handler, this.updater});

  /// Tests give their own; the app makes one from the workspace.
  final WorkspaceHandler? handler;

  /// Optional adapter for a host-controlled install workflow.
  final LinuxAppUpdater? updater;

  @override
  State<WorkspacePage> createState() => _WorkspacePageState();
}

class _WorkspacePageState extends State<WorkspacePage> {
  WorkspaceHandler? _handler;
  late final LinuxAppUpdater _updater = widget.updater ?? LinuxAppUpdater();
  LinuxUpdateStatus? _updateStatus;
  bool _checkingUpdate = false;
  bool _updatingApp = false;
  LinuxUpdateProgress? _updateProgress;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_handler != null) return;
    final scope = AppScope.of(context);
    final workspace = scope.workspace;
    final installed = _installed = scope.installed;
    _handler =
        widget.handler ??
        (workspace == null
            ? null
            : WorkspaceHandler(
                workspace,
                account: installed,
                sync: installed == null
                    ? null
                    : NoteSyncService(
                        store: workspace.store,
                        api: ApiAdapter(
                          client: SessionClient(installed, installed.client),
                        ),
                      ),
              ));
    installed?.addListener(_accountChanged);
    _handler?.onFailure = _cloudFailed;
    _handler?.load();
    if (_updater.supported && _updateStatus == null && !_checkingUpdate) {
      _checkAppUpdate(silent: true);
    }
  }

  Future<void> _checkAppUpdate({bool silent = false}) async {
    if (_checkingUpdate || _updatingApp || !mounted) return;
    setState(() => _checkingUpdate = true);
    try {
      final api = AppReleaseApiAdapter(AppScope.of(context).service.api);
      final status = await _updater.checkForUpdate(api: api);
      if (!mounted) return;
      setState(() => _updateStatus = status);
      if (!silent) {
        if (status.updateAvailable && status.release != null) {
          await _runAppUpdate(status);
        } else {
          showAppToast(
            context,
            context
                .tr('upToDate')
                .replaceAll('{version}', status.currentVersion),
          );
        }
      }
    } catch (_) {
      if (mounted && !silent) _say('updateFailed');
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _runAppUpdate(LinuxUpdateStatus status) async {
    final release = status.release;
    if (release == null || _updatingApp || !mounted) return;
    setState(() {
      _updatingApp = true;
      _updateProgress = null;
    });
    try {
      await _updater.installAndRestart(
        release,
        onProgress: (progress) {
          if (mounted) setState(() => _updateProgress = progress);
        },
      );
    } catch (_) {
      if (mounted) _say('updateFailed');
    } finally {
      if (mounted) {
        setState(() {
          _updatingApp = false;
          _updateProgress = null;
        });
      }
    }
  }

  Widget _updateProgressView(BuildContext context) {
    final progress = _updateProgress;
    final stage = progress?.stage ?? LinuxUpdateStage.downloading;
    final label = context.tr(switch (stage) {
      LinuxUpdateStage.downloading => 'updateDownloading',
      LinuxUpdateStage.verifying => 'updateVerifying',
      LinuxUpdateStage.extracting => 'updateExtracting',
      LinuxUpdateStage.installing => 'updateInstalling',
      LinuxUpdateStage.restarting => 'updateRestarting',
    });
    final total = progress?.totalBytes;
    final fraction = progress?.fraction;
    return Column(
      key: const Key('linux-update-progress'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(liveRegion: true, child: Text(label)),
        const SizedBox(height: 8),
        LinearProgressIndicator(value: fraction),
        if (stage == LinuxUpdateStage.downloading && total != null && total > 0)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '${((progress?.receivedBytes ?? 0) / 1048576).toStringAsFixed(1)} / ${(total / 1048576).toStringAsFixed(1)} MB · ${((fraction ?? 0) * 100).floor()}%',
            ),
          ),
      ],
    );
  }

  InstalledAccount? _installed;

  void _accountChanged() {
    if (mounted) {
      setState(() {});
      _handler?.accountChanged();
    }
  }

  @override
  void dispose() {
    _installed?.removeListener(_accountChanged);
    if (widget.handler == null) _handler?.dispose();
    super.dispose();
  }

  void _cloudFailed(({String key, String? detail}) failure) {
    if (!mounted) return;
    final message = context.tr(failure.key);
    showAppToast(
      context,
      failure.detail == null ? message : '$message: ${failure.detail}',
      tone: AppToastTone.danger,
    );
  }

  void _say(String key) => showAppToast(
    context,
    context.tr(key),
    tone: key.endsWith('Failed') ? AppToastTone.danger : AppToastTone.neutral,
  );

  Future<void> _run(Future<bool> Function() action, String doneKey) async {
    try {
      if (await action()) _say(doneKey);
    } catch (_) {
      _say('backupFailed');
    }
  }

  @override
  Widget build(BuildContext context) {
    final handler = _handler;
    if (handler == null) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    final tokens = _workspaceTokens(context);
    final compact = isPhone(context);
    final desiredPageSize = MediaQuery.sizeOf(context).width >= 720 ? 12 : 10;
    if (handler.pageSize != desiredPageSize) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) handler.setPageSize(desiredPageSize);
      });
    }
    return ListenableBuilder(
      listenable: handler,
      builder: (context, _) {
        final instantAvailable = Features(
          handler.workspace.profile,
        ).isAvailable(Feature.instantRooms);
        return Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 16 : 48,
            vertical: compact ? 20 : 32,
          ),
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (compact)
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            context.tr('workspaceTitle'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.headlineMedium?.copyWith(
                              color: tokens.inkPrimary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        track(
                          'workspace.note.new',
                          AsodyaButton(
                            key: const Key('workspace-new'),
                            label: context.tr('newNote'),
                            leading: const Icon(Icons.add_rounded, size: 16),
                            variant: AsodyaButtonVariant.primary,
                            size: AsodyaButtonSize.small,
                            onPressed: () async {
                              final id = await handler.create();
                              if (context.mounted) context.go('/v1/write/$id');
                            },
                          ),
                        ),
                        const SizedBox(width: 4),
                        AppMenuButton(
                          key: const Key('workspace-more-actions'),
                          icon: AppIcons.menu,
                          label: context.tr('editorMoreActions'),
                          entries: [
                            if (handler.canSync)
                              AppMenuEntry(
                                key: const Key('workspace-tasks'),
                                label: context.tr('tasksTitle'),
                                icon: AppIcons.checkmarkCircle,
                                onSelected: () => context.go('/v1/tasks'),
                              ),
                            if (instantAvailable)
                              AppMenuEntry(
                                key: const Key('workspace-instant'),
                                label: context.tr('instant'),
                                icon: AppIcons.peopleGroup,
                                onSelected: () => context.go('/v1/instant'),
                              ),
                            AppMenuEntry(
                              key: const Key('workspace-restore'),
                              label: context.tr('restoreBackup'),
                              icon: AppIcons.upload,
                              dividerBefore:
                                  handler.canSync || instantAvailable,
                              onSelected: () => _run(
                                handler.restoreBackup,
                                'backupRestored',
                              ),
                            ),
                            if (_updater.supported && !_updatingApp)
                              AppMenuEntry(
                                key: const Key('workspace-update-app'),
                                label: _updateStatus?.updateAvailable == true
                                    ? context.tr('updateApp').replaceAll(
                                        '{version}',
                                        _updateStatus?.release?.version ?? '',
                                      )
                                    : context.tr('checkUpdates'),
                                icon: AppIcons.download,
                                dividerBefore: true,
                                onSelected: (_checkingUpdate || _updatingApp)
                                    ? null
                                    : () => _updateStatus?.updateAvailable ==
                                          true
                                    ? _runAppUpdate(_updateStatus!)
                                    : _checkAppUpdate(silent: false),
                              ),
                          ],
                        ),
                      ],
                    )
                  else
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          context.tr('workspaceTitle'),
                          style: text.headlineMedium?.copyWith(
                            color: tokens.inkPrimary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        track(
                          'workspace.note.new',
                          AsodyaButton(
                            key: const Key('workspace-new'),
                            label: context.tr('newNote'),
                            leading: const Icon(Icons.add_rounded, size: 16),
                            variant: AsodyaButtonVariant.primary,
                            size: AsodyaButtonSize.small,
                            onPressed: () async {
                              final id = await handler.create();
                              if (context.mounted) context.go('/v1/write/$id');
                            },
                          ),
                        ),
                        if (handler.canSync)
                          AsodyaButton(
                            key: const Key('workspace-tasks'),
                            label: context.tr('tasksTitle'),
                            leading: const Icon(
                              Icons.check_circle_outline_rounded,
                              size: 16,
                            ),
                            variant: AsodyaButtonVariant.secondary,
                            size: AsodyaButtonSize.small,
                            onPressed: () => context.go('/v1/tasks'),
                          ),
                        if (instantAvailable)
                          AsodyaButton(
                            key: const Key('workspace-instant'),
                            label: context.tr('instant'),
                            leading: const Icon(Icons.groups_outlined, size: 16),
                            variant: AsodyaButtonVariant.secondary,
                            size: AsodyaButtonSize.small,
                            onPressed: () => context.go('/v1/instant'),
                          ),
                        track(
                          'workspace.backup.restore',
                          AsodyaButton(
                            key: const Key('workspace-restore'),
                            label: context.tr('restoreBackup'),
                            leading: const Icon(
                              Icons.upload_file_outlined,
                              size: 16,
                            ),
                            variant: AsodyaButtonVariant.ghost,
                            size: AsodyaButtonSize.small,
                            onPressed: () => _run(
                              handler.restoreBackup,
                              'backupRestored',
                            ),
                          ),
                        ),
                        if (_updater.supported)
                          _updatingApp
                              ? SizedBox(
                                  width: 260,
                                  child: _updateProgressView(context),
                                )
                              : _updateStatus?.updateAvailable == true
                              ? AsodyaButton(
                                  key: const Key('workspace-update-app'),
                                  label: context.tr('updateApp').replaceAll(
                                    '{version}',
                                    _updateStatus?.release?.version ?? '',
                                  ),
                                  leading: const Icon(
                                    Icons.download_rounded,
                                    size: 16,
                                  ),
                                  variant: AsodyaButtonVariant.primary,
                                  size: AsodyaButtonSize.small,
                                  onPressed: (_checkingUpdate || _updatingApp)
                                      ? null
                                      : () => _runAppUpdate(_updateStatus!),
                                )
                              : AsodyaButton(
                                  key: const Key('workspace-update-app'),
                                  label: _updatingApp
                                      ? context.tr('updatingApp')
                                      : context.tr('checkUpdates'),
                                  leading: const Icon(
                                    Icons.system_update_alt_rounded,
                                    size: 16,
                                  ),
                                  variant: AsodyaButtonVariant.ghost,
                                  size: AsodyaButtonSize.small,
                                  onPressed: (_checkingUpdate || _updatingApp)
                                      ? null
                                      : () => _checkAppUpdate(silent: false),
                                ),
                      ],
                    ),
                  if (compact && _updater.supported && _updatingApp) ...[
                    const SizedBox(height: 12),
                    _updateProgressView(context),
                  ],
                  if (handler.canSync) ...[
                    const SizedBox(height: 14),
                    _WorkspaceSyncBanner(handler: handler),
                  ],
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _FilterMenu(
                        key: const Key('filter-project'),
                        label: handler.projectId == null
                            ? context.tr('allProjects')
                            : handler.visibleProjects[handler.projectId] ?? '',
                        entries: [
                          (null, context.tr('allProjects')),
                          for (final e in handler.visibleProjects.entries)
                            (e.key, e.value),
                        ],
                        selected: handler.projectId,
                        onSelected: (v) =>
                            handler.filter(project: v, tag: handler.tag),
                      ),
                      _FilterMenu(
                        key: const Key('filter-tag'),
                        label: handler.tag ?? context.tr('allTags'),
                        entries: [
                          (null, context.tr('allTags')),
                          for (final t in handler.visibleTags) (t, t),
                        ],
                        selected: handler.tag,
                        onSelected: (v) =>
                            handler.filter(project: handler.projectId, tag: v),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (handler.error != null)
                    Container(
                      key: const Key('workspace-error'),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: tokens.semantic.danger.restFill,
                        borderRadius: AsodyaRadius.cardBorder,
                        border: Border.all(
                          color: tokens.semantic.danger.border,
                        ),
                      ),
                      child: Text(
                        context.tr('error'),
                        style: text.bodyMedium?.copyWith(
                          color: tokens.semantic.danger.restInk,
                        ),
                      ),
                    )
                  else if (handler.notes == null)
                    Container(
                      key: const Key('workspace-loading'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 28,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.surfaceL1,
                        borderRadius: AsodyaRadius.cardBorder,
                        border: Border.all(color: tokens.border),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.5,
                              color: tokens.brandPurple,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            context.tr(
                              handler.canSync
                                  ? 'cloudSyncSyncing'
                                  : 'stateWorking',
                            ),
                            style: text.bodyMedium?.copyWith(
                              color: tokens.inkMuted,
                            ),
                          ),
                        ],
                      ),
                    )
                  else if (handler.notes!.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: tokens.surfaceL1,
                        borderRadius: AsodyaRadius.cardBorder,
                        border: Border.all(color: tokens.border),
                      ),
                      child: Text(
                        context.tr('workspaceEmpty'),
                        key: const Key('workspace-empty'),
                        style: text.bodyLarge?.copyWith(
                          color: tokens.inkMuted,
                        ),
                      ),
                    )
                  else ...[
                    for (final note in handler.pageNotes!)
                      _NoteRow(
                        note: note,
                        handler: handler,
                        onExport: () => _run(
                          () => handler.exportBackup(note),
                          'backupSaved',
                        ),
                      ),
                    if (handler.totalPages > 1) ...[
                      const SizedBox(height: 16),
                      _WorkspacePaginationBar(
                        key: const Key('workspace-pagination'),
                        handler: handler,
                        compact: compact,
                      ),
                    ],
                  ],
                  const SizedBox(height: 24),
                  Text(
                    Settings.current.footerVersionLabel,
                    key: const Key('workspace-version'),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall?.copyWith(
                      color: tokens.inkMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _WorkspaceSyncBanner extends StatelessWidget {
  const _WorkspaceSyncBanner({required this.handler});

  final WorkspaceHandler handler;

  @override
  Widget build(BuildContext context) {
    final tokens = _workspaceTokens(context);
    final text = Theme.of(context).textTheme;
    final syncing = handler.isSyncingCloud;
    final hasError = handler.syncError != null;
    final lastSynced = handler.lastSyncedAt;
    final statusText = syncing
        ? context.tr('cloudSyncSyncing')
        : hasError
        ? context.tr(handler.syncError!)
        : lastSynced != null
        ? context.tr('cloudSyncLastSynced', {
            'time': _formatSyncClock(lastSynced),
          })
        : context.tr('cloudSyncIdle');
    final dotColor = hasError
        ? tokens.semantic.danger.restInk
        : lastSynced != null
        ? tokens.brandGreen
        : tokens.inkMuted;
    return Container(
      key: const Key('workspace-sync-banner'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: tokens.surfaceL1,
        borderRadius: AsodyaRadius.cardBorder,
        border: Border.all(
          color: hasError ? tokens.semantic.danger.border : tokens.border,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                if (syncing)
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: tokens.brandPurple,
                    ),
                  )
                else
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: dotColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        context.tr('cloudSyncStatusLabel'),
                        style: text.labelMedium?.copyWith(
                          color: tokens.inkPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        statusText,
                        key: const Key('workspace-sync-status'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall?.copyWith(
                          color: hasError
                              ? tokens.semantic.danger.restInk
                              : tokens.inkMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                AsodyaButton(
                  key: const Key('workspace-sync-now'),
                  label: context.tr('syncNow'),
                  leading: const Icon(Icons.sync_rounded, size: 16),
                  variant: AsodyaButtonVariant.secondary,
                  size: AsodyaButtonSize.small,
                  onPressed: syncing ? null : handler.syncAllNow,
                ),
              ],
            ),
          ),
          if (syncing)
            LinearProgressIndicator(
              key: const Key('workspace-sync-progress'),
              minHeight: 2.5,
              color: tokens.brandPurple,
              backgroundColor: tokens.surfaceL2,
            ),
        ],
      ),
    );
  }
}

class _FilterMenu extends StatelessWidget {
  const _FilterMenu({
    super.key,
    required this.label,
    required this.entries,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final List<(String?, String)> entries;
  final String? selected;
  final ValueChanged<String?> onSelected;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    menuChildren: [
      for (final (value, name) in entries)
        MenuItemButton(
          key: Key('filter-${value ?? 'all'}'),
          requestFocusOnHover: false,
          trailingIcon: value == selected
              ? const AppIcon(AppIcons.checkmarkCircle, size: 18)
              : null,
          onPressed: () => onSelected(value),
          child: Text(name),
        ),
    ],
    builder: (context, controller, _) => AppButton(
      label: label,
      icon: AppIcons.chevronDown,
      onPressed: () =>
          controller.isOpen ? controller.close() : controller.open(),
    ),
  );
}

class _NoteRow extends StatelessWidget {
  const _NoteRow({
    required this.note,
    required this.handler,
    required this.onExport,
  });

  final LocalNote note;
  final WorkspaceHandler handler;
  final VoidCallback onExport;

  bool get _autoSyncEligible {
    if (!handler.canSync) return false;
    final serverId = note.serverNoteId;
    if (serverId == null || serverId.isEmpty) return false;
    final ownerId = handler.account?.localOwnerId;
    return note.accountId == null || note.accountId == ownerId;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = _workspaceTokens(context);
    final text = Theme.of(context).textTheme;
    final catalog = handler.workspace.catalog;
    final project = catalog.projects[catalog.projectForNote(note.id)];
    final tags = catalog.tagsForNote(note.id);
    final isWorking = handler.busy.contains(note.id);
    final isFailed = handler.failed.containsKey(note.id);
    final state = switch (note.syncState) {
      LocalSyncState.local => 'stateLocal',
      LocalSyncState.synced => 'stateSynced',
      LocalSyncState.changed => 'stateChanged',
    };
    final stateTone = isWorking
        ? AsodyaBadgeTone.info
        : isFailed
        ? AsodyaBadgeTone.danger
        : switch (note.syncState) {
            LocalSyncState.local => AsodyaBadgeTone.neutral,
            LocalSyncState.synced => AsodyaBadgeTone.success,
            LocalSyncState.changed => AsodyaBadgeTone.warning,
          };
    final date = note.updatedAt.toLocal().toIso8601String().split('T').first;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: tokens.surfaceL1,
        borderRadius: AsodyaRadius.cardBorder,
        child: InkWell(
          key: Key('note-${note.id}'),
          borderRadius: AsodyaRadius.cardBorder,
          onTap: () => context.go('/v1/write/${note.id}'),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: AsodyaRadius.cardBorder,
              border: Border.all(color: tokens.border),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        note.title ?? context.tr('untitledNote'),
                        style: text.titleMedium?.copyWith(
                          color: tokens.inkPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        [date, ?project, ...tags.map((t) => '#$t')].join('  '),
                        style: text.bodySmall!.copyWith(
                          color: tokens.inkMuted,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (handler.failed[note.id] case final retry?) ...[
                            track(
                              'workspace.cloud.retry',
                              AsodyaButton(
                                key: Key('retry-${note.id}'),
                                label: context.tr('retry'),
                                variant: AsodyaButtonVariant.secondary,
                                size: AsodyaButtonSize.small,
                                onPressed: retry,
                              ),
                            ),
                          ],
                          _chip(
                            context,
                            Key('state-${note.id}'),
                            context.tr(
                              isWorking
                                  ? 'stateWorking'
                                  : isFailed
                                  ? 'stateFailed'
                                  : state,
                            ),
                            tone: stateTone,
                            spinner: isWorking,
                          ),
                          // Sync and publication are separate states (annotations#71).
                          if (handler.published.containsKey(note.id)) ...[
                            _chip(
                              context,
                              Key('published-${note.id}'),
                              context.tr('statePublished'),
                              tone: AsodyaBadgeTone.success,
                            ),
                          ],
                          if (_autoSyncEligible && note.autoSyncEnabled)
                            _chip(
                              context,
                              Key('auto-sync-badge-${note.id}'),
                              context.tr('autoSync'),
                              tone: AsodyaBadgeTone.info,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                AppMenuButton(
                  key: Key('actions-${note.id}'),
                  icon: AppIcons.menu,
                  label: context.tr('noteActions'),
                  entries: [
                    AppMenuEntry(
                      key: Key('export-${note.id}'),
                      label: context.tr('exportBackup'),
                      icon: AppIcons.download,
                      onSelected: onExport,
                    ),
                    if (handler.canSync) ...[
                      AppMenuEntry(
                        key: Key('sync-${note.id}'),
                        label: context.tr('syncNow'),
                        icon: AppIcons.cloud,
                        onSelected: () => handler.syncNote(note),
                      ),
                      if (_autoSyncEligible)
                        AppMenuEntry(
                          key: Key('auto-sync-${note.id}'),
                          label: context.tr('autoSync'),
                          icon: AppIcons.cloud,
                          checked: note.autoSyncEnabled,
                          onSelected: () =>
                              handler.setAutoSync(note, !note.autoSyncEnabled),
                        ),
                      AppMenuEntry(
                        key: Key('publish-${note.id}'),
                        label: context.tr(
                          handler.published.containsKey(note.id)
                              ? 'updatePublished'
                              : 'publish',
                        ),
                        icon: AppIcons.upload,
                        onSelected: () => _publish(context),
                      ),
                      if (handler.published.containsKey(note.id))
                        AppMenuEntry(
                          key: Key('unpublish-${note.id}'),
                          label: context.tr('unpublish'),
                          icon: AppIcons.lock,
                          onSelected: () => handler.unpublish(note),
                        ),
                      if (note.accountId != null)
                        AppMenuEntry(
                          key: Key('delete-everywhere-${note.id}'),
                          label: context.tr('deleteEverywhere'),
                          icon: AppIcons.delete,
                          onSelected: () => _confirmDeleteEverywhere(context),
                        ),
                    ] else if (handler.account != null)
                      AppMenuEntry(
                        key: Key('sign-in-to-sync-${note.id}'),
                        label: context.tr('signInToSync'),
                        icon: AppIcons.cloud,
                        onSelected: () => context.go('/v1/sign-in'),
                      ),
                    AppMenuEntry(
                      key: Key('project-${note.id}'),
                      label: context.tr('setProject'),
                      icon: AppIcons.project,
                      onSelected: () => _project(context),
                    ),
                    AppMenuEntry(
                      key: Key('tag-${note.id}'),
                      label: context.tr('addTag'),
                      icon: AppIcons.add,
                      onSelected: () => _tag(context),
                    ),
                    AppMenuEntry(
                      key: Key('remove-${note.id}'),
                      label: context.tr('removeFromDevice'),
                      icon: AppIcons.delete,
                      onSelected: () => _confirmRemove(context),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _confirmDeleteEverywhere(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AppDialog(
        title: context.tr('deleteEverywhere'),
        content: Text(context.tr('deleteEverywhereText')),
        actions: [
          AppButton.subtle(
            key: const Key('delete-cancel'),
            label: context.tr('cancel'),
            onPressed: () => Navigator.pop(context, false),
          ),
          AppButton(
            key: const Key('delete-confirm'),
            label: context.tr('delete'),
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
      ),
    );
    if (ok == true) await handler.deleteEverywhere(note);
  }

  static Widget _chip(
    BuildContext context,
    Key key,
    String label, {
    AsodyaBadgeTone tone = AsodyaBadgeTone.neutral,
    bool spinner = false,
  }) {
    final tokens = _workspaceTokens(context);
    if (!spinner) {
      return AsodyaBadge(key: key, label: label, tone: tone);
    }
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: tokens.surfaceL2,
        borderRadius: AsodyaRadius.controlBorder,
        border: Border.all(color: tokens.brandPurple),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 11,
            height: 11,
            child: CircularProgressIndicator(
              strokeWidth: 1.8,
              color: tokens.brandPurple,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: tokens.inkPrimary,
            ),
          ),
        ],
      ),
    );
  }

  /// The publish dialog: the bound account before the first publication
  /// (D1.5), Original, Typed or both, and the restricted embed warning.
  Future<void> _publish(BuildContext context) async {
    final isUpdate = handler.published.containsKey(note.id);
    final labelKey = isUpdate ? 'updatePublished' : 'publish';
    final typedOnly = note.schema.name == 'note-typed';
    var choice = typedOnly
        ? PublicationRepresentation.typed
        : PublicationRepresentation.original;
    var allow = false;
    final restricted = handler.restrictedEmbeds(note);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, set) => AppDialog(
          title: context.tr(labelKey),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${context.tr('publishAs')} ${handler.account?.email ?? ''}',
                key: const Key('publish-account'),
              ),
              const SizedBox(height: 16),
              RadioGroup<PublicationRepresentation>(
                groupValue: choice,
                onChanged: (v) => set(() => choice = v!),
                child: Column(
                  children: [
                    for (final (value, label) in [
                      if (!typedOnly)
                        (PublicationRepresentation.original, 'publishOriginal'),
                      (PublicationRepresentation.typed, 'publishTyped'),
                      if (!typedOnly)
                        (PublicationRepresentation.both, 'publishBoth'),
                    ])
                      RadioListTile<PublicationRepresentation>(
                        key: Key('publish-${value.code}'),
                        contentPadding: EdgeInsets.zero,
                        value: value,
                        title: Text(context.tr(label)),
                      ),
                  ],
                ),
              ),
              if (restricted > 0) ...[
                const SizedBox(height: 8),
                Text(
                  context.tr('restrictedWarning'),
                  key: const Key('publish-restricted'),
                ),
                CheckboxListTile(
                  key: const Key('publish-allow'),
                  contentPadding: EdgeInsets.zero,
                  value: allow,
                  title: Text(context.tr('publishAnyway')),
                  onChanged: (v) => set(() => allow = v ?? false),
                ),
              ],
            ],
          ),
          actions: [
            AppButton.subtle(
              key: const Key('publish-cancel'),
              label: context.tr('cancel'),
              onPressed: () => Navigator.pop(context, false),
            ),
            AppButton.primary(
              key: const Key('publish-confirm'),
              label: context.tr(labelKey),
              onPressed: restricted > 0 && !allow
                  ? null
                  : () => Navigator.pop(context, true),
            ),
          ],
        ),
      ),
    );
    if (ok == true) {
      await handler.publish(note, choice, allowRestricted: allow);
    }
  }

  Future<void> _project(BuildContext context) => showNoteProjectDialog(
    context,
    workspace: handler.workspace,
    note: note,
    availableProjects: handler.visibleProjects,
    onSelectProject: (id) => handler.setProject(note, projectId: id),
    onCreateProject: (name) => handler.setProject(note, newName: name),
  );

  Future<void> _tag(BuildContext context) async {
    final tag = await showDialog<String>(
      context: context,
      builder: (_) => const _TagDialog(),
    );
    if (tag != null) handler.addTag(note, tag);
  }

  Future<void> _confirmRemove(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AppDialog(
        title: context.tr('removeFromDevice'),
        content: Text(context.tr('removeFromDeviceText')),
        actions: [
          AppButton.subtle(
            key: const Key('remove-cancel'),
            label: context.tr('cancel'),
            onPressed: () => Navigator.pop(context, false),
          ),
          AppButton(
            key: const Key('remove-confirm'),
            label: context.tr('remove'),
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
      ),
    );
    if (ok == true) await handler.removeFromDevice(note);
  }
}

/// Opens a dialog to assign [note] to an existing project or create a new one.
Future<void> showNoteProjectDialog(
  BuildContext context, {
  required LocalWorkspace workspace,
  required LocalNote note,
  Map<String, String>? availableProjects,
  bool Function(String projectId)? onSelectProject,
  bool Function(String newName)? onCreateProject,
  VoidCallback? onUpdated,
}) => showDialog<void>(
  context: context,
  builder: (_) => _ProjectDialog(
    workspace: workspace,
    note: note,
    availableProjects: availableProjects,
    onSelectProject: onSelectProject,
    onCreateProject: onCreateProject,
    onUpdated: onUpdated,
  ),
);

/// Chooses a project for a note or creates one; the dialog owns its field.
class _ProjectDialog extends StatefulWidget {
  const _ProjectDialog({
    required this.workspace,
    required this.note,
    this.availableProjects,
    this.onSelectProject,
    this.onCreateProject,
    this.onUpdated,
  });

  final LocalWorkspace workspace;
  final LocalNote note;
  final Map<String, String>? availableProjects;
  final bool Function(String projectId)? onSelectProject;
  final bool Function(String newName)? onCreateProject;
  final VoidCallback? onUpdated;

  @override
  State<_ProjectDialog> createState() => _ProjectDialogState();
}

class _ProjectDialogState extends State<_ProjectDialog> {
  final _name = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _assignExisting(String id) {
    final handled = widget.onSelectProject?.call(id);
    if (handled == null) {
      widget.workspace.catalog.assignNoteToProject(widget.note.id, id);
    }
    widget.onUpdated?.call();
    Navigator.pop(context);
  }

  void _createNew() {
    final trimmed = _name.text.trim();
    if (trimmed.isEmpty) return;
    final created = widget.onCreateProject != null
        ? widget.onCreateProject!(trimmed)
        : () {
            try {
              final id = widget.workspace.catalog.createLocalProject(
                'p${DateTime.now().microsecondsSinceEpoch}',
                trimmed,
              );
              widget.workspace.catalog.assignNoteToProject(widget.note.id, id);
              return true;
            } on StateError {
              return false;
            }
          }();
    if (created) {
      widget.onUpdated?.call();
      Navigator.pop(context);
    } else {
      setState(() => _error = context.tr('projectExists'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final catalog = widget.workspace.catalog;
    final projects = widget.availableProjects ?? catalog.projects;
    return AppDialog(
      title: context.tr('setProject'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final e in projects.entries)
              ListTile(
                key: Key('choose-project-${e.key}'),
                contentPadding: EdgeInsets.zero,
                title: Text(e.value),
                selected: catalog.projectForNote(widget.note.id) == e.key,
                onTap: () => _assignExisting(e.key),
              ),
            TextField(
              key: const Key('new-project-name'),
              controller: _name,
              onSubmitted: (_) => _createNew(),
              decoration: InputDecoration(
                labelText: context.tr('newProjectName'),
                errorText: _error,
              ),
            ),
          ],
        ),
      ),
      actions: [
        AppButton.subtle(
          label: context.tr('cancel'),
          onPressed: () => Navigator.pop(context),
        ),
        AppButton.primary(
          key: const Key('project-save'),
          label: context.tr('save'),
          onPressed: _createNew,
        ),
      ],
    );
  }
}

/// Asks for a tag name; the dialog owns its field.
class _TagDialog extends StatefulWidget {
  const _TagDialog();

  @override
  State<_TagDialog> createState() => _TagDialogState();
}

class _TagDialogState extends State<_TagDialog> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AppDialog(
    title: context.tr('addTag'),
    content: TextField(
      key: const Key('tag-name'),
      controller: _name,
      decoration: InputDecoration(labelText: context.tr('tagName')),
    ),
    actions: [
      AppButton.subtle(
        label: context.tr('cancel'),
        onPressed: () => Navigator.pop(context),
      ),
      AppButton.primary(
        key: const Key('tag-save'),
        label: context.tr('save'),
        onPressed: () => Navigator.pop(context, _name.text),
      ),
    ],
  );
}

class _WorkspacePaginationBar extends StatelessWidget {
  const _WorkspacePaginationBar({
    super.key,
    required this.handler,
    required this.compact,
  });

  final WorkspaceHandler handler;
  final bool compact;

  List<int?> _pageTokens(int current, int total) {
    if (total <= 7) {
      return [for (var i = 1; i <= total; i++) i];
    }
    final set = <int>{
      1,
      total,
      current,
      if (current > 1) current - 1,
      if (current < total) current + 1,
    };
    final sorted = set.toList()..sort();
    final tokens = <int?>[];
    for (var i = 0; i < sorted.length; i++) {
      if (i > 0 && sorted[i] - sorted[i - 1] > 1) {
        tokens.add(null);
      }
      tokens.add(sorted[i]);
    }
    return tokens;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final page = handler.currentPage;
    final totalPages = handler.totalPages;
    if (compact) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          AppButton(
            key: const Key('workspace-page-prev'),
            label: context.tr('tasksPrevious'),
            icon: AppIcons.chevronLeft,
            onPressed: page > 1 ? () => handler.setPage(page - 1) : null,
          ),
          Flexible(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                context.tr('workspacePageRatio', {
                  'page': '$page',
                  'total': '$totalPages',
                  'start': '${handler.rangeStart}',
                  'end': '${handler.rangeEnd}',
                  'count': '${handler.totalNotes}',
                }),
                key: const Key('workspace-page-summary'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: text.labelMedium?.copyWith(color: c.textSecondary),
              ),
            ),
          ),
          AppButton(
            key: const Key('workspace-page-next'),
            label: context.tr('tasksNext'),
            trailingIcon: AppIcons.chevronRight,
            onPressed: page < totalPages
                ? () => handler.setPage(page + 1)
                : null,
          ),
        ],
      );
    }

    final tokens = _pageTokens(page, totalPages);
    return Wrap(
      spacing: 12,
      runSpacing: 8,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          context.tr('workspaceShowingRange', {
            'start': '${handler.rangeStart}',
            'end': '${handler.rangeEnd}',
            'total': '${handler.totalNotes}',
          }),
          key: const Key('workspace-page-summary'),
          style: text.bodySmall?.copyWith(color: c.textSecondary),
        ),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            AppButton(
              key: const Key('workspace-page-prev'),
              label: context.tr('tasksPrevious'),
              icon: AppIcons.chevronLeft,
              onPressed: page > 1 ? () => handler.setPage(page - 1) : null,
            ),
            for (final token in tokens)
              if (token == null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text('…', style: text.bodySmall),
                )
              else
                _PageNumberButton(
                  key: Key('workspace-page-$token'),
                  page: token,
                  selected: token == page,
                  onTap: () => handler.setPage(token),
                ),
            AppButton(
              key: const Key('workspace-page-next'),
              label: context.tr('tasksNext'),
              trailingIcon: AppIcons.chevronRight,
              onPressed: page < totalPages
                  ? () => handler.setPage(page + 1)
                  : null,
            ),
          ],
        ),
      ],
    );
  }
}

class _PageNumberButton extends StatelessWidget {
  const _PageNumberButton({
    super.key,
    required this.page,
    required this.selected,
    required this.onTap,
  });

  final int page;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: selected ? c.selection : c.surface,
      borderRadius: BorderRadius.circular(appRadius),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(appRadius),
        child: Container(
          constraints: const BoxConstraints(minWidth: 36, minHeight: 34),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(appRadius),
            border: Border.all(color: selected ? c.selectionOutline : c.border),
          ),
          child: Text(
            '$page',
            style: TextStyle(
              color: selected ? c.onSelection : c.text,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              fontSize: 13,
            ),
          ),
        ),
      ),
    );
  }
}
