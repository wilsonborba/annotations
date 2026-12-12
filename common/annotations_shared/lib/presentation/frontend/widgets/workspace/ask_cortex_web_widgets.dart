import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../../domain/services/account_service.dart';
import '../../../../domain/services/content_job_service.dart';
import '../../components/controls.dart';
import '../../components/icons.dart';
import '../../components/scope.dart';
import '../../components/shell.dart';
import '../../components/theme.dart';
import '../../components/tokens.dart';

/// Immutable view state for the Web Ask Cortex presentation workspace.
class AskCortexWebProps {
  const AskCortexWebProps({
    required this.noteContext,
    required this.myNotesPath,
    required this.useWebShell,
    required this.noteResources,
    required this.selected,
    required this.state,
    required this.kind,
    required this.status,
    required this.error,
    required this.dismissedBackendError,
    required this.busy,
    required this.canStart,
    required this.allowInsertion,
    required this.ownerExpired,
    required this.ownerScopeCurrent,
    required this.questionController,
    required this.consent,
    required this.needsPendingReplace,
    required this.restoredQuestion,
    required this.onBack,
    required this.onSelectFiles,
    required this.onRemoveFile,
    required this.onToggleResource,
    required this.onQuestionChanged,
    required this.onConsentChanged,
    required this.onKindChanged,
    required this.onStart,
    required this.onStartFresh,
    required this.onResume,
    required this.onCancel,
    required this.onInsert,
    required this.onCopy,
    required this.onDiscard,
    required this.onClearError,
    required this.onDismissBackendError,
    required this.onRetryCleanup,
    required this.onDismissCleanup,
  });

  final Map<String, Object?>? noteContext;
  final String? myNotesPath;
  final bool useWebShell;
  final List<ContentJobSelectedFile> noteResources;
  final List<ContentJobSelectedFile> selected;
  final ContentJobReviewState state;
  final ContentJobKind kind;
  final String? status;
  final String? error;
  final bool dismissedBackendError;
  final bool busy;
  final bool canStart;
  final bool allowInsertion;
  final bool ownerExpired;
  final bool ownerScopeCurrent;
  final TextEditingController questionController;
  final bool consent;
  final bool needsPendingReplace;
  final String? restoredQuestion;

  final VoidCallback onBack;
  final VoidCallback onSelectFiles;
  final ValueChanged<int> onRemoveFile;
  final void Function(ContentJobSelectedFile resource, bool selected)
  onToggleResource;
  final VoidCallback onQuestionChanged;
  final ValueChanged<bool> onConsentChanged;
  final ValueChanged<ContentJobKind> onKindChanged;
  final VoidCallback onStart;
  final VoidCallback onStartFresh;
  final VoidCallback onResume;
  final VoidCallback onCancel;
  final ValueChanged<ContentJobDraft> onInsert;
  final ValueChanged<ContentJobDraft> onCopy;
  final ValueChanged<ContentJobDraft> onDiscard;
  final VoidCallback onClearError;
  final VoidCallback onDismissBackendError;
  final VoidCallback onRetryCleanup;
  final VoidCallback onDismissCleanup;

  bool get isNoteMode => noteContext != null;

  bool get hasActiveJob =>
      state.ref != null &&
      state.ref!.jobId != null &&
      ContentJobService.isActiveStatus(state.ref!.status);
}

enum _AskWorkspacePhase {
  activeProcessing,
  interruptedUpload,
  answerReady,
  answerInserted,
  answerDiscarded,
  preparing,
}

/// Responsive Ask Cortex Web workspace rendered inside the shared [PageShell].
class AskCortexWebView extends StatefulWidget {
  const AskCortexWebView({super.key, required this.props});

  final AskCortexWebProps props;

  @override
  State<AskCortexWebView> createState() => _AskCortexWebViewState();
}

class _AskCortexWebViewState extends State<AskCortexWebView> {
  bool _optionsExpanded = false;
  late bool _compactSourcesExpanded = !widget.props.isNoteMode;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final p = widget.props;
    final useShell = p.useWebShell && GoRouter.maybeOf(context) != null;

    final body = p.ownerExpired
        ? _ownerExpiredBody(context)
        : _responsiveWorkspace(context);

