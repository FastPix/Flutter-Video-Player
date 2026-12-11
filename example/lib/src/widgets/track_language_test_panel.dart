import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:flutter/material.dart';

import '../theme.dart';
import 'preferred_language_settings.dart';

/// Video-screen test panel for `subtitleCueChange` and `audioTrackSwitching`,
/// and for checking the preferred languages set on the home screen.
///
/// Shows which languages this video has, which tracks it is playing, the
/// live caption text, and a log of the audio switch, audio and subtitle
/// events. The languages themselves are set once on the first screen.
class TrackLanguageTestPanel extends StatefulWidget {
  const TrackLanguageTestPanel({super.key, required this.controller});

  final FastPixPlayerController controller;

  @override
  State<TrackLanguageTestPanel> createState() => _TrackLanguageTestPanelState();
}

class _TrackLanguageTestPanelState extends State<TrackLanguageTestPanel> {
  static const int _maxLog = 30;

  final List<String> _log = <String>[];
  String _cue = '';

  FastPixPlayerController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _controller
      ..addEventListener(FastPixPlayerEventTypes.subtitleCueChange, _onCue)
      ..addEventListener(
        FastPixPlayerEventTypes.audioTrackSwitching,
        _onSwitching,
      )
      ..addEventListener(FastPixPlayerEventTypes.audioTrackChanged, _onAudio)
      ..addEventListener(FastPixPlayerEventTypes.subtitleChanged, _onSubtitle)
      // The video's languages appear once its tracks are listed.
      ..addEventListener(FastPixPlayerEventTypes.audioTracksReady, _refresh)
      ..addEventListener(FastPixPlayerEventTypes.subtitleTracksReady, _refresh)
      ..addEventListener(FastPixPlayerEventTypes.ready, _refresh)
      // A track switch that could not happen (trackNotFound, …).
      ..addEventListener(
        FastPixPlayerEventTypes.audioTrackFailed,
        _onAudioFailed,
      )
      ..addEventListener(
        FastPixPlayerEventTypes.subtitlesLoadedFailed,
        _onSubtitleFailed,
      );
  }

  void _refresh(FastPixPlayerEvent _) {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller
      ..removeEventListener(FastPixPlayerEventTypes.subtitleCueChange, _onCue)
      ..removeEventListener(
        FastPixPlayerEventTypes.audioTrackSwitching,
        _onSwitching,
      )
      ..removeEventListener(FastPixPlayerEventTypes.audioTrackChanged, _onAudio)
      ..removeEventListener(
        FastPixPlayerEventTypes.subtitleChanged,
        _onSubtitle,
      )
      ..removeEventListener(FastPixPlayerEventTypes.audioTracksReady, _refresh)
      ..removeEventListener(
        FastPixPlayerEventTypes.subtitleTracksReady,
        _refresh,
      )
      ..removeEventListener(FastPixPlayerEventTypes.ready, _refresh)
      ..removeEventListener(
        FastPixPlayerEventTypes.audioTrackFailed,
        _onAudioFailed,
      )
      ..removeEventListener(
        FastPixPlayerEventTypes.subtitlesLoadedFailed,
        _onSubtitleFailed,
      );
    super.dispose();
  }

  void _onCue(FastPixPlayerEvent event) {
    final e = event as FastPixSubtitleCueChangeEvent;
    if (!mounted) return;
    setState(() => _cue = e.text);
    _add(
      'CUE @${_time(e.position)} [${e.languageCode ?? '-'}] '
      '${e.text.isEmpty ? '(none)' : '"${e.text.replaceAll('\n', ' / ')}"'}',
    );
  }

  void _onSwitching(FastPixPlayerEvent event) {
    final e = event as FastPixAudioTrackSwitchingEvent;
    _add('AUDIO SWITCHING ${e.isSwitching}');
  }

  void _onAudio(FastPixPlayerEvent event) {
    final t = (event as FastPixAudioTrackChangedEvent).track;
    _add('AUDIO → ${t.label ?? '-'} (${t.language ?? '-'})');
  }

  void _onSubtitle(FastPixPlayerEvent event) {
    final t = (event as FastPixSubtitleChangedEvent).track;
    _add(
      'SUBTITLE → ${t == null ? 'off' : '${t.label ?? '-'} (${t.language ?? '-'})'}',
    );
  }

  /// The distinct names and codes of [tracks], for the "this video has" line.
  /// One line per track: label, code, the readable language name, and the
  /// isSelected (✓) and isDefault flags iOS and Android also give.
  static String _describe(
    Iterable<
      (String? label, String? code, String? name, bool selected, bool isDefault)
    >
    tracks,
  ) {
    final lines = [
      for (final (label, code, name, selected, isDefault) in tracks)
        '${selected ? '✓' : '·'} ${label ?? '-'} '
            '[${code ?? '-'} · ${name ?? '-'}]${isDefault ? ' (default)' : ''}',
    ];
    return lines.isEmpty ? '  none' : lines.map((l) => '  $l').join('\n');
  }

  void _onAudioFailed(FastPixPlayerEvent event) {
    final e = event as FastPixAudioTrackFailedEvent;
    _add('audioTrackFailed: ${e.error.name}');
  }

  void _onSubtitleFailed(FastPixPlayerEvent event) {
    final e = event as FastPixSubtitlesLoadedFailedEvent;
    _add('subtitlesLoadedFailed: ${e.error.name}');
  }

  void _add(String line) {
    if (!mounted) return;
    final now = DateTime.now();
    final stamp =
        '${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}.'
        '${(now.millisecond ~/ 10).toString().padLeft(2, '0')}';
    setState(() {
      _log.insert(0, '$stamp  $line');
      if (_log.length > _maxLog) _log.removeLast();
    });
  }

  static String _time(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final audio = _controller.getCurrentAudioTrack();
    final subtitle = _controller.getCurrentSubtitleTrack();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Text(
            'CAPTIONS & AUDIO TRACK TEST',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Audio ${audio?.label ?? '-'} (${audio?.language ?? '-'})   ·   '
            'Subtitle ${subtitle == null ? 'off' : '${subtitle.label ?? '-'} (${subtitle.language ?? '-'})'}',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          const SizedBox(height: 4),
          Text(
            'Preferred (set on home screen): audio '
            '${PreferredLanguageSettings.savedAudio ?? 'none'}  ·  subtitles '
            '${PreferredLanguageSettings.subtitlesOff ? 'off' : PreferredLanguageSettings.savedSubtitle ?? 'auto'}',
            style: const TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 4),
          Text(
            'Audio tracks:\n'
            '${_describe(_controller.getAudioTracks().map((t) => (t.label, t.language, t.languageName, t.isSelected, t.isDefault)))}'
            '\nSubtitle tracks:\n'
            '${_describe(_controller.getSubtitleTracks().map((t) => (t.label, t.language, t.languageName, t.isSelected, t.isDefault)))}',
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Caption text (subtitleCueChange)',
            style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 4),
          Container(
            width: double.infinity,
            constraints: const BoxConstraints(minHeight: 36),
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              _cue.isEmpty ? '(no caption showing)' : _cue,
              style: TextStyle(
                fontSize: 13,
                color: _cue.isEmpty ? AppColors.textSecondary : null,
              ),
            ),
          ),
          Row(
            children: <Widget>[
              const Text(
                'Event log (newest first)',
                style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
              ),
              const Spacer(),
              TextButton(
                onPressed: () => setState(_log.clear),
                child: const Text('Clear', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          Container(
            height: 160,
            width: double.infinity,
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(4),
            ),
            child: _log.isEmpty
                ? const Text(
                    'Play with subtitles on, or pick an audio track',
                    style: TextStyle(
                      fontSize: 11,
                      color: AppColors.textSecondary,
                    ),
                  )
                : ListView.builder(
                    itemCount: _log.length,
                    itemBuilder: (context, i) => Text(
                      _log[i],
                      style: const TextStyle(
                        fontSize: 11,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
