import 'dart:async';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../dal/local/audio_note_files.dart';
import '../../../domain/models/audio_note_media.dart';
import 'audio_note_labels.dart';
import 'audio_note_transcript.dart';
import 'icons.dart';
import 'tokens.dart';

/// Serializes handoff between explicitly opened recordings in a single note.
final class AudioNoteSession {
  Future<void> _released = Future.value();
}

/// Playback loads private audio on demand through the caller's session.
class AudioNotePlayer extends StatefulWidget {
  const AudioNotePlayer({
    super.key,
    required this.loadBytes,
    required this.contentType,
    required this.label,
    this.duration,
    this.peaks = const [],
    this.cues = const [],
    this.onSaveCues,
    this.onGenerateCues,
    this.session,
    this.onClose,
  });

  // Only an explicit open supplies a session. The recorder preview stays idle.
  final AudioNoteSession? session;
  final VoidCallback? onClose;
  final Future<Uint8List> Function() loadBytes;
  final String contentType;
  final String label;
  final Duration? duration;
  final List<double> peaks;
  final List<AudioNoteCue> cues;
  final Future<void> Function(List<AudioNoteCue>)? onSaveCues;
  final Future<void> Function()? onGenerateCues;

  @override
  State<AudioNotePlayer> createState() => _AudioNotePlayerState();
}