    if (useShell) {
      return PageShell(
        location: p.myNotesPath ?? AccountService.myNotesPath,
        internal: true,
        automaticallyImplyLeading: false,
        child: ColoredBox(color: c.page, child: body),
      );
    }
    return Scaffold(
      backgroundColor: c.page,
      body: SafeArea(child: body),
    );
  }

  Widget _ownerExpiredBody(BuildContext context) {
    final c = context.colors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 460),
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(appPanelRadius),
            border: Border.all(color: c.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppIcon(AppIcons.alertDiamond, size: 28, color: c.danger),
              const SizedBox(height: 12),
              Text(
                context.tr('contentJobUnavailable'),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 16),
              AppButton.subtle(
                label: context.tr(
                  widget.props.isNoteMode
                      ? 'contentJobBackToNote'
                      : 'askCortexBack',
                ),
                icon: AppIcons.chevronLeft,
                onPressed: widget.props.onBack,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _responsiveWorkspace(BuildContext context) {
    final p = widget.props;
    final viewInsets = MediaQuery.viewInsetsOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final isExpandedDesktop = width >= 1100;
        final isTabletLandscape = width >= 840 && width < 1100;
        final isTabletPortrait = width >= 600 && width < 840;
        final horizontalPadding = isExpandedDesktop
            ? 28.0
            : isTabletLandscape || isTabletPortrait
            ? 20.0
            : 16.0;
        final verticalPadding = isExpandedDesktop
            ? 22.0
            : isTabletLandscape
            ? 18.0
            : 10.0;
        final sidebarWidth = isExpandedDesktop ? 320.0 : 268.0;
        final paneGap = isExpandedDesktop ? 24.0 : 16.0;
        final availableContentWidth = math.min(
          1600.0,
          math.max(0.0, width - horizontalPadding * 2),
        );
        final useTwoPane =
            (isExpandedDesktop || isTabletLandscape) &&
            (availableContentWidth - sidebarWidth - paneGap) >= 520.0;
        final compactMobileButtons = width < 600;

        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              horizontalPadding,
              verticalPadding,
              horizontalPadding,
              verticalPadding + viewInsets.bottom + 16,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1600),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _ContextualNavBar(
                      props: p,
                      showBreadcrumb: width >= 720 && p.useWebShell,
                      touchFriendly: !useTwoPane,
                    ),
                    SizedBox(height: useTwoPane ? 14 : 8),
                    _PageHeading(props: p, compact: !useTwoPane),
                    SizedBox(height: useTwoPane ? 20 : 10),
                    if (useTwoPane)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: sidebarWidth,
                            child: _SourcesPanel(
                              props: p,
                              optionsExpanded: _optionsExpanded,
                              onToggleOptions: () => setState(
                                () => _optionsExpanded = !_optionsExpanded,
                              ),
                            ),
                          ),
                          SizedBox(width: paneGap),
                          Expanded(
                            child: _WorkspacePanel(
                              props: p,
                              compactButtons: false,
                            ),
                          ),
                        ],
                      )
                    else ...[
                      if (p.isNoteMode) ...[
                        _CompactNoteSummaryBar(props: p),
                        const SizedBox(height: 8),
                      ],
                      _CompactSourcesDisclosure(
                        props: p,
                        expanded: _compactSourcesExpanded,
                        onToggle: () => setState(
                          () => _compactSourcesExpanded =
                              !_compactSourcesExpanded,
                        ),
                      ),
                      const SizedBox(height: 8),
                      _CompactOptionsDisclosure(
                        props: p,
                        expanded: _optionsExpanded,
                        onToggle: () => setState(
                          () => _optionsExpanded = !_optionsExpanded,
                        ),
                      ),
                      const SizedBox(height: 10),
                      _WorkspacePanel(
                        props: p,
                        compactButtons: compactMobileButtons,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ContextualNavBar extends StatelessWidget {
  const _ContextualNavBar({
    required this.props,
    required this.showBreadcrumb,
    required this.touchFriendly,
  });

  final AskCortexWebProps props;
  final bool showBreadcrumb;
  final bool touchFriendly;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final router = GoRouter.maybeOf(context);
    final myNotesPath = props.myNotesPath;
    final rawTitle = '${props.noteContext?['title'] ?? ''}'.trim();
    final noteTitle = rawTitle.isEmpty ? context.tr('untitledNote') : rawTitle;
    final backLabel = context.tr(
      props.isNoteMode ? 'contentJobBackToNote' : 'askCortexBack',
    );
    final canShowBreadcrumb =
        showBreadcrumb &&
        props.isNoteMode &&
        myNotesPath != null &&
        router != null;

    return Row(
      children: [
        Flexible(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: touchFriendly ? 44 : 36),
            child: TextButton(
              onPressed: props.onBack,
              style: TextButton.styleFrom(
                foregroundColor: c.text,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(appRadius),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppIcon(AppIcons.chevronLeft, size: 16, color: c.icon),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      backLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.labelLarge?.copyWith(color: c.text),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (canShowBreadcrumb) ...[
          const SizedBox(width: 16),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextButton(
                      onPressed: () => router.go(myNotesPath),
                      style: TextButton.styleFrom(
                        foregroundColor: c.textSecondary,
                        minimumSize: Size.zero,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 4,
                        ),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(
                        context.tr('myNotes'),
                        style: text.bodySmall?.copyWith(color: c.textSecondary),
                      ),
                    ),
                    Text(
                      '/',
                      style: text.bodySmall?.copyWith(color: c.textSecondary),
                    ),
                    Flexible(
                      child: Tooltip(
                        message: noteTitle,
                        child: TextButton(
                          onPressed: props.onBack,
                          style: TextButton.styleFrom(
                            foregroundColor: c.textSecondary,
                            minimumSize: Size.zero,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 4,
                            ),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: Text(
                            noteTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodySmall?.copyWith(
                              color: c.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                    Text(
                      '/',
                      style: text.bodySmall?.copyWith(color: c.textSecondary),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      context.tr('noteQuestionTitle'),
                      style: text.bodySmall?.copyWith(
                        color: c.text,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _PageHeading extends StatelessWidget {
  const _PageHeading({required this.props, required this.compact});

  final AskCortexWebProps props;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final title = context.tr(
      props.isNoteMode ? 'noteQuestionTitle' : 'askCortexFilesTitle',
    );
    final subtitle = context.tr(
      props.isNoteMode ? 'askCortexNoteSubtitle' : 'askCortexFilesSubtitle',
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: (compact ? text.headlineSmall : text.headlineMedium)?.copyWith(
            fontSize: compact ? 24 : 27,
            fontWeight: FontWeight.w700,
            color: c.text,
            letterSpacing: -0.3,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: text.bodyMedium?.copyWith(color: c.textSecondary),
        ),
      ],
    );
  }
}

class _SourcesPanel extends StatelessWidget {
  const _SourcesPanel({
    required this.props,
    required this.optionsExpanded,
    required this.onToggleOptions,
  });

  final AskCortexWebProps props;
  final bool optionsExpanded;
  final VoidCallback onToggleOptions;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final locked = props.busy || props.hasActiveJob;

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(appPanelRadius),
        border: Border.all(color: c.border),
      ),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              AppIcon(AppIcons.fileText, size: 17, color: c.icon),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  context.tr(
                    props.isNoteMode
                        ? 'contentJobSourcesTitle'
                        : 'askCortexSourcesFilesTitle',
                  ),
                  style: text.titleSmall?.copyWith(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _SourcesInnerSections(props: props, locked: locked),
          const SizedBox(height: 16),
          Divider(height: 1, thickness: 1, color: c.border),
          const SizedBox(height: 6),
          _OptionsSection(
            props: props,
            expanded: optionsExpanded,
            onToggle: onToggleOptions,
            showToggleKey: true,
          ),
        ],
      ),
    );
  }
}

class _CompactNoteSummaryBar extends StatelessWidget {
  const _CompactNoteSummaryBar({required this.props});

  final AskCortexWebProps props;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final noteTitle = _resolvedNoteTitle(context, props.noteContext);
    final rep = '${props.noteContext?['representation'] ?? 'Original'}'.trim();
    final greenInk = c.isDark ? c.selection : c.selectionOutline;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(appPanelRadius),
        border: Border.all(color: c.border),
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: c.subtle,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.border),
            ),
            alignment: Alignment.center,
            child: AppIcon(AppIcons.fileText, size: 17, color: c.icon),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  noteTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.labelLarge?.copyWith(
                    color: c.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '$rep · ${context.tr('askCortexPdfSnapshot')}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodySmall?.copyWith(color: c.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          AppIcon(AppIcons.checkmarkCircle, size: 18, color: greenInk),
        ],
      ),
    );
  }
}

class _CompactSourcesDisclosure extends StatelessWidget {
  const _CompactSourcesDisclosure({
    required this.props,
    required this.expanded,
    required this.onToggle,
  });

  final AskCortexWebProps props;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final locked = props.busy || props.hasActiveJob;
    final totalSelected = props.selected.length;
    final summaryText = props.isNoteMode
        ? (totalSelected == 0
              ? context.tr('askCortexCurrentNoteIncluded')
              : '${context.tr('askCortexCurrentNoteIncluded')} ${context.tr('askCortexPlusAdditional', {'n': '$totalSelected'})}')
        : context.tr('askCortexSelectedCount', {'n': '$totalSelected'});

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(appPanelRadius),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onToggle,
            borderRadius: BorderRadius.circular(appPanelRadius),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    AppIcon(AppIcons.fileText, size: 17, color: c.icon),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            context.tr(
                              props.isNoteMode
                                  ? 'contentJobSourcesTitle'
                                  : 'askCortexSourcesFilesTitle',
                            ),
                            style: text.labelLarge?.copyWith(
                              color: c.text,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            summaryText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodySmall?.copyWith(
                              color: c.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    AppIcon(
                      expanded ? AppIcons.chevronUp : AppIcons.chevronDown,
                      size: 16,
                      color: c.iconSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (expanded) ...[
            Divider(height: 1, thickness: 1, color: c.border),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
              child: _SourcesInnerSections(props: props, locked: locked),
            ),
          ],
        ],
      ),
    );
  }
}

class _CompactOptionsDisclosure extends StatelessWidget {
  const _CompactOptionsDisclosure({
    required this.props,
    required this.expanded,
    required this.onToggle,
  });

  final AskCortexWebProps props;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(appPanelRadius),
        border: Border.all(color: c.border),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: _OptionsSection(
        props: props,
        expanded: expanded,
        onToggle: onToggle,
        showToggleKey: true,
      ),
    );
  }
}

