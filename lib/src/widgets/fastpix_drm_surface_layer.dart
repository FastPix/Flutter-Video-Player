import 'dart:async';
import 'dart:io';

import 'package:better_player_plus/better_player_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../utils/fastpix_prerender_channel.dart';
import '../utils/fastpix_widevine_bridge.dart';

/// Shows a Widevine L1 player's video on a native SurfaceView.
///
/// ## Why
///
/// An L1 session decodes on a secure decoder whose output a Flutter texture
/// cannot show, so the engine's own video widget would be black. This puts
/// the native `fastpix/drm_surface` view (`FastPixDrmSurfaceViewFactory.kt`)
/// over the video instead. It is drawn from `FastPixEngineOverlay` — the
/// engine's `overlay` slot, directly above the video and inside the same
/// `AspectRatio` — so it covers the video inline and in fullscreen alike, with
/// the subtitles and controls still above it.
///
/// ## When
///
/// Only on Android, only when [FastPixWidevineBridge.l1Active] — the device is
/// L1 *and* the session patch is installed — and only while the engine's
/// current source is Widevine. Everywhere else it draws nothing, and the
/// engine's texture shows the video exactly as before.
///
/// ## How it is laid out
///
/// The view fills the player box untransformed. A SurfaceView's picture is
/// composited by the system, not drawn by Flutter, so a `FittedBox` or other
/// transform would not move it correctly; the native view fits the video
/// inside the box itself, from the [fit] passed at creation. Hybrid
/// composition (`initExpensiveAndroidView`) keeps the real SurfaceView in the
/// view hierarchy — the other modes copy it into a texture, which is black for
/// L1 video again. It never takes a touch: the controls above it do.
class FastPixDrmSurfaceLayer extends StatefulWidget {
  const FastPixDrmSurfaceLayer({super.key, required this.engine});

  /// The engine player whose video this shows.
  final BetterPlayerController engine;

  /// The native view type, registered by the Android plugin.
  static const String viewType = 'fastpix/drm_surface';

  /// Lifts the Android-only check so a test can exercise the rest.
  @visibleForTesting
  static bool debugApplyOnEveryPlatform = false;

  /// Whether this platform can draw the layer at all: Android only.
  static bool get appliesOnThisPlatform =>
      Platform.isAndroid || debugApplyOnEveryPlatform;

  /// Replaces the platform view, which `flutter test` cannot create.
  @visibleForTesting
  static Widget Function(int textureId, String fit)? debugViewBuilder;

  /// Whether the SurfaceView is drawn for a player.
  @visibleForTesting
  static bool shows({
    required bool android,
    required bool l1Active,
    required BetterPlayerDrmType? drmType,
  }) => android && l1Active && drmType == BetterPlayerDrmType.widevine;

  /// The fit's name for the native view, which maps it to a resize mode.
  @visibleForTesting
  static String fitName(BoxFit fit) => switch (fit) {
    BoxFit.cover => 'cover',
    BoxFit.fill => 'fill',
    _ => 'contain',
  };

  @override
  State<FastPixDrmSurfaceLayer> createState() => _FastPixDrmSurfaceLayerState();
}

class _FastPixDrmSurfaceLayerState extends State<FastPixDrmSurfaceLayer> {
  /// How long to wait for the engine's player id after a source is set: the
  /// engine reports none when it arrives, so it is polled once per frame.
  static const Duration _textureIdPoll = Duration(milliseconds: 16);
  static const int _textureIdMaxPolls = 300;

  // Typed loosely: the engine does not export its event or video controller
  // types. Only listening is needed.
  StreamSubscription<Object?>? _events;
  Listenable? _video;
  Timer? _textureIdWait;
  int _textureIdPolls = 0;

  bool _shows = false;
  int? _textureId;
  String _fit = 'contain';

  @override
  void initState() {
    super.initState();
    _subscribe();
    _evaluate();
  }

  @override
  void didUpdateWidget(FastPixDrmSurfaceLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.engine, widget.engine)) {
      _unsubscribe();
      _subscribe();
      _evaluate();
    }
  }

  @override
  void dispose() {
    _unsubscribe();
    super.dispose();
  }

  void _subscribe() {
    // The engine posts setupDataSource *before* it stores the new source, so
    // the answer is read a microtask later, once it has.
    _events = widget.engine.controllerEventStream.listen(
      (_) => scheduleMicrotask(_evaluate),
    );
  }

  void _unsubscribe() {
    _events?.cancel();
    _events = null;
    _video?.removeListener(_evaluate);
    _video = null;
    _stopWaitingForTextureId();
  }

  /// Follows the engine's video controller, which it builds on the first
  /// source, so a new player id or video state is noticed.
  void _followVideoController() {
    final video = widget.engine.videoPlayerController;
    if (identical(video, _video)) return;
    _video?.removeListener(_evaluate);
    _video = video;
    video?.addListener(_evaluate);
  }

  void _evaluate() {
    if (!mounted) return;
    _followVideoController();
    final engine = widget.engine;
    final shows = FastPixDrmSurfaceLayer.shows(
      android: FastPixDrmSurfaceLayer.appliesOnThisPlatform,
      l1Active: FastPixWidevineBridge.l1Active,
      drmType: engine.betterPlayerDataSource?.drmConfiguration?.drmType,
    );
    final textureId = fastPixEngineTextureId(engine);
    final fit = FastPixDrmSurfaceLayer.fitName(engine.getFit());

    if (shows && textureId == null) {
      _waitForTextureId();
    } else {
      _stopWaitingForTextureId();
    }
    if (shows == _shows && textureId == _textureId && fit == _fit) return;
    setState(() {
      _shows = shows;
      _textureId = textureId;
      _fit = fit;
    });
  }

  void _waitForTextureId() {
    if (_textureIdWait != null) return;
    _textureIdPolls = 0;
    _textureIdWait = Timer.periodic(_textureIdPoll, (_) {
      if (++_textureIdPolls > _textureIdMaxPolls) {
        _stopWaitingForTextureId();
        return;
      }
      _evaluate();
    });
  }

  void _stopWaitingForTextureId() {
    _textureIdWait?.cancel();
    _textureIdWait = null;
  }

  @override
  Widget build(BuildContext context) {
    final textureId = _textureId;
    if (!_shows || textureId == null) return const SizedBox.shrink();
    final debug = FastPixDrmSurfaceLayer.debugViewBuilder;
    return IgnorePointer(
      child: ExcludeSemantics(
        child: KeyedSubtree(
          // A new player or fit is a new native view.
          key: ValueKey<String>('fastpix_drm_surface_${textureId}_$_fit'),
          child:
              debug != null
                  ? debug(textureId, _fit)
                  : _platformView(textureId, _fit),
        ),
      ),
    );
  }

  Widget _platformView(int textureId, String fit) => PlatformViewLink(
    viewType: FastPixDrmSurfaceLayer.viewType,
    surfaceFactory:
        (context, controller) => AndroidViewSurface(
          controller: controller as AndroidViewController,
          gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
          hitTestBehavior: PlatformViewHitTestBehavior.transparent,
        ),
    onCreatePlatformView:
        (params) =>
            PlatformViewsService.initExpensiveAndroidView(
                id: params.id,
                viewType: FastPixDrmSurfaceLayer.viewType,
                layoutDirection: TextDirection.ltr,
                creationParams: <String, Object>{
                  'textureId': textureId,
                  'fit': fit,
                },
                creationParamsCodec: const StandardMessageCodec(),
              )
              ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
              ..create(),
  );
}
