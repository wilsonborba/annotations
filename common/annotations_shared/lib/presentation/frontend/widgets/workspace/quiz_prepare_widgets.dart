import 'package:flutter/material.dart';

import '../../../../domain/models/local_note.dart';
import '../../../../domain/services/prepared_certification_service.dart';
import '../../components/controls.dart';
import '../../components/icons.dart';
import '../../components/scope.dart';
import '../../components/theme.dart';
import '../../components/tokens.dart';

/// A selectable source option for preparing a Certifications study.
final class QuizSourceOption {
  final String id;
  final String label;
  final PreparedCertificationSource? source;
  final String? fileId;
  final LocalAttachment? attachment;

  const QuizSourceOption({
    required this.id,
    required this.label,
    this.source,
    this.fileId,
    this.attachment,
  });
}

/// Pre-resolved localized strings for [QuizSourceSelectorDialog] so the dialog
/// never depends on [AppScope] sitting above the root [Navigator].
final class QuizSourceDialogStrings {
  final String title;
  final String currentNoteLabel;
  final String sourcesLabel;
  final String studyTitleLabel;
  final String languageLabel;
  final String countLabel;
  final String cancelLabel;
  final String continueLabel;

  const QuizSourceDialogStrings({
    required this.title,
    required this.currentNoteLabel,
    required this.sourcesLabel,
    required this.studyTitleLabel,
    required this.languageLabel,
    required this.countLabel,
    required this.cancelLabel,
    required this.continueLabel,
  });

  factory QuizSourceDialogStrings.of(BuildContext context) =>
      QuizSourceDialogStrings(
        title: context.tr('prepareQuiz'),
        currentNoteLabel: context.tr('quizCurrentNoteLabel'),
        sourcesLabel: context.tr('quizSources'),
        studyTitleLabel: context.tr('quizTitle'),
        languageLabel: context.tr('quizLanguage'),
        countLabel: context.tr('quizQuestionCount'),
        cancelLabel: context.tr('cancel'),
        continueLabel: context.tr('quizBrowserContinue'),
      );
}

/// Pre-resolved localized strings for [QuizHandoffDialog].
final class QuizHandoffStrings {
  final String preparingTitle;
  final String openingTitle;
  final String waitNote;
  final String concludedTitle;
  final String concludedBody;
  final String openCta;
  final String openingCta;
  final String errorTitle;
  final String closeLabel;

  const QuizHandoffStrings({
    required this.preparingTitle,
    required this.openingTitle,
    required this.waitNote,
    required this.concludedTitle,
    required this.concludedBody,
    required this.openCta,
    required this.openingCta,
    required this.errorTitle,
    required this.closeLabel,
  });

  factory QuizHandoffStrings.of(BuildContext context) => QuizHandoffStrings(
    preparingTitle: context.tr('quizDialogPreparingTitle'),
    openingTitle: context.tr('quizDialogOpeningTitle'),
    waitNote: context.tr('quizDialogWaitNote'),
    concludedTitle: context.tr('quizDialogConcludedTitle'),
    concludedBody: context.tr('quizDialogConcludedBody'),
    openCta: context.tr('quizDialogOpenCta'),
    openingCta: context.tr('quizDialogOpeningCta'),
    errorTitle: context.tr('quizDialogErrorTitle'),
    closeLabel: context.tr('close'),
  );
}

/// Phase of the modal quiz preparation and handoff dialog.
enum QuizHandoffPhase { preparing, concluded, error }

/// Mutable state controller for [QuizHandoffDialog].
class QuizHandoffController extends ChangeNotifier {
  QuizHandoffPhase _phase;
  String _stageText;
  String _studyTitle;
  String _errorText;
  bool _opening = false;
  bool _disposed = false;
  final bool isContinue;

  QuizHandoffController({
    required this.isContinue,
    required String initialStage,
    String studyTitle = '',
  }) : _phase = QuizHandoffPhase.preparing,
       _stageText = initialStage,
       _studyTitle = studyTitle,
       _errorText = '';

  QuizHandoffPhase get phase => _phase;
  String get stageText => _stageText;
  String get studyTitle => _studyTitle;
  String get errorText => _errorText;
  bool get opening => _opening;

  void setStage(String stage) {
    if (_disposed) return;
    _phase = QuizHandoffPhase.preparing;
    _stageText = stage;
    notifyListeners();
  }