class _AudioNotePlayerState extends State<AudioNotePlayer>
    with WidgetsBindingObserver {
  AudioPlayer? _player;
  PlaybackFile? _file;
  final _subscriptions = <StreamSubscription<Object?>>[];
  Duration _position = Duration.zero;
  Duration? _duration, _scrubbing;
  bool _expanded = false, _playing = false, _loading = false, _failed = false;
  int _generation = 0;
  bool _generating = false, _captionFailed = false;
  late final ValueNotifier<List<AudioNoteCue>> _cues;
  final _playhead = ValueNotifier(Duration.zero);
  final _revision = ValueNotifier(0);

  String _label(String en, String pt, String th) =>
      audioLabel(context, en, pt, th);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _cues = ValueNotifier(widget.cues);
    if (widget.session case final session?) {
      // Flutter disposes the previous card at the end of the frame.
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        await session._released;
        if (mounted && _generation == 0) await _toggle();
      });
    }
  }

  @override
  void didUpdateWidget(AudioNotePlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(oldWidget.cues, widget.cues)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _cues.value = widget.cues;
          _change(() {});
        }
      });
    }
  }

  void _change(VoidCallback update) {
    setState(update);
    _playhead.value = _position;
    _revision.value++;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      if (_playing || _loading) {
        ++_generation;
        unawaited(_releasePlayer());
        _change(() {
          _playing = false;
          _loading = false;
          _position = Duration.zero;
        });
      }
    }
  }

  Future<AudioPlayer?> _prepare(int generation) async {
    final existing = _player;
    if (existing != null) return existing;
    final bytes = await widget.loadBytes().timeout(const Duration(seconds: 30));
    if (!mounted || generation != _generation) return null;
    if (bytes.isEmpty || bytes.length > audioNoteMaxBytes) {
      throw const FormatException('Invalid audio');
    }
    final file = await PlaybackFile.create(bytes, widget.contentType);
    if (!mounted || generation != _generation) {
      await file.dispose();
      return null;
    }
    _file = file;
    final player = _player = AudioPlayer();
    _subscriptions.addAll([
      player.onPositionChanged.listen((value) {
        if (mounted && identical(_player, player)) {
          _change(() => _position = value);
        }
      }),
      player.onDurationChanged.listen((value) {
        if (mounted && identical(_player, player) && value > Duration.zero) {
          _change(() => _duration = value);
        }
      }),
      player.onPlayerComplete.listen((_) {
        if (mounted && identical(_player, player)) {
          _change(() {
            _playing = false;
            _position = Duration.zero;
          });
        }
      }),
    ]);
    await player.setSource(file.source).timeout(const Duration(seconds: 15));
    return mounted && generation == _generation ? player : null;
  }

  Future<void> _operate({Duration? seekTo}) async {
    if (!mounted || _loading) return;
    final generation = ++_generation;
    _change(() {
      _loading = true;
      _failed = false;
    });
    try {
      final player = await _prepare(generation);
      if (player == null || !mounted || generation != _generation) return;
      if (seekTo != null) {
        await player.seek(seekTo).timeout(const Duration(seconds: 10));
      } else if (_playing) {
        await player.pause();
      } else {
        await player.resume().timeout(const Duration(seconds: 15));
      }
      if (mounted && generation == _generation) {
        _change(() {
          if (seekTo != null) {
            _position = seekTo;
          } else {
            _playing = !_playing;
          }
        });
      }
    } catch (_) {
      if (mounted && generation == _generation) {
        await _releasePlayer();
        if (mounted && generation == _generation) {
          _change(() {
            _failed = true;
            _playing = false;
            _position = Duration.zero;
          });
        }
      }
    } finally {
      if (mounted && generation == _generation) {
        _change(() => _loading = false);
      }
    }
  }

  Future<void> _toggle() => _operate();

  void _seek(Duration position) => unawaited(_operate(seekTo: position));

  Future<void> _saveCues(List<AudioNoteCue> cues) async {
    await widget.onSaveCues!(cues);
    if (mounted) {
      _cues.value = cues;
      _change(() {});
    }
  }

  Future<void> _generateCues() async {
    if (_generating || widget.onGenerateCues == null) return;
    _change(() {
      _generating = true;
      _captionFailed = false;
    });
    try {
      await widget.onGenerateCues!();
    } catch (_) {
      if (mounted) _change(() => _captionFailed = true);
    } finally {
      if (mounted) _change(() => _generating = false);
    }
  }

  Future<void> _showTranscript() => showAudioNoteSurface<void>(
    context,
    title: _label('Transcript', 'Transcrição', 'ข้อความถอดเสียง'),
    preferredHeight: audioNoteTranscriptHeight(
      _cues.value,
      owner: widget.onSaveCues != null,
      waveform: widget.peaks.isNotEmpty,
    ),
    builder: (_) => AudioNoteTranscript(
      cues: _cues,
      position: _playhead,
      seek: _seek,
      saveCues: widget.onSaveCues == null ? null : _saveCues,
      transport: ValueListenableBuilder<int>(
        valueListenable: _revision,
        builder: (context, _, _) => renderPlayer(context, transcript: true),
      ),
    ),
  );

  Future<void> _releasePlayer() async {
    final player = _player;
    final file = _file;
    _player = null;
    _file = null;
    final pending = List.of(_subscriptions);
    _subscriptions.clear();
    try {
      if (player != null) {
        try {
          await player.stop();
        } catch (_) {
          // The source may still be preparing. Always release the player.
        }
      }
      for (final subscription in pending) {
        try {
          await subscription.cancel();
        } catch (_) {
          // A closed event stream must not prevent player disposal.
        }
      }
      await player?.dispose();
    } catch (_) {
      // The cache source still needs to be released after a platform error.
    } finally {
      try {
        await file?.dispose();
      } catch (_) {
        // The OS may already have purged its cache.
      }
    }
  }

  @override
  void dispose() {
    ++_generation;
    WidgetsBinding.instance.removeObserver(this);
    final released = _releasePlayer();
    if (widget.session case final session?) {
      session._released = Future.wait([
        session._released,
        released,
      ]).then((_) {});
    }
    _cues.dispose();
    _playhead.dispose();
    _revision.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = renderPlayer(context);
    if (widget.onClose == null) return player;
    // An idle player should leave room for the next edit. An ongoing clip
    // can continue while the reader scrolls, types or selects other cards.
    return TapRegion(
      onTapOutside: (_) {
        if (!_playing && !_loading) widget.onClose?.call();
      },
      child: player,
    );
  }

  Widget renderPlayer(BuildContext context, {bool transcript = false}) {
    final expanded = transcript || _expanded;
    final colors = context.colors;
    final duration = _duration ?? widget.duration;
    final position = _scrubbing ?? _position;
    final fraction = duration == null || duration.inMilliseconds == 0
        ? 0.0
        : (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0);
    final playLabel = _playing
        ? _label('Pause audio', 'Pausar áudio', 'หยุดเสียงชั่วคราว')
        : _label('Play audio', 'Reproduzir áudio', 'เล่นเสียง');
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.subtle,
        border: Border.all(color: colors.control),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (_loading)
                const SizedBox(
                  width: 48,
                  height: 48,
                  child: Center(
                    child: SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              else
                IconButton(
                  tooltip: playLabel,
                  onPressed: _toggle,
                  icon: AppIcon(_playing ? AppIcons.pause : AppIcons.play),
                ),
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
              if (duration != null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 4),
                  child: Text(audioTime(duration)),
                ),
              if (!transcript)
                Semantics(
                  expanded: _expanded,
                  child: IconButton(
                    tooltip: _expanded
                        ? _label(
                            'Collapse player',
                            'Recolher player',
                            'ย่อเครื่องเล่น',
                          )
                        : _label(
                            'Expand player',
                            'Expandir player',
                            'ขยายเครื่องเล่น',
                          ),
                    onPressed: () => setState(() => _expanded = !_expanded),
                    icon: AppIcon(
                      _expanded ? AppIcons.chevronUp : AppIcons.chevronDown,
                    ),
                  ),
                ),
              if (!transcript && widget.onClose != null)
                IconButton(
                  key: const Key('close-voice-player'),
                  tooltip: _label(
                    'Close audio player',
                    'Fechar reprodutor de áudio',
                    'ปิดเครื่องเล่นเสียง',
                  ),
                  onPressed: widget.onClose,
                  icon: const AppIcon(AppIcons.close),
                ),
            ],
          ),
          if (widget.peaks.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: AudioNoteWaveform(peaks: widget.peaks, progress: fraction),
            ),
          if (expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Slider(
                    value: fraction,
                    semanticFormatterCallback: duration == null
                        ? null
                        : (value) => audioTime(
                            Duration(
                              milliseconds: (value * duration.inMilliseconds)
                                  .round(),
                            ),
                          ),
                    onChanged: duration == null || _loading
                        ? null
                        : (value) => setState(
                            () => _scrubbing = Duration(
                              milliseconds: (value * duration.inMilliseconds)
                                  .round(),
                            ),
                          ),
                    onChangeEnd: duration == null
                        ? null
                        : (value) {
                            final next = Duration(
                              milliseconds: (value * duration.inMilliseconds)
                                  .round(),
                            );
                            _change(() => _scrubbing = null);
                            _seek(next);
                          },
                  ),
                  Text(
                    duration == null
                        ? audioTime(position)
                        : '${audioTime(position)} / ${audioTime(duration)}',
                  ),
                ],
              ),
            ),
          if (!transcript &&
              (_cues.value.isNotEmpty || widget.onGenerateCues != null))
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: _cues.value.isNotEmpty
                    ? TextButton(
                        onPressed: _showTranscript,
                        child: Text(
                          _label(
                            'Show transcript',
                            'Mostrar transcrição',
                            'แสดงข้อความถอดเสียง',
                          ),
                        ),
                      )
                    : TextButton(
                        onPressed: _generating ? null : _generateCues,
                        child: Text(
                          _generating
                              ? _label(
                                  'Generating transcript…',
                                  'Gerando transcrição…',
                                  'กำลังถอดเสียง…',
                                )
                              : _label(
                                  'Generate transcript',
                                  'Gerar transcrição',
                                  'ถอดเสียง',
                                ),
                        ),
                      ),
              ),
            ),
          if (_captionFailed && !transcript)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _label(
                    'Could not generate a transcript. Try again.',
                    'Não foi possível gerar a transcrição. Tente novamente.',
                    'ถอดเสียงไม่สำเร็จ ลองอีกครั้ง',
                  ),
                ),
              ),
            ),
          if (_failed)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _label(
                    'Could not play this recording. Try again.',
                    'Não foi possível reproduzir esta gravação. Tente novamente.',
                    'ไม่สามารถเล่นเสียงบันทึกนี้ได้ ลองอีกครั้ง',
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class AudioNoteWaveform extends StatelessWidget {
  const AudioNoteWaveform({super.key, required this.peaks, this.progress = 0});

  final List<double> peaks;
  final double progress;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      height: 28,
      width: double.infinity,
      child: CustomPaint(painter: _Waveform(peaks, progress, context.colors)),
    ),
  );
}

class _Waveform extends CustomPainter {
  const _Waveform(this.peaks, this.progress, this.colors);

  final List<double> peaks;
  final double progress;
  final AppColors colors;

  @override
  void paint(Canvas canvas, Size size) {
    final bars = math.min(peaks.length, (size.width / 4).floor());
    if (bars < 1) return;
    final paint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2;
    for (var bar = 0; bar < bars; bar++) {
      var peak = 0.0;
      for (
        var i = bar * peaks.length ~/ bars;
        i < (bar + 1) * peaks.length ~/ bars;
        i++
      ) {
        final amplitude = peaks[i];
        if (amplitude.isFinite) peak = math.max(peak, amplitude.clamp(0, 1));
      }
      final x = (bar + 0.5) * size.width / bars;
      final height = math.max(1.0, peak * (size.height - 2));
      paint.color = x / size.width <= progress ? colors.accent : colors.control;
      canvas.drawLine(
        Offset(x, (size.height - height) / 2),
        Offset(x, (size.height + height) / 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_Waveform old) =>
      old.peaks != peaks || old.progress != progress || old.colors != colors;
}
