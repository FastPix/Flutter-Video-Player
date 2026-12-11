import 'package:better_player_plus/better_player_plus.dart';

import '../utils/fastpix_language_names.dart';

/// A single selectable audio track, in FastPix-owned terms.
///
/// Wraps the engine's `BetterPlayerAsmsAudioTrack` so a custom audio menu never
/// touches an engine type (Principle 4).
class FastPixAudioTrack {
  /// Stable identifier used to select this track. The engine keys audio tracks
  /// by an integer index; it is stringified here so the public model carries no
  /// engine-specific numeric convention.
  final String id;

  /// Human-readable label, e.g. `English (Director's commentary)`. Null when
  /// the stream declared none.
  final String? label;

  /// BCP-47 / ISO language code, e.g. `en`. Null when the stream declared none.
  final String? language;

  /// The language's English name, e.g. `Hindi` for `hi`, as iOS and Android
  /// give it. Derived from [language] for common languages; null when the code
  /// is missing or not one of them.
  String? get languageName => fastPixLanguageName(language);

  /// Whether this is the track playing now, as iOS's and Android's
  /// `isSelected`. True only in a list from `getAudioTracks()` or the track
  /// from `getCurrentAudioTrack()`, read at that moment.
  final bool isSelected;

  /// Whether the manifest marks this track as its default (`DEFAULT=YES`), as
  /// iOS's and Android's `isDefault`.
  final bool isDefault;

  const FastPixAudioTrack({
    required this.id,
    this.label,
    this.language,
    this.isSelected = false,
    this.isDefault = false,
  });

  /// Build from an engine track. [index] is the position in the engine's audio
  /// track list, which is what selection is ultimately keyed on.
  factory FastPixAudioTrack.fromAsmsAudioTrack(
    BetterPlayerAsmsAudioTrack track,
    int index,
  ) {
    return FastPixAudioTrack(
      id: (track.id ?? index).toString(),
      label: track.label,
      language: track.language,
      isDefault: track.isDefault ?? false,
    );
  }

  /// The same track whether or not it is playing: [isSelected] and
  /// [isDefault] describe it and are not part of what it is, so a
  /// track read before it was selected still selects it afterwards.
  @override
  bool operator ==(Object other) =>
      other is FastPixAudioTrack &&
      other.id == id &&
      other.label == label &&
      other.language == language;

  @override
  int get hashCode => Object.hash(id, label, language);

  @override
  String toString() =>
      'FastPixAudioTrack(id: $id, label: $label, language: $language, '
      'languageName: $languageName, isSelected: $isSelected, '
      'isDefault: $isDefault)';
}
