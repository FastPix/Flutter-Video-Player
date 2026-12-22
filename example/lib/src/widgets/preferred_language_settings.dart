import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:flutter/material.dart';

import '../theme.dart';

/// The viewer's audio and subtitle language, set once for the whole app.
///
/// Lives on the first screen because it is an app setting, not a video's.
/// The SDK keeps a preferred language per player, as iOS and Android do, so
/// the app holds the choice here and each video screen gives it to its player
/// (`setPreferredAudioTrack` / `setPreferredSubtitleTrack`) when it opens.
///
/// Subtitles also have Auto (the video's DEFAULT=YES track, else its first)
/// and Off (`setSubtitlesOffByDefault`). The video codec is kept here too
/// (`setPreferredCodec`): Auto, H.264 or H.265, or any typed value, which is
/// Auto unless it names one of the two.
class PreferredLanguageSettings extends StatefulWidget {
  const PreferredLanguageSettings({super.key});

  /// What is saved now, for the video screen to show; null when none.
  static String? get savedAudio => _savedAudio;
  static String? get savedSubtitle => _savedSubtitle;

  /// Whether videos start with subtitles off.
  static bool get subtitlesOff => _subtitlesOff;

  /// The codec videos play in; null leaves it to the player.
  static FastPixVideoCodec? get savedCodec => _savedCodec;

  static FastPixVideoCodec? _savedCodec;
  static String? _savedAudio;
  static String? _savedSubtitle;
  static bool _subtitlesOff = false;

  @override
  State<PreferredLanguageSettings> createState() =>
      _PreferredLanguageSettingsState();
}

class _PreferredLanguageSettingsState extends State<PreferredLanguageSettings> {
  /// One-tap picks; any other language can be typed.
  static const List<String> _common = <String>[
    'English',
    'Hindi',
    'Spanish',
    'French',
    'Tamil',
    'Telugu',
  ];

  late final TextEditingController _audioField = TextEditingController(
    text: PreferredLanguageSettings._savedAudio ?? '',
  );
  late final TextEditingController _subtitleField = TextEditingController(
    text: PreferredLanguageSettings._savedSubtitle ?? '',
  );
  late final TextEditingController _codecField = TextEditingController(
    text: _codecLabel(PreferredLanguageSettings._savedCodec),
  );

  /// One-tap codec picks; any other value can be typed.
  static const List<String> _codecOptions = <String>['Auto', 'H.264', 'H.265'];

  /// The names a typed codec is read by. Anything else is automatic.
  static const Map<String, FastPixVideoCodec> _codecNames = {
    'h264': FastPixVideoCodec.h264,
    'h.264': FastPixVideoCodec.h264,
    'avc': FastPixVideoCodec.h264,
    'avc1': FastPixVideoCodec.h264,
    'h265': FastPixVideoCodec.h265,
    'h.265': FastPixVideoCodec.h265,
    'hevc': FastPixVideoCodec.h265,
    'hvc1': FastPixVideoCodec.h265,
    'hev1': FastPixVideoCodec.h265,
  };

  static String _codecLabel(FastPixVideoCodec? codec) => switch (codec) {
    null => 'Auto',
    FastPixVideoCodec.h264 => 'H.264',
    FastPixVideoCodec.h265 => 'H.265',
  };

  @override
  void dispose() {
    _audioField.dispose();
    _subtitleField.dispose();
    _codecField.dispose();
    super.dispose();
  }

  /// Save [value] (or what is typed) as the audio language; empty clears it.
  void _saveAudio([String? value]) {
    if (value != null) _audioField.text = value;
    final v = _audioField.text.trim();
    final saved = v.isEmpty ? null : v;
    setState(() => PreferredLanguageSettings._savedAudio = saved);
    _confirm('Audio language', saved);
  }

  /// Save [value] (or what is typed) as the subtitle language; empty clears
  /// it.
  void _saveSubtitle([String? value]) {
    if (value != null) _subtitleField.text = value;
    final v = _subtitleField.text.trim();
    final saved = v.isEmpty ? null : v;
    setState(() {
      PreferredLanguageSettings._savedSubtitle = saved;
      PreferredLanguageSettings._subtitlesOff = false;
    });
    _confirm('Subtitle language', saved);
  }