class _SourcesInnerSections extends StatelessWidget {
  const _SourcesInnerSections({required this.props, required this.locked});

  final AskCortexWebProps props;
  final bool locked;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final noteResourceSet = props.noteResources.toSet();
    final externalEntries = <(int, ContentJobSelectedFile)>[
      for (var i = 0; i < props.selected.length; i++)
        if (!noteResourceSet.contains(props.selected[i]))
          (i, props.selected[i]),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (props.isNoteMode) ...[
          _CurrentNoteSection(noteContext: props.noteContext!),
          const SizedBox(height: 16),
          Divider(height: 1, thickness: 1, color: c.border),
          const SizedBox(height: 14),
        ],
        if (props.isNoteMode && props.noteResources.isNotEmpty) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  context.tr('askCortexNoteResources'),
                  style: text.labelLarge?.copyWith(
                    color: c.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                context.tr('askCortexAvailableCount', {
                  'n': '${props.noteResources.length}',
                }),
                style: text.bodySmall?.copyWith(color: c.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final resource in props.noteResources)
            _NoteResourceRow(
              resource: resource,
              selected: props.selected.contains(resource),
              disabled: locked,
              onToggle: (next) => props.onToggleResource(resource, next),
            ),
          const SizedBox(height: 14),
          Divider(height: 1, thickness: 1, color: c.border),
          const SizedBox(height: 14),
        ],
        Row(
          children: [
            Expanded(
              child: Text(
                context.tr('askCortexAdditionalFiles'),
                style: text.labelLarge?.copyWith(
                  color: c.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Text(
              '${externalEntries.length} / ${ContentJobService.maxSelectedFiles}',
              style: text.bodySmall?.copyWith(color: c.textSecondary),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _UploadDropBox(disabled: locked, onTap: props.onSelectFiles),
        if (externalEntries.isNotEmpty) ...[
          const SizedBox(height: 10),
          if (externalEntries.length > 4)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final (idx, file) in externalEntries)
                      _SelectedExternalFileRow(
                        index: idx,
                        file: file,
                        disabled: locked,
                        onRemove: () => props.onRemoveFile(idx),
                      ),
                  ],
                ),
              ),
            )
          else
            for (final (idx, file) in externalEntries)
              _SelectedExternalFileRow(
                index: idx,
                file: file,
                disabled: locked,
                onRemove: () => props.onRemoveFile(idx),
              ),
        ],
        if (props.hasActiveJob) ...[
          const SizedBox(height: 12),
          _SourcesLockedNotice(),
        ],
      ],
    );
  }
}

class _CurrentNoteSection extends StatelessWidget {
  const _CurrentNoteSection({required this.noteContext});

  final Map<String, Object?> noteContext;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final noteTitle = _resolvedNoteTitle(context, noteContext);
    final rep = '${noteContext['representation'] ?? 'Original'}'.trim();
    final greenInk = c.isDark ? c.selection : c.selectionOutline;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr('askCortexCurrentNoteLabel'),
          style: text.labelSmall?.copyWith(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.6,
            color: c.textSecondary,
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: c.subtle,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.border),
              ),
              alignment: Alignment.center,
              child: AppIcon(AppIcons.fileText, size: 18, color: c.icon),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Tooltip(
                    message: noteTitle,
                    child: Text(
                      noteTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.labelLarge?.copyWith(
                        color: c.text,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '$rep · ${context.tr('askCortexPdfSnapshot')}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall?.copyWith(color: c.textSecondary),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            AppIcon(AppIcons.checkmarkCircle, size: 15, color: greenInk),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                context.tr('askCortexIncludedAuto'),
                style: text.bodySmall?.copyWith(
                  color: greenInk,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          context.tr('noteQuestionScope'),
          style: text.bodySmall?.copyWith(fontSize: 12, color: c.textSecondary),
        ),
      ],
    );
  }
}

class _NoteResourceRow extends StatelessWidget {
  const _NoteResourceRow({
    required this.resource,
    required this.selected,
    required this.disabled,
    required this.onToggle,
  });

