import 'dart:async';

import 'package:better_player_plus/better_player_plus.dart';
import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:fastpix_video_player/src/utils/fastpix_widevine_bridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records what it was asked to warm instead of doing it.
class _FakeWarmer implements FastPixManifestWarmer {
  final List<String> warmed = <String>[];

  @override
  Future<void> warm(
    String manifestUrl, {
    Map<String, String>? headers,
    FastPixWarmDepth depth = FastPixWarmDepth.master,
    int segmentCount = 2,
  }) async => warmed.add(manifestUrl);

  @override
  bool get isClosed => false;

  @override
  void close() {}

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// At L1, a parked Widevine player that creates its decoder competes for the
/// secure decoder memory the video on screen needs — on a moto g71 reporting
/// three secure decoders it failed the visible player. Such sources still get
/// a warm player, but a gated one (licence and buffer ahead, decoder only at
/// adoption), after a short dwell. A prerender, which needs a decoded frame,
/// is refused.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('fastpix_video_player/precache');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  // Read lazily: the singleton builds an HttpClient, which under the test
  // binding may only happen inside a test.
  late FastPixPreloadManager manager;

  late List<FastPixPlayerEvent> events;
  late int playersBuilt;

  FastPixPlayerDataSource widevine(String id) => FastPixPlayerDataSource.hls(
    playbackId: id,
    token: 'playback-token',
    drmConfiguration: const FastPixPlayerDrmConfiguration(
      drmToken: 'licence-token',
      drmType: FastPixDrmType.widevine,
      customDomain: 'api.fastpix.com',
    ),
  );

  FastPixPlayerDataSource clear(String id) => FastPixPlayerDataSource(
    playbackId: id,
    format: FastPixStreamingFormat.hls,
    streamType: StreamType.onDemand,
  );

  FastPixPlayerConfiguration config() =>
      FastPixPlayerConfiguration('ws', 'viewer', 'https://beacon.example');

