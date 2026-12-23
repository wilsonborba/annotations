import 'dart:async';

import 'package:flutter/material.dart';

import '../../../dal/local/audio_note_recorder.dart';
import '../../../domain/models/audio_note_media.dart';
import 'audio_note_labels.dart';
import 'audio_note_player.dart';
import 'icons.dart';

Future<void> showAudioNoteCapture(
  BuildContext context, {
  required Future<void> Function(RecordedAudioNote audio) save,
  required Future<void> Function(RecordedAudioNote audio) transcribe,
}) async {
  final recorder = createAudioNoteRecorder();
  // Request the microphone from the launch tap, before the dialog animates.
  final pending = recorder.supported ? _beginCapture(recorder) : null;
  try {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AudioNoteCaptureDialog(
        recorder: recorder,
        pendingStart: pending,
        save: save,
        transcribe: transcribe,
      ),
    );
  } finally {
    await recorder.dispose();
  }
}

Future<Object?> _beginCapture(AudioNoteRecorder recorder) async {
  try {
    await recorder.start();
    return null;
  } catch (error) {
    return error;
  }
}

enum _CapturePhase { idle, starting, recording, stopping, preview, submitting }

class AudioNoteCaptureDialog extends StatefulWidget {
  const AudioNoteCaptureDialog({
    super.key,
    required this.recorder,
    required this.save,
    required this.transcribe,
    this.pendingStart,
  });

  final AudioNoteRecorder recorder;
  final Future<Object?>? pendingStart;
  final Future<void> Function(RecordedAudioNote audio) save;
  final Future<void> Function(RecordedAudioNote audio) transcribe;

  @override
  State<AudioNoteCaptureDialog> createState() => _AudioNoteCaptureDialogState();
}