  final ContentJobSelectedFile resource;
  final bool selected;
  final bool disabled;
  final ValueChanged<bool> onToggle;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: disabled ? null : () => onToggle(!selected),
        borderRadius: BorderRadius.circular(appRadius),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: Row(
              children: [
                SizedBox(
                  width: 20,
                  height: 20,
                  child: Checkbox(
                    value: selected,
                    onChanged: disabled ? null : (v) => onToggle(v == true),
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                  ),
                ),
                const SizedBox(width: 10),
                AppIcon(
                  _fileIconFor(resource.filename),
                  size: 16,
                  color: c.iconSecondary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Tooltip(
                    message: resource.filename,
                    child: Text(
                      resource.filename,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyMedium?.copyWith(
                        color: disabled ? c.textSecondary : c.text,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _UploadDropBox extends StatelessWidget {
  const _UploadDropBox({required this.disabled, required this.onTap});

  final bool disabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return Semantics(
      button: true,
      enabled: !disabled,
      label: context.tr('contentJobSelectFiles'),
      child: Material(
        key: const Key('content-job-select-files'),
        color: c.subtle,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(appRadius),
          side: BorderSide(color: c.border),
        ),
        child: InkWell(
          onTap: disabled ? null : onTap,
          borderRadius: BorderRadius.circular(appRadius),
          child: Container(
            constraints: const BoxConstraints(minHeight: 108),
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AppIcon(
                  AppIcons.upload,
                  size: 24,
                  color: disabled ? c.iconSecondary : c.icon,
                ),
                const SizedBox(height: 8),
                Text(
                  context.tr('contentJobSelectFiles'),
                  style: text.labelLarge?.copyWith(
                    color: disabled ? c.textSecondary : c.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  context.tr('askCortexUploadTypes'),
                  textAlign: TextAlign.center,
                  style: text.bodySmall?.copyWith(
                    fontSize: 12,
                    color: c.textSecondary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  context.tr('askCortexUploadMax'),
                  textAlign: TextAlign.center,
                  style: text.bodySmall?.copyWith(
                    fontSize: 11.5,
                    color: c.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SelectedExternalFileRow extends StatelessWidget {
  const _SelectedExternalFileRow({
    required this.index,
    required this.file,
    required this.disabled,
    required this.onRemove,
  });

  final int index;
  final ContentJobSelectedFile file;
  final bool disabled;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final bytes = file.size ?? file.bytes?.length ?? 0;

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: c.page,
        borderRadius: BorderRadius.circular(appRadius),
        border: Border.all(color: c.border),
      ),
      child: Row(
        children: [
          AppIcon(
            _fileIconFor(file.filename),
            size: 16,
            color: c.iconSecondary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Tooltip(
                  message: file.filename,
                  child: Text(
                    file.filename,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodyMedium?.copyWith(color: c.text),
                  ),
                ),
                Text(
                  _formatByteSize(bytes),
                  style: text.bodySmall?.copyWith(
                    fontSize: 12,
                    color: c.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          AppIconButton(
            key: Key('content-job-remove-file-$index'),
            icon: AppIcons.close,
            iconSize: 16,
            label: context.tr('contentJobRemoveFile'),
            onPressed: disabled ? null : onRemove,
          ),
        ],
      ),
    );
  }
}

class _OptionsSection extends StatelessWidget {
  const _OptionsSection({
    required this.props,
    required this.expanded,
    required this.onToggle,
    required this.showToggleKey,
  });

  final AskCortexWebProps props;
  final bool expanded;
  final VoidCallback onToggle;
  final bool showToggleKey;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          key: showToggleKey ? const Key('content-job-options-toggle') : null,
          onTap: onToggle,
          borderRadius: BorderRadius.circular(appRadius),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              child: Row(
                children: [
                  AppIcon(AppIcons.position, size: 16, color: c.iconSecondary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      context.tr('contentJobOptionsTitle'),
                      style: text.labelLarge?.copyWith(
                        color: c.text,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  AppIcon(
                    expanded ? AppIcons.chevronUp : AppIcons.chevronDown,
                    size: 16,
                    color: c.iconSecondary,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (expanded)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
            child: Text(
              props.isNoteMode
                  ? context.tr('noteQuestionScope')
                  : context.tr('askCortexFilesSubtitle'),
              style: text.bodySmall?.copyWith(color: c.textSecondary),
            ),
          ),
      ],
    );
  }
}

class _SourcesLockedNotice extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: c.subtle,
        borderRadius: BorderRadius.circular(appRadius),
        border: Border.all(color: c.border),
      ),
      child: Row(
        children: [
          AppIcon(AppIcons.lock, size: 14, color: c.iconSecondary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              context.tr('askCortexSourcesLocked'),
              style: text.bodySmall?.copyWith(color: c.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

class _WorkspacePanel extends StatelessWidget {
  const _WorkspacePanel({required this.props, required this.compactButtons});

  final AskCortexWebProps props;
  final bool compactButtons;

  _AskWorkspacePhase _phase() {
    final ref = props.state.ref;
    final draft = props.state.draft;
    if (props.hasActiveJob ||
        (props.busy && props.status != null && draft == null)) {
      return _AskWorkspacePhase.activeProcessing;
    }
    if (draft != null && !draft.accepted) {
      return _AskWorkspacePhase.answerReady;
    }
    if (draft?.accepted == true || ref?.status == 'result_inserted') {
      return _AskWorkspacePhase.answerInserted;
    }
    if (ref?.status == 'result_discarded') {
      return _AskWorkspacePhase.answerDiscarded;
    }
    if (ref != null && ref.jobId == null) {
      return _AskWorkspacePhase.interruptedUpload;
    }
    return _AskWorkspacePhase.preparing;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final phase = _phase();
    final pad = compactButtons ? 16.0 : 24.0;
    final ref = props.state.ref;
    final showResetInError =
        phase == _AskWorkspacePhase.preparing ||
        phase == _AskWorkspacePhase.answerReady;

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(appPanelRadius),
        border: Border.all(color: c.border),
      ),
      padding: EdgeInsets.all(pad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (props.error != null) ...[
            _ErrorBanner(
              keyText: const Key('content-job-error'),
              clearKey: const Key('content-job-clear-error'),
              resetKey: showResetInError
                  ? const Key('content-job-reset')
                  : null,
              message: props.error!,
              busy: props.busy,
              showReset: ref != null && !props.hasActiveJob && showResetInError,
              onClear: props.onClearError,
              onReset: props.onStartFresh,
            ),
            const SizedBox(height: 16),
          ],
          if (ref?.errorMessage != null && !props.dismissedBackendError) ...[
            _ErrorBanner(
              keyText: const Key('content-job-backend-error'),
              clearKey: const Key('content-job-clear-backend-error'),
              resetKey: const Key('content-job-backend-reset'),
              message:
                  '${context.tr('contentJobBackendError')}: ${ref!.errorMessage}',
              busy: props.busy,
              showReset: !props.hasActiveJob,
              onClear: props.onDismissBackendError,
              onReset: props.onStartFresh,
            ),
            const SizedBox(height: 16),
          ],
          if (ref?.inputCleanupPending == true) ...[
            _CleanupPendingBanner(props: props),
            const SizedBox(height: 16),
          ],
          if (props.busy && phase != _AskWorkspacePhase.activeProcessing) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                minHeight: 4,
                backgroundColor: c.subtle,
                color: c.selection,
              ),
            ),
            const SizedBox(height: 14),
          ],
          switch (phase) {
            _AskWorkspacePhase.activeProcessing => _StateActiveProcessing(
              props: props,
              compactButtons: compactButtons,
            ),
            _AskWorkspacePhase.interruptedUpload => _StateInterruptedUpload(
              props: props,
              compactButtons: compactButtons,
            ),
            _AskWorkspacePhase.answerReady => _StateAnswerReady(
              props: props,
              draft: props.state.draft!,
              compactButtons: compactButtons,
            ),
            _AskWorkspacePhase.answerInserted => _StateHandledCompletion(
              props: props,
              discarded: false,
              compactButtons: compactButtons,
            ),
            _AskWorkspacePhase.answerDiscarded => _StateHandledCompletion(
              props: props,
              discarded: true,
              compactButtons: compactButtons,
            ),
            _AskWorkspacePhase.preparing => _StatePreparing(
              props: props,
              compactButtons: compactButtons,
            ),
          },
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({
    required this.keyText,
    required this.clearKey,
    required this.resetKey,
    required this.message,
    required this.busy,
    required this.showReset,
    required this.onClear,
    required this.onReset,
  });

  final Key keyText;
  final Key clearKey;
  final Key? resetKey;
  final String message;
  final bool busy;
  final bool showReset;
  final VoidCallback onClear;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.subtle,
        borderRadius: BorderRadius.circular(appRadius),
        border: Border.all(color: c.danger),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppIcon(AppIcons.alertDiamond, size: 18, color: c.danger),
              const SizedBox(width: 10),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    message,
                    key: keyText,
                    style: text.bodyMedium?.copyWith(color: c.text),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              TextButton(
                key: clearKey,
                onPressed: onClear,
                child: Text(context.tr('contentJobClearError')),
              ),
              if (showReset && resetKey != null)
                OutlinedButton(
                  key: resetKey,
                  onPressed: busy ? null : onReset,
                  child: Text(context.tr('contentJobStartFresh')),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CleanupPendingBanner extends StatelessWidget {
  const _CleanupPendingBanner({required this.props});

  final AskCortexWebProps props;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.subtle,
        borderRadius: BorderRadius.circular(appRadius),
        border: Border.all(color: c.warning),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppIcon(AppIcons.alertTriangle, size: 18, color: c.warning),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  context.tr('contentJobCleanupPending'),
                  key: const Key('content-job-cleanup-pending'),
                  style: text.bodyMedium?.copyWith(color: c.text),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                key: const Key('content-job-cleanup-retry'),
                onPressed: props.busy ? null : props.onRetryCleanup,
                child: Text(context.tr('contentJobCleanupRetry')),
              ),
              TextButton(
                key: const Key('content-job-cleanup-dismiss'),
                onPressed: props.busy ? null : props.onDismissCleanup,
                child: Text(context.tr('contentJobCleanupDismiss')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StateActiveProcessing extends StatelessWidget {
  const _StateActiveProcessing({
    required this.props,
    required this.compactButtons,
  });

  final AskCortexWebProps props;
  final bool compactButtons;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final statusText = props.status ?? props.state.ref?.status ?? '';
    final question = props.questionController.text.trim().isNotEmpty
        ? props.questionController.text.trim()
        : (props.restoredQuestion ?? '');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: c.isDark ? c.selection : c.selectionOutline,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                context.tr('askCortexProcessingTitle'),
                style: text.titleMedium?.copyWith(
                  fontSize: 19,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
            ),
            if (statusText.isNotEmpty) ...[
              const SizedBox(width: 10),
              Flexible(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    '${context.tr('contentJobStatus')}: $statusText',
                    key: const Key('content-job-progress'),
                    textAlign: TextAlign.end,
                    style: text.bodySmall?.copyWith(color: c.textSecondary),
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 14),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LinearProgressIndicator(
            minHeight: 5,
            backgroundColor: c.subtle,
            color: c.selection,
          ),
        ),
        if (props.isNoteMode && question.isNotEmpty) ...[
          const SizedBox(height: 18),
          _RecessedQuestionBlock(question: question),
        ],
        const SizedBox(height: 16),
        _SourcesLockedNotice(),
        const SizedBox(height: 16),
        Divider(height: 1, thickness: 1, color: c.border),
        const SizedBox(height: 16),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          alignment: WrapAlignment.end,
          children: [
            OutlinedButton(
              key: const Key('content-job-resume'),
              onPressed: props.busy ? null : props.onResume,
              style: _secondaryOutlineStyle(context, compactButtons),
              child: Text(context.tr('contentJobResume')),
            ),
            OutlinedButton(
              key: const Key('content-job-cancel'),
              onPressed: props.ownerScopeCurrent ? props.onCancel : null,
              style: _dangerOutlineStyle(context, compactButtons),
              child: Text(context.tr('contentJobCancel')),
            ),
          ],
        ),
      ],
    );
  }
}

class _StateInterruptedUpload extends StatelessWidget {
  const _StateInterruptedUpload({
    required this.props,
    required this.compactButtons,
  });

  final AskCortexWebProps props;
  final bool compactButtons;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: c.subtle,
            borderRadius: BorderRadius.circular(appRadius),
            border: Border.all(color: c.warning),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  AppIcon(AppIcons.alertTriangle, size: 18, color: c.warning),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      context.tr('askCortexInterruptedTitle'),
                      style: text.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: c.text,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                context.tr('askCortexInterruptedBody'),
                style: text.bodyMedium?.copyWith(color: c.text),
              ),
              if (props.needsPendingReplace) ...[
                const SizedBox(height: 6),
                Text(
                  context.tr('askCortexInterruptedReplaceHint'),
                  style: text.bodySmall?.copyWith(color: c.textSecondary),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 18),
        _ComposerFields(props: props, compactButtons: compactButtons),
        const SizedBox(height: 16),
        Divider(height: 1, thickness: 1, color: c.border),
        const SizedBox(height: 14),
        if (compactButtons) ...[
          _PrimaryGreenButton(
            buttonKey: const Key('content-job-start'),
            label: context.tr('contentJobContinueUpload'),
            onPressed: props.busy || !props.canStart ? null : props.onStart,
            fullWidth: true,
            height: 46,
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              key: const Key('content-job-reset'),
              onPressed: props.busy ? null : props.onStartFresh,
              style: _secondaryOutlineStyle(context, true),
              child: Text(context.tr('contentJobStartFresh')),
            ),
          ),
        ] else
          Row(
            children: [
              OutlinedButton(
                key: const Key('content-job-reset'),
                onPressed: props.busy ? null : props.onStartFresh,
                style: _secondaryOutlineStyle(context, false),
                child: Text(context.tr('contentJobStartFresh')),
              ),
              const Spacer(),
              _PrimaryGreenButton(
                buttonKey: const Key('content-job-start'),
                label: context.tr('contentJobContinueUpload'),
                onPressed: props.busy || !props.canStart ? null : props.onStart,
              ),
            ],
          ),
      ],
    );
  }
}

class _StateAnswerReady extends StatelessWidget {
  const _StateAnswerReady({
    required this.props,
    required this.draft,
    required this.compactButtons,
  });

  final AskCortexWebProps props;
  final ContentJobDraft draft;
  final bool compactButtons;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final question = props.restoredQuestion?.trim().isNotEmpty == true
        ? props.restoredQuestion!.trim()
        : props.questionController.text.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            AppIcon(AppIcons.chat, size: 18, color: c.icon),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                context.tr(
                  props.isNoteMode
                      ? 'askCortexAnswerHeading'
                      : 'contentJobResultTitle',
                ),
                style: text.titleMedium?.copyWith(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              context.tr('askCortexPrivateDraft'),
              style: text.bodySmall?.copyWith(color: c.textSecondary),
            ),
          ],
        ),
        if (props.isNoteMode && question.isNotEmpty) ...[
          const SizedBox(height: 16),
          _RecessedQuestionBlock(question: question),
        ],
        const SizedBox(height: 18),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: SelectableText(
              draft.extractedText,
              key: const Key('content-job-result'),
              style: text.bodyLarge?.copyWith(
                fontSize: 15.5,
                height: 1.6,
                color: c.text,
              ),
            ),
          ),
        ),
        const SizedBox(height: 20),
        Divider(height: 1, thickness: 1, color: c.border),
        const SizedBox(height: 16),
        if (compactButtons) ...[
          if (props.allowInsertion) ...[
            _PrimaryGreenButton(
              buttonKey: const Key('content-job-insert'),
              label: context.tr('askCortexInsertIntoNote'),
              onPressed: props.busy ? null : () => props.onInsert(draft),
              fullWidth: true,
              height: 46,
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    key: const Key('content-job-copy'),
                    onPressed: () => props.onCopy(draft),
                    style: _secondaryOutlineStyle(context, true),
                    child: Text(context.tr('contentJobCopy')),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton(
                    key: const Key('content-job-discard'),
                    onPressed: props.busy ? null : () => props.onDiscard(draft),
                    style: _dangerOutlineStyle(context, true),
                    child: Text(context.tr('contentJobDiscard')),
                  ),
                ),
              ],
            ),
          ] else ...[
            _PrimaryGreenButton(
              buttonKey: const Key('content-job-copy'),
              label: context.tr('contentJobCopy'),
              onPressed: () => props.onCopy(draft),
              fullWidth: true,
              height: 46,
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                key: const Key('content-job-discard'),
                onPressed: props.busy ? null : () => props.onDiscard(draft),
                style: _dangerOutlineStyle(context, true),
                child: Text(context.tr('contentJobDiscard')),
              ),
            ),
          ],
        ] else
          Row(
            children: [
              TextButton(
                key: const Key('content-job-discard'),
                onPressed: props.busy ? null : () => props.onDiscard(draft),
                style: TextButton.styleFrom(
                  foregroundColor: c.danger,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                ),
                child: Text(context.tr('contentJobDiscard')),
              ),
              const Spacer(),
              if (props.allowInsertion) ...[
                OutlinedButton(
                  key: const Key('content-job-copy'),
                  onPressed: () => props.onCopy(draft),
                  style: _secondaryOutlineStyle(context, false),
                  child: Text(context.tr('contentJobCopy')),
                ),
                const SizedBox(width: 10),
                _PrimaryGreenButton(
                  buttonKey: const Key('content-job-insert'),
                  label: context.tr('askCortexInsertIntoNote'),
                  onPressed: props.busy ? null : () => props.onInsert(draft),
                ),
              ] else
                _PrimaryGreenButton(
                  buttonKey: const Key('content-job-copy'),
                  label: context.tr('contentJobCopy'),
                  onPressed: () => props.onCopy(draft),
                ),
            ],
          ),
      ],
    );
  }
}

class _StateHandledCompletion extends StatelessWidget {
  const _StateHandledCompletion({
    required this.props,
    required this.discarded,
    required this.compactButtons,
  });

  final AskCortexWebProps props;
  final bool discarded;
  final bool compactButtons;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final rawTitle = '${props.noteContext?['title'] ?? ''}'.trim();
    final noteTitle = rawTitle.isEmpty ? context.tr('untitledNote') : rawTitle;
    final greenBg = c.isDark
        ? const Color(0xFF17290D)
        : const Color(0xFFEBF9DE);
    final greenBorder = c.isDark
        ? const Color(0xFF3A6C17)
        : const Color(0xFF9ED876);
    final greenInk = c.isDark ? c.selection : c.selectionOutline;

    final heading = context.tr(
      discarded ? 'askCortexDiscardedHeading' : 'askCortexInsertedHeading',
    );
    final body = discarded
        ? context.tr('askCortexDiscardedBody')
        : (props.isNoteMode
              ? context.tr('askCortexInsertedToNote', {'title': noteTitle})
              : context.tr('askCortexInsertedGeneric'));

    return Padding(
      padding: EdgeInsets.symmetric(vertical: compactButtons ? 18 : 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 60,
            height: 60,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: discarded ? c.subtle : greenBg,
              border: Border.all(color: discarded ? c.border : greenBorder),
            ),
            alignment: Alignment.center,
            child: AppIcon(
              discarded ? AppIcons.infoCircle : AppIcons.checkmarkCircle,
              size: 30,
              color: discarded ? c.iconSecondary : greenInk,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            heading,
            textAlign: TextAlign.center,
            style: text.titleLarge?.copyWith(
              fontSize: 22,
              fontWeight: FontWeight.w600,
              color: c.text,
            ),
          ),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Text(
              body,
              textAlign: TextAlign.center,
              style: text.bodyMedium?.copyWith(color: c.textSecondary),
            ),
          ),
          const SizedBox(height: 22),
          if (compactButtons) ...[
            _PrimaryGreenButton(
              buttonKey: const Key('content-job-reset'),
              icon: AppIcons.add,
              label: context.tr('contentJobStartFresh'),
              onPressed: props.busy ? null : props.onStartFresh,
              fullWidth: true,
              height: 46,
            ),
            if (props.isNoteMode) ...[
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: const Key('content-job-back-to-note'),
                  onPressed: props.onBack,
                  style: _secondaryOutlineStyle(context, true),
                  icon: AppIcon(AppIcons.chevronLeft, size: 16, color: c.icon),
                  label: Text(context.tr('contentJobBackToNote')),
                ),
              ),
            ],
          ] else
            Wrap(
              spacing: 12,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                if (props.isNoteMode)
                  OutlinedButton.icon(
                    key: const Key('content-job-back-to-note'),
                    onPressed: props.onBack,
                    style: _secondaryOutlineStyle(context, false),
                    icon: AppIcon(
                      AppIcons.chevronLeft,
                      size: 16,
                      color: c.icon,
                    ),
                    label: Text(context.tr('contentJobBackToNote')),
                  ),
                _PrimaryGreenButton(
                  buttonKey: const Key('content-job-reset'),
                  icon: AppIcons.add,
                  label: context.tr('contentJobStartFresh'),
                  onPressed: props.busy ? null : props.onStartFresh,
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _StatePreparing extends StatelessWidget {
  const _StatePreparing({required this.props, required this.compactButtons});

  final AskCortexWebProps props;
  final bool compactButtons;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;

    if (!props.isNoteMode) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          DropdownButtonFormField<ContentJobKind>(
            key: const Key('content-job-kind'),
            initialValue: props.kind,
            icon: AppIcon(
              AppIcons.chevronDown,
              size: 18,
              color: c.iconSecondary,
            ),
            decoration: InputDecoration(
              labelText: context.tr('contentJobKind'),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(appRadius),
              ),
            ),
            items: [
              for (final kind in ContentJobKind.values)
                DropdownMenuItem(
                  value: kind,
                  child: Text(
                    context.tr(
                      kind == ContentJobKind.extraction
                          ? 'contentJobExtraction'
                          : 'contentJobStudyNotes',
                    ),
                  ),
                ),
            ],
            onChanged: props.busy
                ? null
                : (v) {
                    if (v != null) props.onKindChanged(v);
                  },
          ),
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
            decoration: BoxDecoration(
              color: c.subtle,
              borderRadius: BorderRadius.circular(appRadius),
              border: Border.all(color: c.border),
            ),
            child: Column(
              children: [
                AppIcon(AppIcons.fileText, size: 28, color: c.iconSecondary),
                const SizedBox(height: 10),
                Text(
                  context.tr('askCortexFilesEmptyTitle'),
                  textAlign: TextAlign.center,
                  style: text.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  context.tr('askCortexFilesEmptyBody'),
                  textAlign: TextAlign.center,
                  style: text.bodySmall?.copyWith(color: c.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Divider(height: 1, thickness: 1, color: c.border),
          const SizedBox(height: 14),
          Align(
            alignment: compactButtons
                ? AlignmentDirectional.center
                : AlignmentDirectional.centerEnd,
            child: _PrimaryGreenButton(
              buttonKey: const Key('content-job-start'),
              label: context.tr('askCortexProcessingFiles'),
              onPressed: props.busy || !props.canStart ? null : props.onStart,
              fullWidth: compactButtons,
              height: compactButtons ? 46 : 42,
            ),
          ),
        ],
      );
    }

    final needsConsentHint =
        props.questionController.text.trim().isNotEmpty && !props.consent;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(vertical: compactButtons ? 4 : 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppIcon(
                AppIcons.chat,
                size: compactButtons ? 28 : 36,
                color: c.iconSecondary,
              ),
              SizedBox(height: compactButtons ? 8 : 12),
              Text(
                context.tr('askCortexIntroTitle'),
                textAlign: TextAlign.center,
                style: text.titleLarge?.copyWith(
                  fontSize: compactButtons ? 19 : 21,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              SizedBox(height: compactButtons ? 4 : 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Text(
                  context.tr('askCortexIntroBody'),
                  textAlign: TextAlign.center,
                  style: text.bodyMedium?.copyWith(color: c.textSecondary),
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: compactButtons ? 6 : 8),
        Divider(height: 1, thickness: 1, color: c.border),
        SizedBox(height: compactButtons ? 10 : 16),
        _ComposerFields(props: props, compactButtons: compactButtons),
        SizedBox(height: compactButtons ? 12 : 16),
        if (compactButtons) ...[
          if (needsConsentHint) ...[
            Text(
              context.tr('askCortexConsentRequired'),
              style: text.bodySmall?.copyWith(color: c.textSecondary),
            ),
            const SizedBox(height: 8),
          ],
          _PrimaryGreenButton(
            buttonKey: const Key('content-job-start'),
            label: context.tr('askCortexSend'),
            onPressed: props.busy || !props.canStart ? null : props.onStart,
            fullWidth: true,
            height: 46,
          ),
        ] else
          Row(
            children: [
              Expanded(
                child: needsConsentHint
                    ? Text(
                        context.tr('askCortexConsentRequired'),
                        style: text.bodySmall?.copyWith(color: c.textSecondary),
                      )
                    : const SizedBox.shrink(),
              ),
              _PrimaryGreenButton(
                buttonKey: const Key('content-job-start'),
                label: context.tr('askCortexSend'),
                onPressed: props.busy || !props.canStart ? null : props.onStart,
              ),
            ],
          ),
      ],
    );
  }
}

class _ComposerFields extends StatelessWidget {
  const _ComposerFields({required this.props, required this.compactButtons});

  final AskCortexWebProps props;
  final bool compactButtons;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    if (!props.isNoteMode) {
      return DropdownButtonFormField<ContentJobKind>(
        key: const Key('content-job-kind'),
        initialValue: props.kind,
        icon: AppIcon(AppIcons.chevronDown, size: 18, color: c.iconSecondary),
        decoration: InputDecoration(
          labelText: context.tr('contentJobKind'),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(appRadius),
          ),
        ),
        items: [
          for (final kind in ContentJobKind.values)
            DropdownMenuItem(
              value: kind,
              child: Text(
                context.tr(
                  kind == ContentJobKind.extraction
                      ? 'contentJobExtraction'
                      : 'contentJobStudyNotes',
                ),
              ),
            ),
        ],
        onChanged: props.busy
            ? null
            : (v) {
                if (v != null) props.onKindChanged(v);
              },
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          key: const Key('note-question'),
          controller: props.questionController,
          enabled: !props.busy,
          minLines: compactButtons ? 2 : 3,
          maxLines: 6,
          decoration: InputDecoration(
            labelText: context.tr('noteQuestion'),
            alignLabelWithHint: true,
            filled: true,
            fillColor: c.page,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(appRadius),
              borderSide: BorderSide(color: c.border),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(appRadius),
              borderSide: BorderSide(color: c.border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(appRadius),
              borderSide: BorderSide(
                color: c.isDark ? c.selection : c.selectionOutline,
                width: 1.5,
              ),
            ),
          ),
          onChanged: (_) => props.onQuestionChanged(),
        ),
        const SizedBox(height: 12),
        Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: props.busy
                ? null
                : () => props.onConsentChanged(!props.consent),
            borderRadius: BorderRadius.circular(appRadius),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 2,
                vertical: compactButtons ? 8 : 6,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: Checkbox(
                        key: const Key('note-question-consent'),
                        value: props.consent,
                        onChanged: props.busy
                            ? null
                            : (v) => props.onConsentChanged(v == true),
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.tr('askCortexConsentLabel'),
                          style: text.bodyMedium?.copyWith(
                            color: c.text,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          context.tr('askCortexConsentDetail'),
                          style: text.bodySmall?.copyWith(
                            color: c.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _RecessedQuestionBlock extends StatelessWidget {
  const _RecessedQuestionBlock({required this.question});

  final String question;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.subtle,
        borderRadius: BorderRadius.circular(appRadius),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.tr('askCortexYourQuestionLabel'),
            style: text.labelSmall?.copyWith(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.6,
              color: c.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          Text(question, style: text.bodyMedium?.copyWith(color: c.text)),
        ],
      ),
    );
  }
}

class _PrimaryGreenButton extends StatelessWidget {
  const _PrimaryGreenButton({
    required this.buttonKey,
    required this.label,
    required this.onPressed,
    this.icon,
    this.fullWidth = false,
    this.height = 42,
  });

  final Key buttonKey;
  final String label;
  final VoidCallback? onPressed;
  final AppIconData? icon;
  final bool fullWidth;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final enabled = onPressed != null;
    final style = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(
        Size(fullWidth ? double.infinity : 0, height),
      ),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 18, vertical: 10),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(appRadius)),
      ),
      backgroundColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.disabled) ? c.subtle : c.selection,
      ),
      foregroundColor: WidgetStateProperty.resolveWith(
        (s) =>
            s.contains(WidgetState.disabled) ? c.textSecondary : c.onSelection,
      ),
      side: WidgetStateProperty.resolveWith((s) {
        if (s.contains(WidgetState.disabled)) {
          return BorderSide(color: c.border);
        }
        return c.isDark
            ? BorderSide.none
            : BorderSide(color: c.selectionOutline);
      }),
      textStyle: WidgetStatePropertyAll(
        text.labelLarge?.copyWith(fontWeight: FontWeight.w700),
      ),
    );

