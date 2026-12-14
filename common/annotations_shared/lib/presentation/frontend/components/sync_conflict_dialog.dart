import 'package:flutter/material.dart';

import '../../../domain/services/note_sync_service.dart';
import 'controls.dart';
import 'icons.dart';
import 'scope.dart';
import 'theme.dart';
import 'tokens.dart';

/// Prompts the user to resolve a sync conflict in-place without duplicating notes.
Future<SyncConflictChoice?> showSyncConflictDialog(
  BuildContext context,
  SyncConflictInfo info,
) {
  var remember = false;
  final fallbackTitle = context.tr('untitledNote');
  final title = info.noteTitle.trim().isEmpty
      ? fallbackTitle
      : info.noteTitle.trim();
  return showAppDialog<SyncConflictChoice>(
    context,
    (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) {
        final c = dialogContext.colors;
        final text = Theme.of(dialogContext).textTheme;
        return AlertDialog(
          key: const Key('sync-conflict-dialog'),
          backgroundColor: c.surface,
          title: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: c.warning,
                  borderRadius: BorderRadius.circular(appRadius),
                ),
                child: AppIcon(
                  AppIcons.alertTriangle,
                  size: 16,
                  color: c.onWarning,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  dialogContext.tr('syncConflictDialogTitle'),
                  style: text.titleMedium,
                ),
              ),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  dialogContext.tr('syncConflictDialogBody', {
                    'title': title,
                    'revision': '${info.serverRevision}',
                  }),
                  style: text.bodyMedium,
                ),
                const SizedBox(height: 12),
                InkWell(
                  key: const Key('sync-conflict-remember'),
                  borderRadius: BorderRadius.circular(appRadius),
                  onTap: () => setDialogState(() => remember = !remember),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Checkbox(
                          value: remember,
                          onChanged: (value) =>
                              setDialogState(() => remember = value ?? false),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            dialogContext.tr('syncConflictDialogRemember'),
                            style: text.bodySmall!.copyWith(color: c.text),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            AppButton.subtle(
              key: const Key('sync-conflict-cancel'),
              label: dialogContext.tr('cancel'),
              onPressed: () => Navigator.of(dialogContext).pop(null),
            ),
            AppButton(
              key: const Key('sync-conflict-pull'),
              label: dialogContext.tr('syncConflictPullLatest'),
              onPressed: () => Navigator.of(dialogContext).pop(
                SyncConflictChoice(
                  resolution: SyncConflictResolution.pullCloud,
                  rememberForNextSync: remember,
                ),
              ),
            ),
            AppButton.primary(
              key: const Key('sync-conflict-override'),
              label: dialogContext.tr('syncConflictOverrideCloud'),
              onPressed: () => Navigator.of(dialogContext).pop(
                SyncConflictChoice(
                  resolution: SyncConflictResolution.overrideCloud,
                  rememberForNextSync: remember,
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}
