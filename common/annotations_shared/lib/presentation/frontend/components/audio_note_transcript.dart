import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../domain/models/audio_note_media.dart';
import 'audio_note_labels.dart';
import 'controls.dart';
import 'icons.dart';
import 'theme.dart';
import 'tokens.dart';

Future<T?> showAudioNoteSurface<T>(
  BuildContext context, {
  required String title,
  required WidgetBuilder builder,
  double preferredHeight = 650,
}) {
  final narrow = MediaQuery.sizeOf(context).width < 600;
  Widget contents(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _SurfaceHeading(title: title, narrow: narrow),
      Expanded(child: builder(context)),
    ],
  );
  if (narrow) {
    return Navigator.of(context).push<T>(
      MaterialPageRoute(
        builder: (context) => Scaffold(
          backgroundColor: context.colors.surface,
          body: SafeArea(child: contents(context)),
        ),
      ),
    );
  }
  return showAppDialog<T>(context, (context) {
    final colors = context.colors;
    return Dialog(
      clipBehavior: Clip.antiAlias,
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: colors.border),
        borderRadius: BorderRadius.circular(appPanelRadius),
      ),
      child: SizedBox(
        width: 680,
        height: preferredHeight,
        child: contents(context),
      ),
    );
  });
}

double audioNoteTranscriptHeight(
  List<AudioNoteCue> cues, {
  bool editing = false,
  bool owner = false,
  bool waveform = false,
}) {
  // The dialog is capped; its own list handles wrapping and longer transcripts.
  final controls = editing ? 152 : 214 + (owner ? 48 : 0) + (waveform ? 28 : 0);
  final content = cues.fold<int>(
    controls,
    (height, cue) => height + 55 + (cue.text.length ~/ 72) * 22,
  );
  return content.clamp(280, 650).toDouble();
}

class _SurfaceHeading extends StatelessWidget {
  const _SurfaceHeading({required this.title, required this.narrow});
  final String title;
  final bool narrow;

  @override
  Widget build(BuildContext context) {
    final labels = MaterialLocalizations.of(context);
    final dismissal = AppIconButton(
      icon: narrow ? AppIcons.chevronLeft : AppIcons.close,
      label: narrow ? labels.backButtonTooltip : labels.closeButtonTooltip,
      onPressed: () => Navigator.of(context).maybePop(),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.colors.border)),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(narrow ? 8 : 20, 8, narrow ? 16 : 12, 8),
        child: Row(
          children: [
            if (narrow) dismissal,
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
            ),
            if (!narrow) dismissal,
          ],
        ),
      ),
    );
  }
}

class AudioNoteTranscript extends StatefulWidget {
  const AudioNoteTranscript({
    super.key,
    required this.cues,
    required this.position,
    required this.seek,
    required this.transport,
    this.saveCues,
  });

  final ValueListenable<List<AudioNoteCue>> cues;
  final ValueListenable<Duration> position;
  final ValueChanged<Duration> seek;
  final Widget transport;
  final Future<void> Function(List<AudioNoteCue>)? saveCues;

  @override
  State<AudioNoteTranscript> createState() => _AudioNoteTranscriptState();
}

class _AudioNoteTranscriptState extends State<AudioNoteTranscript> {
  int _previous = -1;
  final _cueKeys = <GlobalKey>[];
  bool _editing = false;

