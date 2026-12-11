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
/// and Off (`setSubtitlesOffByDefault`).
class PreferredLanguageSettings extends StatefulWidget {
  const PreferredLanguageSettings({super.key});

  /// What is saved now, for the video screen to show; null when none.
  static String? get savedAudio => _savedAudio;
  static String? get savedSubtitle => _savedSubtitle;

  /// Whether videos start with subtitles off.
  static bool get subtitlesOff => _subtitlesOff;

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

  @override
  void dispose() {
    _audioField.dispose();
    _subtitleField.dispose();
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
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: 'Any language — e.g. English, Hindi, en, hi',
                  hintStyle: TextStyle(fontSize: 12),
                  border: OutlineInputBorder(),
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
            for (final language in _common)
              ChoiceChip(
                visualDensity: VisualDensity.compact,
                label: Text(language, style: const TextStyle(fontSize: 12)),
                selected: saved?.toLowerCase() == language.toLowerCase(),
                onSelected: (_) => onSave(language),
              ),
          ],
        ),
      ],
    );
  }
}
