import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:flutter/material.dart';

import '../theme.dart';

/// Test panel for Playback Rate, Mute and Volume.
///
/// Buttons for every new method, the current state read back from the
/// controller, and a log of every `playbackRateChanged` and
/// `fastPixVolumeDidChange` event. Press the phone's volume buttons to see
/// `system` events; switch "Observe hardware volume" off to remove the
/// listener and confirm they stop.
class VolumeSpeedTestPanel extends StatefulWidget {
  const VolumeSpeedTestPanel({super.key, required this.controller});

  final FastPixPlayerController controller;

  @override
  State<VolumeSpeedTestPanel> createState() => _VolumeSpeedTestPanelState();
}

class _VolumeSpeedTestPanelState extends State<VolumeSpeedTestPanel> {
  static const int _maxLog = 30;

  final List<String> _log = <String>[];
  bool _observing = true;

  FastPixPlayerController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _controller.addEventListener(
      FastPixPlayerEventTypes.playbackRateChanged,
      _onRate,
    );
    _controller.addEventListener(
      FastPixPlayerEventTypes.fastPixVolumeDidChange,
      _onVolume,
    );
    _controller.addEventListener(FastPixPlayerEventTypes.ready, _onReady);
  }

  @override
  void dispose() {
    _controller.removeEventListener(
      FastPixPlayerEventTypes.playbackRateChanged,
      _onRate,
    );
    _controller.removeEventListener(
      FastPixPlayerEventTypes.fastPixVolumeDidChange,
      _onVolume,
    );
    _controller.removeEventListener(FastPixPlayerEventTypes.ready, _onReady);
    super.dispose();
  }

  void _onRate(FastPixPlayerEvent event) {
    final rate = (event as FastPixPlaybackRateChangedEvent).rate;
    _add('RATE ${_x(rate)}');
  }

  void _onVolume(FastPixPlayerEvent event) {
    final e = event as FastPixVolumeDidChangeEvent;
    _add(
      '${e.isSystemChange ? 'SYSTEM' : 'APP   '} '
      'volume=${e.volume.toStringAsFixed(2)} muted=${e.isMuted}',
    );
  }

  // A new source: the speed and volume should carry over with no event.
  void _onReady(FastPixPlayerEvent _) => _add(
    '— new source: speed ${_x(_controller.playbackRate)}, '
    'volume ${_controller.getCurrentVolume().toStringAsFixed(2)}, '
    'muted ${_controller.isMuted()}',
  );

  void _add(String line) {
    if (!mounted) return;
    final now = TimeOfDay.now();
    final s = DateTime.now().second.toString().padLeft(2, '0');
    final ms = (DateTime.now().millisecond ~/ 10).toString().padLeft(2, '0');
    setState(() {
      _log.insert(0, '${now.format(context)}:$s.$ms  $line');
      if (_log.length > _maxLog) _log.removeLast();
    });
  }

  void _setObserving(bool value) {
    setState(() => _observing = value);
    if (value) {
      _controller.addEventListener(
        FastPixPlayerEventTypes.fastPixVolumeDidChange,
        _onVolume,
      );
      _add('listener added — hardware observer on');
    } else {
      _controller.removeEventListener(
        FastPixPlayerEventTypes.fastPixVolumeDidChange,
        _onVolume,
      );
      _add('listener removed — expect no more events');
    }
  }

  static String _x(double rate) => '${rate}x';

  Future<void> _run(String label, Future<Object?> Function() action) async {
    final result = await action();
    _add('$label → ${result ?? 'done'}');
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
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
            'VOLUME & SPEED TEST',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Speed ${_x(c.playbackRate)}   ·   '
            'Volume ${c.getCurrentVolume().toStringAsFixed(2)}   ·   '
            'Muted ${c.isMuted()}',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          _row(<Widget>[
            _button('Speed −', () => _run('decrementPlaybackRate', c.decrementPlaybackRate)),
            _button('Speed +', () => _run('incrementPlaybackRate', c.incrementPlaybackRate)),
            _button('Reset 1.0x', () => _run('resetPlaybackRate', c.resetPlaybackRate)),
            // Not a supported speed: plays at the closest one, 1.25x.
            _button('Set 1.2x', () => _run('setPlaybackRate(1.2)', () => c.setPlaybackRate(1.2))),
          ]),
          const SizedBox(height: 6),
          // Mute/unmute is the player's own mute icon; this sets an exact value.
          _row(<Widget>[
            _button('Vol 0.3', () => _run('setVolume(0.3)', () => c.setVolume(0.3))),
          ]),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text(
              'Observe hardware volume',
              style: TextStyle(fontSize: 13),
            ),
            value: _observing,
            onChanged: _setObserving,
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
            height: 180,
            width: double.infinity,
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(4),
            ),
            child: _log.isEmpty
                ? const Text(
                    'Tap a button or press the volume buttons',
                    style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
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

  Widget _row(List<Widget> children) => Wrap(
    spacing: 6,
    runSpacing: 6,
    children: children,
  );

  Widget _button(String label, VoidCallback onPressed) => FilledButton.tonal(
    style: FilledButton.styleFrom(
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 12),
    ),
    onPressed: onPressed,
    child: Text(label, style: const TextStyle(fontSize: 12)),
  );
}