  void _follow(int index) {
    if (index == _previous) return;
    _previous = index;
    if (index < 0 || _editing) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || index != _previous || index >= _cueKeys.length) return;
      final context = _cueKeys[index].currentContext;
      if (context != null) {
        unawaited(
          Scrollable.ensureVisible(
            context,
            duration: const Duration(milliseconds: 150),
            alignment: 0.4,
          ),
        );
      }
    });
  }

  Future<void> _edit(List<AudioNoteCue> cues) async {
    setState(() => _editing = true);
    try {
      await showAudioNoteSurface<void>(
        context,
        title: audioLabel(
          context,
          'Edit transcript',
          'Editar transcrição',
          'แก้ไขข้อความถอดเสียง',
        ),
        preferredHeight: audioNoteTranscriptHeight(cues, editing: true),
        builder: (_) => AudioNoteCueEditor(
          cues: cues,
          save: widget.saveCues!,
          seek: widget.seek,
        ),
      );
    } finally {
      if (mounted) setState(() => _editing = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<List<AudioNoteCue>>(
        valueListenable: widget.cues,
        builder: (context, cues, _) {
          while (_cueKeys.length < cues.length) {
            _cueKeys.add(GlobalKey());
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                child: widget.transport,
              ),
              if (widget.saveCues != null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 12, bottom: 4),
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: AppButton.subtle(
                      onPressed: cues.isEmpty || _editing
                          ? null
                          : () => _edit(cues),
                      icon: AppIcons.edit,
                      label: audioLabel(
                        context,
                        'Edit transcript',
                        'Editar transcrição',
                        'แก้ไขข้อความถอดเสียง',
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: ValueListenableBuilder<Duration>(
                  valueListenable: widget.position,
                  builder: (context, position, _) {
                    final active = activeAudioNoteCue(cues, position);
                    _follow(active);
                    return SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < cues.length; i++)
                            Padding(
                              key: _cueKeys[i],
                              padding: const EdgeInsets.only(bottom: 4),
                              child: _CueButton(
                                cue: cues[i],
                                active: active == i,
                                onPressed: () => widget.seek(cues[i].start),
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      );
}

class _CueButton extends StatelessWidget {
  const _CueButton({
    required this.cue,
    required this.active,
    required this.onPressed,
  });
  final AudioNoteCue cue;
  final bool active;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      selected: active,
      child: TextButton(
        style: TextButton.styleFrom(
          alignment: AlignmentDirectional.centerStart,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          foregroundColor: active ? colors.onSelection : colors.text,
          backgroundColor: active ? colors.selection : colors.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        onPressed: onPressed,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 48, child: Text(audioTime(cue.start))),
            Expanded(child: Text(cue.text)),
          ],
        ),
      ),
    );
  }
}

class AudioNoteCueEditor extends StatefulWidget {
  const AudioNoteCueEditor({
    super.key,
    required this.cues,
    required this.save,
    required this.seek,
  });

  final List<AudioNoteCue> cues;
  final Future<void> Function(List<AudioNoteCue>) save;
  final ValueChanged<Duration> seek;

  @override
  State<AudioNoteCueEditor> createState() => _AudioNoteCueEditorState();
}

class _AudioNoteCueEditorState extends State<AudioNoteCueEditor> {
  late final _fields = [
    for (final cue in widget.cues) TextEditingController(text: cue.text),
  ];
  final _activeField = FocusNode();
  int? _editing, _invalid;
  bool _busy = false, _failed = false;

  void _edit(int index) {
    setState(() => _editing = index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editing == index) _activeField.requestFocus();
    });
  }

  Future<void> _save() async {
    final empty = _fields.indexWhere((field) => field.text.trim().isEmpty);
    if (empty >= 0) {
      setState(() => _invalid = empty);
      _edit(empty);
      return;
    }
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.save([
        for (var i = 0; i < _fields.length; i++)
          widget.cues[i].withText(_fields[i].text.trim()),
      ]);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _activeField.dispose();
    for (final field in _fields) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final labels = MaterialLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    return PopScope(
      canPop: !_busy,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              itemCount: _fields.length,
              separatorBuilder: (_, _) =>
                  Divider(height: 1, color: colors.border),
              itemBuilder: (context, i) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => widget.seek(widget.cues[i].start),
                      style: TextButton.styleFrom(
                        foregroundColor: colors.textSecondary,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: const Size(48, 44),
                      ),
                      child: Text(
                        audioTime(widget.cues[i].start),
                        style: text.labelMedium,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _editing == i
                          ? Semantics(
                              label: audioLabel(
                                context,
                                'Edit phrase',
                                'Editar trecho',
                                'แก้ไขช่วงคำพูด',
                              ),
                              child: TextField(
                                key: ValueKey('audio-note-cue-field-$i'),
                                controller: _fields[i],
                                focusNode: _activeField,
                                enabled: !_busy,
                                minLines: 1,
                                maxLines: 5,
                                textCapitalization:
                                    TextCapitalization.sentences,
                                onChanged: (_) {
                                  if (_invalid == i) {
                                    setState(() => _invalid = null);
                                  }
                                },
                                decoration: InputDecoration(
                                  contentPadding: const EdgeInsets.all(10),
                                  errorText: _invalid == i
                                      ? audioLabel(
                                          context,
                                          'Enter the phrase text.',
                                          'Insira o texto do trecho.',
                                          'ป้อนข้อความของช่วงนี้',
                                        )
                                      : null,
                                ),
                              ),
                            )
                          : TextButton(
                              onPressed: _busy ? null : () => _edit(i),
                              style: TextButton.styleFrom(
                                alignment: AlignmentDirectional.centerStart,
                                foregroundColor: colors.text,
                                minimumSize: const Size.fromHeight(44),
                                padding: const EdgeInsets.all(10),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    appRadius,
                                  ),
                                ),
                              ),
                              child: Text(
                                _fields[i].text.isEmpty
                                    ? audioLabel(
                                        context,
                                        'Edit phrase',
                                        'Editar trecho',
                                        'แก้ไขช่วงคำพูด',
                                      )
                                    : _fields[i].text,
                                style: text.bodyMedium,
                              ),
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_failed)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  audioLabel(
                    context,
                    'Could not save these corrections. Try again.',
                    'Não foi possível salvar as correções. Tente novamente.',
                    'บันทึกการแก้ไขไม่ได้ ลองอีกครั้ง',
                  ),
                ),
              ),
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: colors.border)),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Wrap(
                  spacing: 8,
                  children: [
                    AppButton.subtle(
                      label: labels.cancelButtonLabel,
                      onPressed: _busy ? null : Navigator.of(context).pop,
                    ),
                    AppButton.primary(
                      key: const Key('audio-note-save-cues'),
                      label: labels.saveButtonLabel,
                      onPressed: _busy ? null : _save,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
