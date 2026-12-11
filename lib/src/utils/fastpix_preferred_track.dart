import 'fastpix_language_names.dart';

/// The first of [tracks] that the saved language [preferred] names, or null.
///
/// iOS matches the track's language name ("English") and Android also its
/// language code ("en"), so both are accepted here, case-insensitively: a
/// track matches when its label or its language code is [preferred]. Exact
/// matches win; failing those, a code matches by its primary subtag, so
/// "en" finds an "en-US" track and "en-US" an "en" one; and last, as on
/// Android, a code and a language's English name find each other ("hi" a
/// track labelled "Hindi", "Hindi" a track whose code is "hi").
T? fastPixPreferredTrack<T>(
  List<T> tracks,
  String preferred, {
  required String? Function(T track) label,
  required String? Function(T track) language,
}) {
  final wanted = _normalize(preferred);
  if (wanted == null) return null;
  for (final track in tracks) {
    if (_normalize(label(track)) == wanted ||
        _normalize(language(track)) == wanted) {
      return track;
    }
  }
  final wantedPrimary = _primary(wanted);
  for (final track in tracks) {
    final code = _normalize(language(track));
    if (code != null && _primary(code) == wantedPrimary) return track;
  }
  // A code against a name, either way round.
  final wantedName = fastPixLanguageKey(wantedPrimary) ?? wanted;
  for (final track in tracks) {
    final code = _normalize(language(track));
    final trackName = code == null ? null : fastPixLanguageKey(code);
    if (trackName == wantedName || _normalize(label(track)) == wantedName) {
      return track;
    }
  }
  return null;
}

String? _normalize(String? value) {
  final v = value?.trim().toLowerCase();
  return (v == null || v.isEmpty) ? null : v;
}

String _primary(String code) => code.split(RegExp('[-_]')).first;
