import 'package:better_player_plus/better_player_plus.dart';

/// The engine's subtitle settings, with a compact size for a portrait player.
///
/// The engine draws captions at a fixed 14pt, 20pt above the bottom edge (50pt
/// while the controls are up). Those are fullscreen numbers: in a portrait
/// player ~220pt tall the text wrapped onto extra lines and stacked up from
/// that inset to the middle of the video.
///
/// The settings sit on a **final** field of `BetterPlayerConfiguration`, fixed
/// when the player is born, and one player is drawn both inline and
/// fullscreen — so a fixed number cannot be right for both. These are read
/// through getters instead, and answer from [isCompact], which the controller
/// binds once the player is in hand. The engine reads [bottomPadding] on every
/// frame and [fontSize] when it builds its caption drawer, which it does
/// separately inline and in the fullscreen route.
///
/// One instance per player, so each is bound to its own. Unbound, it is the
/// engine's own defaults.
class FastPixSubtitlesConfiguration extends BetterPlayerSubtitlesConfiguration {
  FastPixSubtitlesConfiguration();

  /// The text size in a compact player, against the engine's 14pt.
  static const double compactFontSize = 12;

  /// The inset from the bottom edge in a compact player, against the engine's
  /// 20pt. The engine adds its own 30pt while the controls are up.
  static const double compactBottomPadding = 8;

  /// Whether the player is drawn compact right now.
  bool Function()? isCompact;

  bool get _compact => isCompact?.call() ?? false;

  @override
  double get fontSize => _compact ? compactFontSize : super.fontSize;

  @override
  double get bottomPadding =>
      _compact ? compactBottomPadding : super.bottomPadding;
}