  void deviceReports({
    required String level,
    required int secureDecoders,
    bool patchSupported = true,
  }) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'widevineCapabilities':
          return {
            'level': level,
            'secureDecoders': secureDecoders,
            'patchSupported': patchSupported,
          };
        case 'ensureWidevinePatch':
          return true;
      }
      return null;
    });
  }

  /// The strategy each started warm ran with, by playback ID.
  Map<String, FastPixPreloadStrategy> startedStrategies() => {
    for (final event in events.whereType<FastPixPreloadStartedEvent>())
      event.playbackId: event.strategy,
  };

  setUp(() {
    manager = FastPixPreloadManager.instance;
    FastPixWidevineBridge.debugReset();
    FastPixWidevineBridge.debugApplyOnEveryPlatform = true;
    manager.warmer = _FakeWarmer();
    manager.isCastActive = null;
    manager.gatedWarmDwell = Duration.zero;
    playersBuilt = 0;
    manager.warmedPlayerFactory = (_, _) {
      playersBuilt++;
      return Completer<BetterPlayerController>().future;
    };
    events = <FastPixPlayerEvent>[];
    for (final type in FastPixPlayerEventTypes.preload) {
      manager.eventManager.addEventListener(type, events.add);
    }
  });

  tearDown(() {
    manager.clearAll();
    manager.warmedPlayerFactory = null;
    manager.gatedWarmDwell = const Duration(milliseconds: 800);
    manager.debugForgetPlayerBuilds();
    for (final type in FastPixPlayerEventTypes.preload) {
      manager.eventManager.removeAllEventListeners(type);
    }
    messenger.setMockMethodCallHandler(channel, null);
    FastPixWidevineBridge.debugApplyOnEveryPlatform = false;
    FastPixWidevineBridge.debugReset();
  });

  test('capabilities: every active L1 device gates, whatever its decoder '
      'count', () {
    FastPixWidevineCapabilities caps(
      String level,
      int decoders, {
      bool patchSupported = true,
    }) => FastPixWidevineCapabilities(
      level: level,
      secureDecoders: decoders,
      patchSupported: patchSupported,
    );
    expect(caps('L1', 1).gatesWarmDrmPlayers, isTrue);
    expect(caps('L1', 3).gatesWarmDrmPlayers, isTrue);
    expect(caps('L1', 3, patchSupported: false).gatesWarmDrmPlayers, isFalse);
    expect(caps('L3', 1).gatesWarmDrmPlayers, isFalse);
    expect(
      FastPixWidevineCapabilities.unavailable.gatesWarmDrmPlayers,
      isFalse,
    );
  });

  // Three, as the moto g71 reports: the count does not make a warm player safe.
  group('L1 active', () {
    setUp(() => deviceReports(level: 'L1', secureDecoders: 3));

    test('a Widevine source measured before preload gets a (gated) warm '
        'player', () async {
      await FastPixWidevineBridge.capabilities();

      await manager.preload(
        [widevine('drm')],
        configuration: config(),
        strategy: FastPixPreloadStrategy.player,
      );
      await pumpEventQueue();

      expect(startedStrategies(), {'drm': FastPixPreloadStrategy.player});
      expect(playersBuilt, 1);
      expect(FastPixWidevineBridge.gatesWarm(widevine('drm')), isTrue);
    });

    test('the first Widevine source, before the device was measured, is '
        'gated too: the patch is configured before the player is built', () async {
      expect(FastPixWidevineBridge.capabilitiesOrNull, isNull);

      await manager.preload(
        [widevine('drm')],
        configuration: config(),
        strategy: FastPixPreloadStrategy.player,
      );
      await pumpEventQueue();

      expect(startedStrategies(), {'drm': FastPixPreloadStrategy.player});
      expect(playersBuilt, 1);
      expect(FastPixWidevineBridge.gatesWarm(widevine('drm')), isTrue);
    });

    test('a gated warm waits for the dwell, and a viewer who moves on '
        'before it ends costs no player and no licence', () async {
      await FastPixWidevineBridge.capabilities();
      manager.gatedWarmDwell = const Duration(milliseconds: 200);
      await manager.preload(
        [widevine('drm')],
        configuration: config(),
        strategy: FastPixPreloadStrategy.player,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(playersBuilt, 0);

      // Moved on: the window no longer holds it.
      await manager.preload(
        const [],
        configuration: config(),
        strategy: FastPixPreloadStrategy.player,
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(playersBuilt, 0);
    });

    test('a gated warm still waiting in its dwell is built once it '
        'ends', () async {
      await FastPixWidevineBridge.capabilities();
      manager.gatedWarmDwell = const Duration(milliseconds: 100);
      await manager.preload(
        [widevine('drm')],
        configuration: config(),
        strategy: FastPixPreloadStrategy.player,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(playersBuilt, 0);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(playersBuilt, 1);
    });

    test('a gated warm player is adopted but never lent to a '
        'prerender', () async {
      await FastPixWidevineBridge.capabilities();
      final built = BetterPlayerController(const BetterPlayerConfiguration());
      manager.warmedPlayerFactory = (_, _) async {
        FastPixWidevineBridge.markGated(built, 9);
        return built;
      };

      await manager.preload(
        [widevine('drm')],
        configuration: config(),
        strategy: FastPixPreloadStrategy.player,
      );
      await pumpEventQueue();
      final fingerprint = betterPlayerConfigurationFingerprint(
        configuration: config(),
        dataSource: widevine('drm'),
      );

      expect(manager.lend('drm', fingerprint: fingerprint), isNull);
      expect(manager.consume('drm', fingerprint: fingerprint), same(built));
    });

    test('a clear source still gets a warm player', () async {
      await FastPixWidevineBridge.capabilities();

      await manager.preload(
        [clear('clear')],
        configuration: config(),
        strategy: FastPixPreloadStrategy.player,
      );
      await pumpEventQueue();

      expect(startedStrategies(), {'clear': FastPixPreloadStrategy.player});
      expect(playersBuilt, 1);
    });

    test('a prerender warm of a Widevine source is refused', () async {
      await FastPixWidevineBridge.capabilities();

      expect(
        manager.warmOne(widevine('drm'), configuration: config()),
        isFalse,
      );
      await pumpEventQueue();

      expect(events, isEmpty);
      expect(playersBuilt, 0);
    });
  });

  test('L1 without patch support (engine L3) keeps the warm player', () async {
    deviceReports(level: 'L1', secureDecoders: 3, patchSupported: false);
    await FastPixWidevineBridge.capabilities();

    await manager.preload(
      [widevine('drm')],
      configuration: config(),
      strategy: FastPixPreloadStrategy.player,
    );
    await pumpEventQueue();

    expect(startedStrategies(), {'drm': FastPixPreloadStrategy.player});
    expect(playersBuilt, 1);
  });

  test('an L3 device with one secure decoder is unaffected', () async {
    deviceReports(level: 'L3', secureDecoders: 1);
    await FastPixWidevineBridge.capabilities();

    await manager.preload(
      [widevine('drm')],
      configuration: config(),
      strategy: FastPixPreloadStrategy.player,
    );
    await pumpEventQueue();

    expect(startedStrategies(), {'drm': FastPixPreloadStrategy.player});
    expect(playersBuilt, 1);
  });
}
