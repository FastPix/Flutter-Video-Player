import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:flutter/material.dart';

import '../theme.dart';
import 'preferred_language_settings.dart';

/// The video codec set on the home screen, the one playing now, and why they
/// differ when the set codec could not play.
///
/// "Playing" is `getCurrentCodec()`: what the platform player reports it is
/// decoding, not what was asked for. It follows `codecChanged`, and is read
/// again for a new video and after an error.
class CodecStatus extends StatefulWidget {
  const CodecStatus({super.key, required this.controller, this.fallback});

  final FastPixPlayerController controller;

  /// The last `codecFallback` warning, kept by the page so one sent while
  /// this panel was not built is still shown.
  final FastPixCodecFallbackEvent? fallback;

  @override
  State<CodecStatus> createState() => _CodecStatusState();
}

class _CodecStatusState extends State<CodecStatus> {
  static const List<String> _events = <String>[
    FastPixPlayerEventTypes.codecChanged,
    FastPixPlayerEventTypes.ready,
    FastPixPlayerEventTypes.qualityLevelsReady,
    FastPixPlayerEventTypes.error,
  ];

  FastPixVideoCodec? _playing;

  FastPixPlayerController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    for (final type in _events) {
      _controller.addEventListener(type, _onEvent);
    }
    _read();
  }

  @override
  void dispose() {
    for (final type in _events) {
      _controller.removeEventListener(type, _onEvent);
    }
    super.dispose();
  }

  void _onEvent(FastPixPlayerEvent _) => _read();

  Future<void> _read() async {
    final playing = await _controller.getCurrentCodec();
    if (!mounted) return;
    setState(() => _playing = playing);
  }

  static String _label(FastPixVideoCodec? codec) => switch (codec) {
    null => 'Auto',
    FastPixVideoCodec.h264 => 'H.264',
    FastPixVideoCodec.h265 => 'H.265',
  };

  @override
  Widget build(BuildContext context) {
    final error = _controller.lastError;
    final codecError =
        FastPixCodecErrorCode.values.any((code) => code.code == error?.code)
        ? error
        : null;
    // Shown only while it still describes what plays: the set codec is the
    // one that fell back, and the other one is playing.
    final fallback = widget.fallback;
    final warning =
        codecError == null &&
            fallback != null &&
            fallback.requestedCodec == PreferredLanguageSettings.savedCodec &&
            fallback.codec == _playing
        ? fallback
        : null;
    final levels = <String>[
      for (final level in _controller.getQualityLevels())
        if (!level.isAuto) level.label,
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                const Text(
                  'VIDEO CODEC',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
                const Spacer(),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  tooltip: 'Read again',
                  onPressed: _read,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            Text(
              'Set: ${_label(PreferredLanguageSettings.savedCodec)}   ·   '
              'Playing: ${codecError != null ? 'none' : _playing == null ? '—' : _label(_playing)}',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              codecError != null
                  ? '${codecError.message} (${codecError.code})'
                  : levels.isEmpty
                  ? 'Levels: not listed yet'
                  : 'Levels: ${levels.join(', ')}',
              style: TextStyle(
                fontSize: 12,
                color: codecError != null
                    ? Colors.redAccent
                    : AppColors.textSecondary,
              ),
            ),
            if (warning != null) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                warning.message,
                style: const TextStyle(fontSize: 12, color: Colors.amber),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
