import 'dart:async';

import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Mute icon and volume slider for the **player** volume.
///
/// Built on the public API only, and showing only the player's own state:
///
/// - the icon is `isMuted()`; tapping it calls `toggleMute()`;
/// - the slider is `getCurrentVolume()`; dragging it calls `setVolume()`;
/// - both follow every app-side change (`fastPixVolumeDidChange` with
///   `isSystemChange: false`), from this control or anywhere else.
///
/// The phone's volume keys change the device volume, not the player's, so
/// they never move the slider, never show muted and never unmute: a device
/// volume of 0 is not the player being muted. What is heard is the two
/// volumes multiplied.
class FastPixVolumeControl extends StatefulWidget {
  const FastPixVolumeControl({
    super.key,
    required this.controller,
    this.alwaysShowSlider = true,
  });

  final FastPixPlayerController controller;

  /// False shows the mute icon alone, with a vertical volume slider that drops
  /// down under it over the video, like a menu: long-press the icon (without
  /// muting), or unmute. It closes after
  /// [_FastPixVolumeControlState._sliderTimeout] without use, on mute, or on
  /// a tap anywhere else. True shows a horizontal slider beside the icon all
  /// the time.
  final bool alwaysShowSlider;

  @override
  State<FastPixVolumeControl> createState() => _FastPixVolumeControlState();
}

class _FastPixVolumeControlState extends State<FastPixVolumeControl> {
  /// The player volume and mute state, shared with the open pop-up so it
  /// follows changes made anywhere while it is showing.
  late final ValueNotifier<double> _volume;
  late bool _muted;

  final GlobalKey _iconKey = GlobalKey();
  _VolumePopupRoute? _popup;
  Timer? _hideTimer;
  static const Duration _sliderTimeout = Duration(seconds: 3);

  FastPixPlayerController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _volume = ValueNotifier<double>(_controller.getCurrentVolume());
    _muted = _controller.isMuted();
    _controller.addEventListener(
      FastPixPlayerEventTypes.fastPixVolumeDidChange,
      _onVolume,
    );
  }

  @override
  void dispose() {
    _closePopup();
    _controller.removeEventListener(
      FastPixPlayerEventTypes.fastPixVolumeDidChange,
      _onVolume,
    );
    _volume.dispose();
    super.dispose();
  }

  /// Open the vertical pop-up under the icon, or keep it open for another
  /// [_sliderTimeout].
  void _openPopup() {
    if (widget.alwaysShowSlider || !mounted || _muted) return;
    _restartHideTimer();
    if (_popup != null) return;
    final box = _iconKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final anchor = box.localToGlobal(Offset.zero) & box.size;
    final route = _VolumePopupRoute(
      anchor: anchor,
      volume: _volume,
      onChanged: _setVolume,
    );
    _popup = route;
    Navigator.of(context).push(route).whenComplete(() {
      if (identical(_popup, route)) {
        _popup = null;
        _hideTimer?.cancel();
      }
    });
  }

  void _closePopup() {
    _hideTimer?.cancel();
    final route = _popup;
    _popup = null;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  void _restartHideTimer() {
    _hideTimer?.cancel();
    _hideTimer = Timer(_sliderTimeout, _closePopup);
  }

  void _setVolume(double value) {
    _volume.value = value;
    _controller.setVolume(value);
    // Kept open while the viewer drags.
    _restartHideTimer();
  }

  Future<void> _onIconPressed() async {
    final wasMuted = _controller.isMuted();
    await _controller.toggleMute();
    // Unmuting opens the slider to set the level; muting closes it.
    wasMuted ? _openPopup() : _closePopup();
  }

  void _onVolume(FastPixPlayerEvent event) {
    final e = event as FastPixVolumeDidChangeEvent;
    debugPrint(
      'VOLUME ${e.isSystemChange ? 'SYSTEM' : 'APP'} '
      'volume=${e.volume.toStringAsFixed(2)} muted=${e.isMuted} '
      'playerMuted=${_controller.isMuted()}',
    );
    // Device volume (the phone's keys) is not the player's: logged, not shown.
    if (e.isSystemChange || !mounted) return;
    _volume.value = e.volume;
    if (e.isMuted) _closePopup();
    setState(() => _muted = e.isMuted);
  }

  @override
  Widget build(BuildContext context) {
    final icon = Icon(
      _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
    );
    final label = _muted ? 'Unmute' : 'Mute';

    if (!widget.alwaysShowSlider) {
      // A top-bar button, sized like the menus beside it. Tap mutes or
      // unmutes; long-press opens the slider without muting. No tooltip: on a
      // phone it would take the long-press.
      return Semantics(
        label: '$label. Long-press for volume.',
        child: GestureDetector(
          key: _iconKey,
          onLongPress: _openPopup,
          child: IconButton(
            color: Colors.white,
            icon: icon,
            onPressed: _onIconPressed,
          ),
        ),
      );
    }

    // Its own row under the timeline: kept short so it sits close under the
    // seek bar instead of adding a full 48px touch row.
    return SizedBox(
      height: 28,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            color: Colors.white,
            iconSize: 22,
            padding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 40, minHeight: 28),
            icon: icon,
            tooltip: label,
            onPressed: _controller.toggleMute,
          ),
          SizedBox(
            width: 120,
            child: ValueListenableBuilder<double>(
              valueListenable: _volume,
              builder: (context, volume, _) => _VolumeSlider(
                value: volume,
                onChanged: (value) {
                  _volume.value = value;
                  _controller.setVolume(value);
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The slider itself, styled for the dark controls.
class _VolumeSlider extends StatelessWidget {
  const _VolumeSlider({required this.value, required this.onChanged});

  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 2,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
        activeTrackColor: Colors.white,
        inactiveTrackColor: Colors.white38,
        thumbColor: Colors.white,
      ),
      child: Slider(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        value: value.clamp(0.0, 1.0),
        onChanged: onChanged,
      ),
    );
  }
}

/// The vertical volume slider, dropped down under the icon over the video.
///
/// A route like the other menus: it sits above the controls without moving
/// the top bar, a tap anywhere else or the back button closes it, and taps on
/// it never reach the controls' tap-to-hide.
class _VolumePopupRoute extends PopupRoute<void> {
  _VolumePopupRoute({
    required this.anchor,
    required this.volume,
    required this.onChanged,
  });

  /// The icon's box, in global coordinates.
  final Rect anchor;
  final ValueListenable<double> volume;
  final ValueChanged<double> onChanged;

  /// Top is 100%, bottom 0%.
  static const double _trackLength = 100;
  static const double _width = 40;
  static const double _gap = 4;
  static const double _margin = 8;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Close volume';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 120);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final screen = MediaQuery.sizeOf(context);
    final top = anchor.bottom + _gap;
    // Shorter when there is not room below the icon (a short landscape box).
    final track = (screen.height - top - _margin - 16).clamp(
      48.0,
      _trackLength,
    );
    final left = (anchor.center.dx - _width / 2).clamp(
      _margin,
      screen.width - _width - _margin,
    );

    return FadeTransition(
      opacity: animation,
      child: Stack(
        children: [
          Positioned(
            left: left,
            top: top,
            child: Material(
              color: Colors.black87,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: SizedBox(
                  width: _width,
                  height: track,
                  child: RotatedBox(
                    // A horizontal slider turned so its end is at the top.
                    quarterTurns: 3,
                    child: ValueListenableBuilder<double>(
                      valueListenable: volume,
                      builder: (context, value, _) =>
                          _VolumeSlider(value: value, onChanged: onChanged),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