    final child = icon == null
        ? Text(label)
        : Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AppIcon(
                icon!,
                size: 16,
                color: enabled ? c.onSelection : c.textSecondary,
              ),
              const SizedBox(width: 8),
              Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
            ],
          );

    final button = FilledButton(
      key: buttonKey,
      onPressed: onPressed,
      style: style,
      child: child,
    );
    return fullWidth ? SizedBox(width: double.infinity, child: button) : button;
  }
}

ButtonStyle _secondaryOutlineStyle(BuildContext context, bool compact) {
  final c = context.colors;
  return OutlinedButton.styleFrom(
    foregroundColor: c.text,
    minimumSize: Size(0, compact ? 44 : 40),
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
    side: BorderSide(color: c.border),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(appRadius),
    ),
  );
}

ButtonStyle _dangerOutlineStyle(BuildContext context, bool compact) {
  final c = context.colors;
  return OutlinedButton.styleFrom(
    foregroundColor: c.danger,
    minimumSize: Size(0, compact ? 44 : 40),
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
    side: BorderSide(color: c.danger),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(appRadius),
    ),
  );
}

String _resolvedNoteTitle(
  BuildContext context,
  Map<String, Object?>? noteContext,
) {
  final raw = '${noteContext?['title'] ?? ''}'.trim();
  return raw.isEmpty ? context.tr('untitledNote') : raw;
}

AppIconData _fileIconFor(String filename) {
  final ext = filename.split('.').last.toLowerCase();
  return switch (ext) {
    'png' || 'jpg' || 'jpeg' || 'webp' || 'gif' => AppIcons.image,
    'mp4' || 'mov' || 'webm' => AppIcons.video,
    'pdf' || 'txt' || 'csv' => AppIcons.fileText,
    _ => AppIcons.file,
  };
}

String _formatByteSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}