  /// Save [value] (or what is typed) as the video codec. Empty, `auto` and
  /// any value that is not H.264 or H.265 save automatic.
  void _saveCodec([String? value]) {
    if (value != null) _codecField.text = value;
    final typed = _codecField.text.trim();
    final key = typed.toLowerCase();
    final codec = _codecNames[key];
    final known = codec != null || key.isEmpty || key == 'auto';
    if (key.isEmpty) _codecField.text = 'Auto';
    setState(() => PreferredLanguageSettings._savedCodec = codec);
    FocusScope.of(context).unfocus();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(
            known
                ? 'Video codec saved: ${_codecLabel(codec)} — videos you '
                    'open play in it'
                : '"$typed" is not H.264 or H.265 — Auto is used',
          ),
        ),
      );
  }

  /// Start videos with subtitles off; the saved language is cleared.
  void _subtitlesOff() {
    _subtitleField.clear();
    setState(() {
      PreferredLanguageSettings._savedSubtitle = null;
      PreferredLanguageSettings._subtitlesOff = true;
    });
    FocusScope.of(context).unfocus();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          duration: Duration(seconds: 2),
          content: Text('Subtitles off — videos you open start without them'),
        ),
      );
  }

  void _confirm(String what, String? saved) {
    FocusScope.of(context).unfocus();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(
            saved == null
                ? '$what cleared — videos start on their default or first '
                    'track'
                : '$what saved: $saved — videos you open start in it',
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              'PREFERRED LANGUAGE — ALL VIDEOS',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            _section(
              title: 'Audio',
              field: _audioField,
              saved: PreferredLanguageSettings._savedAudio,
              onSave: _saveAudio,
            ),
            const SizedBox(height: 12),
            _section(
              title: 'Subtitles',
              field: _subtitleField,
              saved: PreferredLanguageSettings._subtitlesOff
                  ? 'Off'
                  : PreferredLanguageSettings._savedSubtitle,
              onSave: _saveSubtitle,
              leading: <Widget>[
                ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: const Text(
                    'Auto (first track)',
                    style: TextStyle(fontSize: 12),
                  ),
                  selected: !PreferredLanguageSettings._subtitlesOff &&
                      PreferredLanguageSettings._savedSubtitle == null,
                  onSelected: (_) => _saveSubtitle(''),
                ),
                ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: const Text('Off', style: TextStyle(fontSize: 12)),
                  selected: PreferredLanguageSettings._subtitlesOff,
                  onSelected: (_) => _subtitlesOff(),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _section(
              title: 'Video codec',
              field: _codecField,
              saved: _codecLabel(PreferredLanguageSettings._savedCodec),
              onSave: _saveCodec,
              hint: 'Any value — e.g. h264, h265, hevc, avc, auto, av1',
              options: _codecOptions,
            ),
          ],
        ),
      ),
    );
  }

  Widget _section({
    required String title,
    required TextEditingController field,
    required String? saved,
    required void Function([String? value]) onSave,
    List<Widget> leading = const <Widget>[],
    String hint = 'Any language — e.g. English, Hindi, en, hi',
    List<String> options = _common,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Text(
              title,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const Spacer(),
            Text(
              'Saved: ${saved ?? (leading.isEmpty ? 'none' : 'Auto')}',
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: <Widget>[
            Expanded(
              child: TextField(
                controller: field,
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: hint,
                  hintStyle: const TextStyle(fontSize: 12),
                  border: const OutlineInputBorder(),
                ),
                onSubmitted: (_) => onSave(),
              ),
            ),
            const SizedBox(width: 6),
            FilledButton.tonal(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              onPressed: () => onSave(),
              child: const Text('Save', style: TextStyle(fontSize: 12)),
            ),
            const SizedBox(width: 6),
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              onPressed: () => onSave(''),
              child: const Text('Clear', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: <Widget>[
            ...leading,
            for (final option in options)
              ChoiceChip(
                visualDensity: VisualDensity.compact,
                label: Text(option, style: const TextStyle(fontSize: 12)),
                selected: saved?.toLowerCase() == option.toLowerCase(),
                onSelected: (_) => onSave(option),
              ),
          ],
        ),
      ],
    );
  }
}
