import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../domain/models/audio_note_media.dart';
import 'audio_note_labels.dart';
import 'icons.dart';
import 'tokens.dart';

Future<T?> showAudioNoteSurface<T>(
  BuildContext context, {
  required String title,
  required WidgetBuilder builder,
}) {
  if (MediaQuery.sizeOf(context).width < 600) {
    return Navigator.of(context).push<T>(
      MaterialPageRoute(
        builder: (context) => Scaffold(
          appBar: AppBar(title: Text(title)),
          body: SafeArea(child: builder(context)),
        ),
      ),
    );
  }
  return showDialog<T>(
    context: context,
    builder: (context) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 680,
        height: 650,
        child: Column(
          children: [
            AppBar(
              automaticallyImplyLeading: false,
              primary: false,
              title: Text(title),
              actions: [
                IconButton(
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: Navigator.of(context).pop,
                  icon: const AppIcon(AppIcons.close),
                ),
              ],
            ),
            Expanded(child: builder(context)),
          ],
        ),
      ),
    ),
  );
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
              widget.transport,
              if (widget.saveCues != null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 12, bottom: 4),
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton.icon(
                      onPressed: cues.isEmpty || _editing
                          ? null
                          : () => _edit(cues),
                      icon: const AppIcon(AppIcons.edit, size: 16),
                      label: Text(
                        audioLabel(
                          context,
                          'Edit transcript',
                          'Editar transcrição',
                          'แก้ไขข้อความถอดเสียง',
                        ),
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
  final _form = GlobalKey<FormState>();
  late final _fields = [
    for (final cue in widget.cues) TextEditingController(text: cue.text),
  ];
  bool _busy = false, _failed = false;

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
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
    for (final field in _fields) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Form(
            key: _form,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(
                children: [
                  for (var i = 0; i < _fields.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextButton(
                            onPressed: _busy
                                ? null
                                : () => widget.seek(widget.cues[i].start),
                            child: Text(audioTime(widget.cues[i].start)),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextFormField(
                              key: ValueKey('audio-note-cue-field-$i'),
                              controller: _fields[i],
                              enabled: !_busy,
                              minLines: 1,
                              maxLines: 4,
                              textCapitalization: TextCapitalization.sentences,
                              decoration: InputDecoration(
                                labelText: audioLabel(
                                  context,
                                  'Phrase ${i + 1}',
                                  'Trecho ${i + 1}',
                                  'ช่วงที่ ${i + 1}',
                                ),
                              ),
                              validator: (value) =>
                                  value == null || value.trim().isEmpty
                                  ? audioLabel(
                                      context,
                                      'Enter the phrase text.',
                                      'Insira o texto do trecho.',
                                      'ป้อนข้อความของช่วงนี้',
                                    )
                                  : null,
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
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Wrap(
              spacing: 8,
              children: [
                TextButton(
                  onPressed: _busy ? null : Navigator.of(context).pop,
                  child: Text(
                    MaterialLocalizations.of(context).cancelButtonLabel,
                  ),
                ),
                FilledButton(
                  onPressed: _busy ? null : _save,
                  child: Text(
                    MaterialLocalizations.of(context).saveButtonLabel,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
