import 'dart:async';

import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:fastpix_video_player/src/managers/fastpix_volume_manager.dart';
import 'package:flutter_test/flutter_test.dart';

/// Playback Rate, Mute and Volume: the managers' logic without a live player.
void main() {
  group('playback rate stepping', () {
    late List<double> rates;
    late FastPixPlaybackRateManager manager;

    setUp(() {
      rates = <double>[];
      final events = FastPixPlayerEventManager()
        ..addEventListener(
          FastPixPlayerEventTypes.playbackRateChanged,
          (e) => rates.add((e as FastPixPlaybackRateChangedEvent).rate),
        );
      manager = FastPixPlaybackRateManager(() => null, events);
    });

    test('increment steps through the supported speeds and stops at 2.0',
        () async {
      final applied = <double>[];
      for (var i = 0; i < 6; i++) {
        applied.add(await manager.increment());
      }
      expect(applied, [1.25, 1.5, 1.75, 2.0, 2.0, 2.0]);
      // No event once the speed stops changing.
      expect(rates, [1.25, 1.5, 1.75, 2.0]);
    });

    test('every speed change, and only a change, notifies the controller',
        () async {
      var notified = 0;
      final notifying = FastPixPlaybackRateManager(
        () => null,
        FastPixPlayerEventManager(),
        onChanged: () => notified++,
      );
      await notifying.increment(); // 1.25
      await notifying.increment(); // 1.5
      expect(notified, 2);
      await notifying.setRate(1.5); // unchanged
      expect(notified, 2);
      await notifying.reset(); // 1.0
      expect(notified, 3);
    });

    test('decrement steps down and stops at 0.25', () async {
      final applied = <double>[];
      for (var i = 0; i < 5; i++) {
        applied.add(await manager.decrement());
      }
      expect(applied, [0.75, 0.5, 0.25, 0.25, 0.25]);
      expect(rates, [0.75, 0.5, 0.25]);
    });

    test('a speed not in the list is set to the closest supported one, as on '
        'Android', () async {
      expect(await manager.setRate(1.2), 1.25);
      expect(manager.rate, 1.25);
      expect(await manager.setRate(1.1), 1.0);
      expect(await manager.setRate(0.6), 0.5);
      expect(await manager.setRate(1.9), 2.0);
      // Halfway: the lower speed, as Android's closest-speed search.
      expect(await manager.setRate(1.125), 1.0);
      expect(await manager.setRate(5.0), 2.0);
      expect(await manager.setRate(0.0), 0.25);
      expect(await manager.setRate(-1.0), 0.25);
      // Only real changes are reported: 1.25, 1.0, 0.5, 2.0, 1.0, 2.0, 0.25.
      expect(rates, [1.25, 1.0, 0.5, 2.0, 1.0, 2.0, 0.25]);
    });

    test('stepping from a rounded speed moves one supported speed', () async {
      await manager.setRate(1.2); // 1.25
      expect(await manager.increment(), 1.5);
      await manager.setRate(1.2); // 1.25
      expect(await manager.decrement(), 1.0);
    });

    test('reset returns to 1.0 and emits only when it changed', () async {
      await manager.setRate(1.5);
      rates.clear();
      await manager.reset();
      expect(manager.rate, 1.0);
      expect(rates, [1.0]);
      await manager.reset();
      expect(rates, [1.0]);
    });

    test('the speed is kept across a source change', () async {
      await manager.setRate(1.5);
      manager.resetForNewSource();
      expect(manager.rate, 1.5);
    });

    test('quick steps build on each other instead of repeating', () async {
      await Future.wait([manager.increment(), manager.increment()]);
      expect(manager.rate, 1.5);
      expect(rates, [1.25, 1.5]);
    });
  });

  group('volume', () {
    late List<FastPixVolumeDidChangeEvent> events;
    late StreamController<double> device;
    late FastPixPlayerEventManager eventManager;
    late FastPixVolumeManager manager;

    setUp(() {
      events = <FastPixVolumeDidChangeEvent>[];
      device = StreamController<double>.broadcast();
      eventManager = FastPixPlayerEventManager()
        ..addEventListener(
          FastPixPlayerEventTypes.fastPixVolumeDidChange,
          (e) => events.add(e as FastPixVolumeDidChangeEvent),
        );
      manager = FastPixVolumeManager(
        () => null,
        eventManager,
        deviceVolumeChanges: () => device.stream,
      );
    });

    tearDown(() async {
      manager.dispose();
      await device.close();
    });

    test('starts unmuted at full volume', () {
      expect(manager.isMuted, false);
      expect(manager.volume, 1.0);
    });

    test('toggleMute mutes and restores the previous volume', () async {
      await manager.setVolume(0.6);
      await manager.toggleMute();
      expect(manager.isMuted, true);
      expect(manager.volume, 0.0);
      await manager.toggleMute();
      expect(manager.isMuted, false);
      expect(manager.volume, 0.6);
      expect(
        events.map((e) => (e.volume, e.isMuted, e.isSystemChange)).toList(),
        [(0.6, false, false), (0.0, true, false), (0.6, false, false)],
      );
    });

    test('setVolume(0) is muted, and toggleMute then unmutes to 1.0', () async {
      await manager.setVolume(0.6);
      await manager.setVolume(0);
      expect(manager.isMuted, true);
      await manager.toggleMute();
      expect(manager.volume, 1.0);
    });

    test('setVolume while muted unmutes at the new volume', () async {
      await manager.toggleMute();
      await manager.setVolume(0.3);
      expect(manager.isMuted, false);
      expect(manager.volume, 0.3);
      await manager.toggleMute();
      await manager.toggleMute();
      expect(manager.volume, 0.3);
    });

    test('device changes are reported only while observed, and never change '
        'the player volume', () async {
      device.add(0.4);
      await pumpEventQueue();
      expect(events, isEmpty);

      manager.observeDeviceVolume(true);
      device.add(0.4);
      device.add(0.0);
      await pumpEventQueue();
      expect(
        events.map((e) => (e.volume, e.isMuted, e.isSystemChange)).toList(),
        [(0.4, false, true), (0.0, true, true)],
      );
      expect(manager.volume, 1.0);
      expect(manager.isMuted, false);

      manager.observeDeviceVolume(false);
      expect(device.hasListener, false);
    });

    test('a quick second toggle unmutes instead of muting again', () async {
      await manager.setVolume(0.8);
      final first = manager.toggleMute();
      final second = manager.toggleMute();
      await Future.wait([first, second]);
      expect(manager.isMuted, false);
      expect(manager.volume, 0.8);
    });

    test('ducking is not a volume change: state kept, nothing emitted',
        () async {
      await manager.setVolume(0.8);
      events.clear();
      await manager.setDucked(true);
      await manager.toggleMute();
      await manager.setDucked(false);
      expect(manager.isMuted, true);
      await manager.toggleMute();
      expect(manager.volume, 0.8);
      // Only the two toggles were reported, never the duck.
      expect(events.map((e) => e.volume).toList(), [0.0, 0.8]);
    });

    test('a volume the engine reports from elsewhere is taken as the viewer\'s',
        () async {
      await manager.setVolume(0.6);
      events.clear();
      // The default controls' mute button sets the engine to 0.
      manager.onEngineVolume(0);
      expect(manager.isMuted, true);
      expect(events.single.isMuted, true);
      await manager.toggleMute();
      expect(manager.volume, 0.6);
      // Their slider sets a level.
      manager.onEngineVolume(0.3);
      expect(manager.volume, 0.3);
      expect(manager.isMuted, false);
    });
  });
}
