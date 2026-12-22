import 'package:better_player_plus/better_player_plus.dart';
import 'package:flutter/widgets.dart';

import 'fastpix_drm_surface_layer.dart';

/// What every engine player draws in its `overlay` slot: directly above the
/// video and below the engine's subtitles and controls, inline and fullscreen
/// alike.
///
/// On Android that is the Widevine L1 SurfaceView, which decides for itself,
/// per source, whether to draw — and draws nothing on an L3 device or for a
/// source that is not Widevine. Everywhere else it is nothing at all.
///
/// Const and parameter-free on purpose: it finds the player it is drawn in at
/// build time, so a warmed player built long before any source was chosen
/// draws it too, and the overlay never differs between a warmed player and
/// the playback adopting it.
class FastPixEngineOverlay extends StatelessWidget {
  const FastPixEngineOverlay({super.key});

  @override
  Widget build(BuildContext context) {
    if (!FastPixDrmSurfaceLayer.appliesOnThisPlatform) {
      return const SizedBox.shrink();
    }
    // Looked up directly rather than through `BetterPlayerController.of`,
    // which asserts the provider exists instead of answering null.
    final engine =
        context
            .dependOnInheritedWidgetOfExactType<
              BetterPlayerControllerProvider
            >()
            ?.controller;
    if (engine == null) return const SizedBox.shrink();
    return FastPixDrmSurfaceLayer(engine: engine);
  }
}