  void setConcluded({required String studyTitle, String stageText = ''}) {
    if (_disposed) return;
    _phase = QuizHandoffPhase.concluded;
    _studyTitle = studyTitle;
    if (stageText.isNotEmpty) _stageText = stageText;
    _opening = false;
    notifyListeners();
  }

  void setError(String message) {
    if (_disposed) return;
    _phase = QuizHandoffPhase.error;
    _errorText = message;
    _opening = false;
    notifyListeners();
  }

  void setOpening(bool value) {
    if (_disposed) return;
    _opening = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Toolbar action button for preparing or continuing a quiz, with an active
/// animated loading state while preparation or study checks run.
class QuizPrepareToolbarButton extends StatelessWidget {
  final bool compact;
  final bool busy;
  final bool animateSpinner;
  final bool isContinue;
  final VoidCallback? onPressed;

  const QuizPrepareToolbarButton({
    super.key,
    required this.compact,
    required this.busy,
    this.animateSpinner = true,
    required this.isContinue,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final idleLabel = isContinue
        ? context.tr('continueQuiz')
        : context.tr('prepareQuiz');
    final spinnerColor = c.isDark ? c.selection : c.selectionOutline;

    if (compact) {
      if (!busy) {
        return AppIconButton(
          icon: AppIcons.education,
          label: idleLabel,
          onPressed: onPressed,
        );
      }
      return Semantics(
        label: context.tr('quizPreparingShort'),
        button: true,
        enabled: false,
        excludeSemantics: true,
        child: Container(
          width: 36,
          height: 36,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: c.subtle,
            borderRadius: BorderRadius.circular(appRadius),
            border: Border.all(color: c.selectionOutline),
          ),
          child: animateSpinner
              ? SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: spinnerColor,
                  ),
                )
              : AppIcon(AppIcons.education, size: 18, color: c.iconSecondary),
        ),
      );
    }

    if (!busy) {
      return AppButton.primary(label: idleLabel, onPressed: onPressed);
    }

    return FilledButton(
      onPressed: null,
      style: ButtonStyle(
        minimumSize: const WidgetStatePropertyAll(Size(40, 40)),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        ),
        elevation: const WidgetStatePropertyAll(0),
        backgroundColor: WidgetStatePropertyAll(c.subtle),
        foregroundColor: WidgetStatePropertyAll(c.text),
        side: WidgetStatePropertyAll(BorderSide(color: c.selectionOutline)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(appRadius),
          ),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (animateSpinner) ...[
            SizedBox(
              width: 15,
              height: 15,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: spinnerColor,
              ),
            ),
            const SizedBox(width: 8),
          ],
          Text(
            context.tr('quizPreparingShort'),
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: c.text,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// Modal source and study configuration dialog matching the Ask Cortex UI kit.
class QuizSourceSelectorDialog extends StatefulWidget {
  final String noteTitle;
  final String representationLabel;
  final String initialStudyTitle;
  final String sourceLimitMessage;
  final List<QuizSourceOption> options;
  final QuizSourceDialogStrings strings;

  const QuizSourceSelectorDialog({
    super.key,
    required this.noteTitle,
    required this.representationLabel,
    required this.initialStudyTitle,
    required this.sourceLimitMessage,
    required this.options,
    required this.strings,
  });

  @override
  State<QuizSourceSelectorDialog> createState() =>
      _QuizSourceSelectorDialogState();
}

class _QuizSourceSelectorDialogState extends State<QuizSourceSelectorDialog> {
  final Set<String> _selected = <String>{};
  late final TextEditingController _titleController = TextEditingController(
    text: widget.initialStudyTitle,
  );
  String _language = 'en';
  int _count = 10;

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  void _toggleOption(String id, bool next) {
    setState(() {
      if (next) {
        _selected.add(id);
      } else {
        _selected.remove(id);
      }
    });
  }

  void _confirm() {
    if (_selected.isEmpty) return;
    Navigator.of(context).pop((
      title: _titleController.text.trim().isEmpty
          ? 'Study'
          : _titleController.text.trim(),
      config: PreparedCertificationConfig(language: _language, count: _count),
      sources: [
        for (final option in widget.options)
          if (_selected.contains(option.id)) option,
      ],
    ));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final s = widget.strings;
    final screen = MediaQuery.sizeOf(context);
    final compact = screen.width < 460;
    final selectedBg = c.isDark
        ? const Color(0xFF17290D)
        : const Color(0xFFEBF9DE);
    final selectedBorder = c.isDark
        ? const Color(0xFF3A6C17)
        : c.selectionOutline;

    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shadowColor: Colors.transparent,
      insetPadding: EdgeInsets.symmetric(
        horizontal: compact ? 12 : 24,
        vertical: 20,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 520,
          maxHeight: screen.height * 0.86,
        ),
        child: Container(
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(appPanelRadius),
            border: Border.all(color: c.border),
            boxShadow: appPanelShadow(c),
          ),
          padding: EdgeInsets.all(compact ? 16 : 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: c.subtle,
                      borderRadius: BorderRadius.circular(appRadius),
                      border: Border.all(color: c.border),
                    ),
                    alignment: Alignment.center,
                    child: AppIcon(AppIcons.education, size: 18, color: c.icon),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.title,
                          style: text.titleMedium?.copyWith(
                            color: c.text,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${s.currentNoteLabel}: '
                          '${widget.noteTitle} · ${widget.representationLabel}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodySmall?.copyWith(
                            color: c.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Divider(height: 1, color: c.border),
              const SizedBox(height: 14),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        s.sourcesLabel,
                        style: text.labelLarge?.copyWith(
                          color: c.text,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        widget.sourceLimitMessage,
                        style: text.bodySmall?.copyWith(color: c.textSecondary),
                      ),
                      const SizedBox(height: 10),
                      for (final option in widget.options) ...[
                        _SourceCheckRow(
                          option: option,
                          checked: _selected.contains(option.id),
                          selectedBg: selectedBg,
                          selectedBorder: selectedBorder,
                          onChanged: (v) => _toggleOption(option.id, v),
                        ),
                        const SizedBox(height: 8),
                      ],
                      const SizedBox(height: 8),
                      TextField(
                        key: const Key('quiz-study-title'),
                        controller: _titleController,
                        style: text.bodyMedium?.copyWith(color: c.text),
                        decoration: _fieldDecoration(
                          context,
                          s.studyTitleLabel,
                        ),
                      ),
                      const SizedBox(height: 12),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final languageField = DropdownButtonFormField<String>(
                            key: const Key('quiz-language'),
                            initialValue: _language,
                            isExpanded: true,
                            dropdownColor: c.surface,
                            icon: AppIcon(
                              AppIcons.chevronDown,
                              size: 16,
                              color: c.iconSecondary,
                            ),
                            decoration: _fieldDecoration(
                              context,
                              s.languageLabel,
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: 'en',
                                child: Text(
                                  'English',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              DropdownMenuItem(
                                value: 'pt-BR',
                                child: Text(
                                  'Português (Brasil)',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              DropdownMenuItem(
                                value: 'th',
                                child: Text(
                                  'ไทย',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                            onChanged: (value) =>
                                setState(() => _language = value ?? 'en'),
                          );
                          final countField = DropdownButtonFormField<int>(
                            key: const Key('quiz-count'),
                            initialValue: _count,
                            isExpanded: true,
                            dropdownColor: c.surface,
                            icon: AppIcon(
                              AppIcons.chevronDown,
                              size: 16,
                              color: c.iconSecondary,
                            ),
                            decoration: _fieldDecoration(context, s.countLabel),
                            items: [
                              for (var value = 1; value <= 20; value++)
                                DropdownMenuItem(
                                  value: value,
                                  child: Text('$value'),
                                ),
                            ],
                            onChanged: (value) =>
                                setState(() => _count = value ?? 10),
                          );
                          if (constraints.maxWidth >= 420) {
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(flex: 3, child: languageField),
                                const SizedBox(width: 12),
                                Expanded(flex: 2, child: countField),
                              ],
                            );
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              languageField,
                              const SizedBox(height: 12),
                              countField,
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Divider(height: 1, color: c.border),
              const SizedBox(height: 14),
              LayoutBuilder(
                builder: (context, constraints) {
                  final cancelBtn = OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(),
                    style: _secondaryOutlineStyle(context),
                    child: Text(s.cancelLabel),
                  );
                  final continueBtn = _GreenPrimaryButton(
                    buttonKey: const Key('quiz-source-confirm'),
                    label: s.continueLabel,
                    onPressed: _selected.isEmpty ? null : _confirm,
                    fullWidth: constraints.maxWidth < 360,
                  );
                  if (constraints.maxWidth < 360) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        continueBtn,
                        const SizedBox(height: 8),
                        cancelBtn,
                      ],
                    );
                  }
                  return Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      cancelBtn,
                      const SizedBox(width: 10),
                      Flexible(child: continueBtn),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SourceCheckRow extends StatelessWidget {
  final QuizSourceOption option;
  final bool checked;
  final Color selectedBg;
  final Color selectedBorder;
  final ValueChanged<bool> onChanged;

  const _SourceCheckRow({
    required this.option,
    required this.checked,
    required this.selectedBg,
    required this.selectedBorder,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final iconData = option.source != null
        ? AppIcons.fileText
        : _attachmentIcon(option.attachment?.name ?? option.label);
    final sizeBytes = option.attachment?.size;

    return Tooltip(
      message: option.label,
      excludeFromSemantics: true,
      waitDuration: const Duration(milliseconds: 500),
      child: Material(
        color: checked ? selectedBg : c.subtle,
        borderRadius: BorderRadius.circular(appRadius),
        child: InkWell(
          onTap: () => onChanged(!checked),
          borderRadius: BorderRadius.circular(appRadius),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(appRadius),
              border: Border.all(color: checked ? selectedBorder : c.border),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 20,
                  height: 20,
                  child: Checkbox(
                    key: Key('quiz-source-${option.id}'),
                    value: checked,
                    onChanged: (v) => onChanged(v == true),
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                  ),
                ),
                const SizedBox(width: 10),
                AppIcon(iconData, size: 16, color: c.iconSecondary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    option.label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodyMedium?.copyWith(
                      color: c.text,
                      fontWeight: checked ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
                if (sizeBytes != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    _formatSize(sizeBytes),
                    style: text.bodySmall?.copyWith(color: c.textSecondary),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Modal dialog showing live quiz preparation progress, concluded status with
/// explicit `Open in Certifications` action, or error recovery.
class QuizHandoffDialog extends StatelessWidget {
  final QuizHandoffController controller;
  final QuizHandoffStrings strings;
  final Future<void> Function() onOpen;
  final VoidCallback onClose;

  const QuizHandoffDialog({
    super.key,
    required this.controller,
    required this.strings,
    required this.onOpen,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final s = strings;
    final screen = MediaQuery.sizeOf(context);
    final compact = screen.width < 420;
    final progressColor = c.isDark ? c.selection : c.selectionOutline;
    final concludedBg = c.isDark
        ? const Color(0xFF172B0D)
        : const Color(0xFFEBF9DE);
    final concludedIconColor = c.isDark
        ? const Color(0xFF8DFF3E)
        : const Color(0xFF1E5C00);

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final phase = controller.phase;
        return PopScope(
          canPop: phase != QuizHandoffPhase.preparing && !controller.opening,
          child: Dialog(
            key: const Key('quiz-handoff-dialog'),
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            shadowColor: Colors.transparent,
            insetPadding: EdgeInsets.symmetric(
              horizontal: compact ? 16 : 24,
              vertical: 24,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: 440,
                maxHeight: screen.height * 0.8,
              ),
              child: Container(
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(appPanelRadius),
                  border: Border.all(color: c.border),
                  boxShadow: appPanelShadow(c),
                ),
                child: SingleChildScrollView(
                  padding: EdgeInsets.all(compact ? 18 : 24),
                  child: switch (phase) {
                    QuizHandoffPhase.preparing => Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: c.subtle,
                                borderRadius: BorderRadius.circular(appRadius),
                                border: Border.all(color: c.border),
                              ),
                              child: SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                  color: progressColor,
                                ),
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Text(
                                controller.isContinue
                                    ? s.openingTitle
                                    : s.preparingTitle,
                                style: text.titleMedium?.copyWith(
                                  color: c.text,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Text(
                          controller.stageText,
                          style: text.bodyMedium?.copyWith(
                            color: c.text,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 10),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: LinearProgressIndicator(
                            minHeight: 6,
                            backgroundColor: c.subtle,
                            color: progressColor,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          s.waitNote,
                          style: text.bodySmall?.copyWith(
                            color: c.textSecondary,
                          ),
                        ),
                      ],
                    ),
                    QuizHandoffPhase.concluded => KeyedSubtree(
                      key: const Key('quiz-handoff-concluded'),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 44,
                                height: 44,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: concludedBg,
                                  borderRadius: BorderRadius.circular(
                                    appRadius,
                                  ),
                                  border: Border.all(color: c.selectionOutline),
                                ),
                                child: AppIcon(
                                  AppIcons.checkmarkCircle,
                                  size: 22,
                                  color: concludedIconColor,
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Text(
                                  s.concludedTitle,
                                  style: text.titleMedium?.copyWith(
                                    color: c.text,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (controller.studyTitle.trim().isNotEmpty) ...[
                            const SizedBox(height: 14),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: c.subtle,
                                borderRadius: BorderRadius.circular(appRadius),
                                border: Border.all(color: c.border),
                              ),
                              child: Row(
                                children: [
                                  AppIcon(
                                    AppIcons.education,
                                    size: 16,
                                    color: c.iconSecondary,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      controller.studyTitle,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: text.bodyMedium?.copyWith(
                                        color: c.text,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(height: 12),
                          Text(
                            s.concludedBody,
                            style: text.bodyMedium?.copyWith(
                              color: c.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 18),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final closeBtn = OutlinedButton(
                                key: const Key('quiz-handoff-close'),
                                onPressed: controller.opening ? null : onClose,
                                style: _secondaryOutlineStyle(context),
                                child: Text(s.closeLabel),
                              );
                              final openBtn = _GreenPrimaryButton(
                                buttonKey: const Key('quiz-handoff-open'),
                                label: controller.opening
                                    ? s.openingCta
                                    : s.openCta,
                                icon: controller.opening
                                    ? null
                                    : AppIcons.openIn,
                                onPressed: controller.opening ? null : onOpen,
                                fullWidth: constraints.maxWidth < 340,
                              );
                              if (constraints.maxWidth < 340) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    openBtn,
                                    const SizedBox(height: 8),
                                    closeBtn,
                                  ],
                                );
                              }
                              return Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  closeBtn,
                                  const SizedBox(width: 10),
                                  Flexible(child: openBtn),
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                    QuizHandoffPhase.error => Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: c.subtle,
                                borderRadius: BorderRadius.circular(appRadius),
                                border: Border.all(color: c.danger),
                              ),
                              child: AppIcon(
                                AppIcons.alertDiamond,
                                size: 22,
                                color: c.danger,
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Text(
                                s.errorTitle,
                                style: text.titleMedium?.copyWith(
                                  color: c.text,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Text(
                          controller.errorText,
                          style: text.bodyMedium?.copyWith(
                            color: c.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 18),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            OutlinedButton(
                              key: const Key('quiz-handoff-close'),
                              onPressed: onClose,
                              style: _secondaryOutlineStyle(context),
                              child: Text(s.closeLabel),
                            ),
                          ],
                        ),
                      ],
                    ),
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _GreenPrimaryButton extends StatelessWidget {
  final Key? buttonKey;
  final String label;
  final AppIconData? icon;
  final VoidCallback? onPressed;
  final bool fullWidth;

  const _GreenPrimaryButton({
    this.buttonKey,
    required this.label,
    this.icon,
    required this.onPressed,
    this.fullWidth = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final enabled = onPressed != null;
    final style = ButtonStyle(
      animationDuration: Duration.zero,
      minimumSize: WidgetStatePropertyAll(
        Size(fullWidth ? double.infinity : 0, 40),
      ),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 16, vertical: 10),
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

    final fgColor = enabled ? c.onSelection : c.textSecondary;
    final labelWidget = Text(
      label,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: fgColor, fontWeight: FontWeight.w700),
    );
    final child = icon == null
        ? labelWidget
        : Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AppIcon(icon!, size: 16, color: fgColor),
              const SizedBox(width: 8),
              Flexible(child: labelWidget),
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

ButtonStyle _secondaryOutlineStyle(BuildContext context) {
  final c = context.colors;
  return OutlinedButton.styleFrom(
    foregroundColor: c.text,
    minimumSize: const Size(0, 40),
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
    side: BorderSide(color: c.border),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(appRadius),
    ),
  );
}

InputDecoration _fieldDecoration(BuildContext context, String label) {
  final c = context.colors;
  return InputDecoration(
    labelText: label,
    filled: true,
    fillColor: c.subtle,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(appRadius),
      borderSide: BorderSide(color: c.control),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(appRadius),
      borderSide: BorderSide(color: c.control),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(appRadius),
      borderSide: BorderSide(color: c.selectionOutline, width: 1.5),
    ),
  );
}

AppIconData _attachmentIcon(String filename) {
  final ext = filename.split('.').last.toLowerCase();
  return switch (ext) {
    'png' || 'jpg' || 'jpeg' || 'webp' || 'gif' => AppIcons.image,
    'mp4' || 'mov' || 'webm' => AppIcons.video,
    'pdf' || 'txt' || 'csv' => AppIcons.fileText,
    _ => AppIcons.file,
  };
}

String _formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}