class _AudioNoteCaptureDialogState extends State<AudioNoteCaptureDialog>
    with WidgetsBindingObserver {
  _CapturePhase _phase = _CapturePhase.idle;
  late final StreamSubscription<AudioNoteLevel> _levels;
  final _peaks = <double>[];
  Duration _elapsed = Duration.zero;
  RecordedAudioNote? _audio;
  String? _failure;
  int _generation = 0;

  String _label(String en, String pt, String th) =>
      audioLabel(context, en, pt, th);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _levels = widget.recorder.levels.listen((level) {
      if (_phase != _CapturePhase.recording) return;
      setState(() {
        _elapsed = level.elapsed;
        _peaks.add(level.peak);
        if (_peaks.length > 48) _peaks.removeAt(0);
      });
      if (level.elapsed >= audioNoteMaxDuration) unawaited(_stop());
    });
    if (widget.pendingStart case final Future<Object?> pending) {
      _phase = _CapturePhase.starting;
      unawaited(_finishStart(pending, ++_generation));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused) &&
        (_phase == _CapturePhase.starting ||
            _phase == _CapturePhase.recording ||
            _phase == _CapturePhase.stopping)) {
      _generation++;
      unawaited(widget.recorder.cancel());
      setState(() {
        _phase = _CapturePhase.idle;
        _failure = 'interrupted';
      });
    }
  }

  Future<void> _start() async {
    final generation = ++_generation;
    setState(() {
      _phase = _CapturePhase.starting;
      _failure = null;
      _elapsed = Duration.zero;
      _peaks.clear();
    });
    await _finishStart(_beginCapture(widget.recorder), generation);
  }

  Future<void> _finishStart(Future<Object?> pending, int generation) async {
    final error = await pending;
    if (!mounted || generation != _generation) return;
    setState(() {
      if (error == null) {
        _phase = _CapturePhase.recording;
      } else {
        _phase = _CapturePhase.idle;
        _failure = error is MicrophonePermissionDenied
            ? 'permission'
            : 'record';
      }
    });
  }

  Future<void> _stop() async {
    if (_phase != _CapturePhase.recording) return;
    final generation = _generation;
    setState(() => _phase = _CapturePhase.stopping);
    try {
      final audio = await widget.recorder.stop();
      if (!mounted || generation != _generation) {
        audio.clear();
        return;
      }
      setState(() {
        _audio = audio;
        _phase = _CapturePhase.preview;
      });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() {
          _phase = _CapturePhase.idle;
          _failure = 'record';
        });
      }
    }
  }

  Future<void> _submit(Future<void> Function(RecordedAudioNote) submit) async {
    final audio = _audio;
    if (_phase != _CapturePhase.preview || audio == null) return;
    setState(() {
      _phase = _CapturePhase.submitting;
      _failure = null;
    });
    var saved = false;
    try {
      await submit(audio);
      saved = true;
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(() {
          _phase = _CapturePhase.preview;
          _failure = 'save';
        });
      }
    } finally {
      if (saved || !mounted) audio.clear();
    }
  }

  void _discard() {
    _generation++;
    _audio?.clear();
    unawaited(widget.recorder.cancel());
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _generation++;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_levels.cancel());
    unawaited(widget.recorder.dispose());
    if (_phase != _CapturePhase.submitting) _audio?.clear();
    super.dispose();
  }

  String? get _error => switch (_failure) {
    'permission' => _label(
      'Allow microphone access and try again.',
      'Permita o acesso ao microfone e tente novamente.',
      'อนุญาตให้เข้าถึงไมโครโฟนแล้วลองอีกครั้ง',
    ),
    'record' => _label(
      'Could not record audio. Check your microphone and try again.',
      'Não foi possível gravar. Verifique o microfone e tente novamente.',
      'ไม่สามารถบันทึกเสียงได้ ตรวจสอบไมโครโฟนแล้วลองอีกครั้ง',
    ),
    'interrupted' => _label(
      'Recording stopped when Annotations went to the background.',
      'A gravação parou quando o Annotations foi para segundo plano.',
      'หยุดการบันทึกเมื่อ Annotations ทำงานอยู่เบื้องหลัง',
    ),
    'save' => _label(
      'Could not complete this action. Try again.',
      'Não foi possível concluir esta ação. Tente novamente.',
      'ไม่สามารถดำเนินการได้ ลองอีกครั้ง',
    ),
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final audio = _audio;
    final busy =
        _phase == _CapturePhase.starting ||
        _phase == _CapturePhase.stopping ||
        _phase == _CapturePhase.submitting;
    return PopScope(
      canPop: _phase != _CapturePhase.submitting,
      child: AlertDialog(
        scrollable: true,
        title: Text(_label('Voice note', 'Nota de voz', 'บันทึกเสียง')),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!widget.recorder.supported)
                Text(
                  _label(
                    'Microphone recording is unavailable on this device or page.',
                    'A gravação por microfone não está disponível nesta página ou dispositivo.',
                    'ไม่สามารถบันทึกเสียงผ่านไมโครโฟนบนอุปกรณ์หรือหน้านี้ได้',
                  ),
                ),
              if (busy) const LinearProgressIndicator(),
              if (_phase == _CapturePhase.recording) ...[
                Text(_label('Recording', 'Gravando', 'กำลังบันทึก')),
                AudioNoteWaveform(peaks: List.of(_peaks)),
                Text(audioTime(_elapsed)),
              ],
              if (audio != null && _phase == _CapturePhase.preview)
                AudioNotePlayer(
                  loadBytes: () async => audio.bytes,
                  contentType: audio.contentType,
                  label: _label(
                    'Preview recording',
                    'Ouvir gravação',
                    'ฟังเสียงตัวอย่าง',
                  ),
                  duration: audio.duration,
                  peaks: audio.peaks,
                ),
              if (_error case final String error)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Semantics(liveRegion: true, child: Text(error)),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _phase == _CapturePhase.submitting ? null : _discard,
            child: Text(_label('Discard', 'Descartar', 'ละทิ้ง')),
          ),
          if (_phase == _CapturePhase.idle && widget.recorder.supported)
            FilledButton.icon(
              onPressed: _start,
              icon: const AppIcon(AppIcons.microphone),
              label: Text(
                _failure == null
                    ? _label(
                        'Start recording',
                        'Iniciar gravação',
                        'เริ่มบันทึกเสียง',
                      )
                    : _label(
                        'Retry microphone',
                        'Tentar o microfone novamente',
                        'ลองใช้ไมโครโฟนอีกครั้ง',
                      ),
              ),
            ),
          if (_phase == _CapturePhase.recording)
            FilledButton(
              onPressed: _stop,
              child: Text(
                _label('Stop recording', 'Parar gravação', 'หยุดบันทึกเสียง'),
              ),
            ),
          if (_phase == _CapturePhase.preview) ...[
            OutlinedButton(
              onPressed: () => _submit(widget.transcribe),
              child: Text(
                _label(
                  'Transcribe to text',
                  'Transcrever em texto',
                  'ถอดเสียงเป็นข้อความ',
                ),
              ),
            ),
            FilledButton(
              onPressed: () => _submit(widget.save),
              child: Text(
                _label(
                  'Save and caption recording',
                  'Salvar gravação e gerar transcrição',
                  'บันทึกเสียงและถอดคำพูด',
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
