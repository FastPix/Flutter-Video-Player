import 'package:better_player_plus/better_player_plus.dart';
import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:fastpix_video_player/src/utils/fastpix_widevine_bridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The bridge decides, per source, whether Widevine plays through the L1
/// patches. Every path that is not "Widevine on an L1 device whose patches are
/// supported" must answer false, because false is what keeps playback on the
/// engine's own, proven L3 path.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('fastpix_video_player/precache');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  var queries = 0;
  var installs = 0;
  var patchInstalls = true;

  FastPixPlayerDataSource source({FastPixDrmType? drmType, bool drm = true}) =>
      FastPixPlayerDataSource.hls(
        playbackId: 'video-1',
        token: 'playback-token',
        drmConfiguration:
            drm
                ? FastPixPlayerDrmConfiguration(
                  drmToken: 'licence-token',
                  drmType: drmType,
                  customDomain: 'api.fastpix.com',
                )
                : null,
      );

  /// Answers `widevineCapabilities` with [reply] and `ensureWidevinePatch`
  /// with [patchInstalls], counting each.
  void deviceReports(Object? reply) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'widevineCapabilities':
          queries++;
          return reply;
        case 'ensureWidevinePatch':
          installs++;
          return patchInstalls;
      }
      return null;
    });
  }

  setUp(() {
    queries = 0;
    installs = 0;
    patchInstalls = true;
    FastPixWidevineBridge.debugReset();
    FastPixWidevineBridge.debugApplyOnEveryPlatform = true;
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    FastPixWidevineBridge.debugApplyOnEveryPlatform = false;
    FastPixWidevineBridge.debugReset();
  });

  const l1 = {'level': 'L1', 'secureDecoders': 2, 'patchSupported': true};

  group('configure', () {
    test(
      'a Widevine source on a supported L1 device plays through the patches',
      () async {
        deviceReports(l1);
        expect(
          await FastPixWidevineBridge.configure(
            source(drmType: FastPixDrmType.widevine),
          ),
          isTrue,
        );
        expect(FastPixWidevineBridge.l1Active, isTrue);
        expect(installs, 1);
        expect(
          FastPixWidevineBridge.capabilitiesOrNull,
          const FastPixWidevineCapabilities(
            level: 'L1',
            secureDecoders: 2,
            patchSupported: true,
          ),
        );
      },
    );

    test('the patch is re-installed before every Widevine source', () async {
      deviceReports(l1);
      await FastPixWidevineBridge.configure(
        source(drmType: FastPixDrmType.widevine),
      );
      await FastPixWidevineBridge.configure(
        source(drmType: FastPixDrmType.widevine),
      );
      expect(installs, 2);
      expect(queries, 1);
    });

    test(
      'an L1 device whose patch does not install keeps the engine default',
      () async {
        // The SurfaceView must not be drawn while the session is still the
        // engine's forced L3, so l1Active follows the install, not the level.
        patchInstalls = false;
        deviceReports(l1);
        expect(
          await FastPixWidevineBridge.configure(
            source(drmType: FastPixDrmType.widevine),
          ),
          isFalse,
        );
        expect(FastPixWidevineBridge.l1Active, isFalse);
        expect(FastPixWidevineBridge.capabilitiesOrNull?.l1Active, isTrue);
      },
    );

    test('an install that later fails turns l1Active off again', () async {
      deviceReports(l1);
      await FastPixWidevineBridge.configure(
        source(drmType: FastPixDrmType.widevine),
      );
      expect(FastPixWidevineBridge.l1Active, isTrue);
      patchInstalls = false;
      await FastPixWidevineBridge.configure(
        source(drmType: FastPixDrmType.widevine),
      );
      expect(FastPixWidevineBridge.l1Active, isFalse);
    });

    test('an L3 device keeps the engine default', () async {
      deviceReports({
        'level': 'L3',
        'secureDecoders': 0,
        'patchSupported': true,
      });
      expect(
        await FastPixWidevineBridge.configure(
          source(drmType: FastPixDrmType.widevine),
        ),
        isFalse,
      );
      expect(FastPixWidevineBridge.l1Active, isFalse);
      // An L3 device never has the engine's channel taken over.
      expect(installs, 0);
    });

    test(
      'an L1 device whose patches are unsupported keeps the engine default',
      () async {
        deviceReports({
          'level': 'L1',
          'secureDecoders': 1,
          'patchSupported': false,
        });
        expect(
          await FastPixWidevineBridge.configure(
            source(drmType: FastPixDrmType.widevine),
          ),
          isFalse,
        );
        expect(installs, 0);
      },
    );

    test('a source without DRM never asks the device', () async {
      deviceReports(l1);
      expect(
        await FastPixWidevineBridge.configure(source(drm: false)),
        isFalse,
      );
      expect(queries, 0);
      expect(FastPixWidevineBridge.capabilitiesOrNull, isNull);
    });

    test('a FairPlay source never asks the device', () async {
      deviceReports(l1);
      expect(
        await FastPixWidevineBridge.configure(
          source(drmType: FastPixDrmType.fairplay),
        ),
        isFalse,
      );
      expect(queries, 0);
    });

    test('off Android nothing applies', () async {
      FastPixWidevineBridge.debugApplyOnEveryPlatform = false;
      deviceReports(l1);
      expect(
        await FastPixWidevineBridge.configure(
          source(drmType: FastPixDrmType.widevine),
        ),
        isFalse,
      );
      expect(queries, 0);
    });
  });

  group('capabilities', () {
    test('are measured once and cached for later sources', () async {
      deviceReports(l1);
      await FastPixWidevineBridge.configure(
        source(drmType: FastPixDrmType.widevine),
      );
      await FastPixWidevineBridge.configure(
        source(drmType: FastPixDrmType.widevine),
      );
      await FastPixWidevineBridge.capabilities();
      expect(queries, 1);
    });

    test('concurrent first sources share one query', () async {
      deviceReports(l1);
      await Future.wait([
        FastPixWidevineBridge.configure(
          source(drmType: FastPixDrmType.widevine),
        ),
        FastPixWidevineBridge.configure(
          source(drmType: FastPixDrmType.widevine),
        ),
      ]);
      expect(queries, 1);
    });

    test('an older native side answers unavailable, not an error', () async {
      // No handler: the platform call throws MissingPluginException.
      expect(
        await FastPixWidevineBridge.configure(
          source(drmType: FastPixDrmType.widevine),
        ),
        isFalse,
      );
      expect(
        FastPixWidevineBridge.capabilitiesOrNull,
        FastPixWidevineCapabilities.unavailable,
      );
    });

    test('a platform error answers unavailable', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'boom');
      });
      expect(
        await FastPixWidevineBridge.configure(
          source(drmType: FastPixDrmType.widevine),
        ),
        isFalse,
      );
      expect(
        FastPixWidevineBridge.capabilitiesOrNull,
        FastPixWidevineCapabilities.unavailable,
      );
    });

    test('a malformed reply is read defensively and is never L1', () {
      expect(
        FastPixWidevineCapabilities.fromMap('L1'),
        FastPixWidevineCapabilities.unavailable,
      );
      final partial = FastPixWidevineCapabilities.fromMap(const {
        'level': 'L1',
        'secureDecoders': '2',
        'patchSupported': 'yes',
      });
      expect(partial.level, 'L1');
      expect(partial.secureDecoders, 0);
      expect(partial.l1Active, isFalse);
    });
  });

  /// A gated warm player fetches its licence and buffers at L1 but creates no
  /// secure decoder until adoption opens its gate.
  group('gated warm players', () {
    test('only a Widevine source with the L1 patch installed is gated', () async {
      deviceReports(l1);
      expect(FastPixWidevineBridge.gatesWarm(source()), isFalse);

      await FastPixWidevineBridge.configure(source());
      expect(FastPixWidevineBridge.gatesWarm(source()), isTrue);
      expect(FastPixWidevineBridge.gatesWarm(source(drm: false)), isFalse);
      expect(
        FastPixWidevineBridge.gatesWarm(
          source(drmType: FastPixDrmType.fairplay),
        ),
        isFalse,
      );
    });

    test('a device whose patch did not install is never gated', () async {
      deviceReports(l1);
      patchInstalls = false;
      await FastPixWidevineBridge.configure(source());
      expect(FastPixWidevineBridge.gatesWarm(source()), isFalse);
    });

    test('capabilities gate warm players at L1 only', () {
      expect(
        FastPixWidevineCapabilities.fromMap(l1).gatesWarmDrmPlayers,
        isTrue,
      );
      expect(
        FastPixWidevineCapabilities.fromMap(const {
          'level': 'L3',
          'secureDecoders': 0,
          'patchSupported': true,
        }).gatesWarmDrmPlayers,
        isFalse,
      );
      expect(
        FastPixWidevineCapabilities.unavailable.gatesWarmDrmPlayers,
        isFalse,
      );
    });

    test('a status is ready once the licence is in and enough is buffered, '
        'or loading stopped', () {
      const target = Duration(seconds: 2);
      FastPixWidevineGateStatus status(Map<String, Object?> fields) =>
          FastPixWidevineGateStatus.fromMap({'gated': true, ...fields});

      expect(
        status({
          'keysLoaded': true,
          'bufferedMs': 2000,
          'loading': true,
        }).isReady(target),
        isTrue,
      );
      expect(
        status({
          'keysLoaded': true,
          'bufferedMs': 800,
          'loading': false,
        }).isReady(target),
        isTrue,
      );
      expect(
        status({
          'keysLoaded': true,
          'bufferedMs': 800,
          'loading': true,
        }).isReady(target),
        isFalse,
      );
      expect(
        status({'keysLoaded': false, 'bufferedMs': 9000}).isReady(target),
        isFalse,
      );
      expect(
        status({
          'keysLoaded': true,
          'bufferedMs': 9000,
          'error': 'licence refused',
        }).isReady(target),
        isFalse,
      );
    });

    test('a malformed or ungated status reads as not gated', () {
      expect(
        FastPixWidevineGateStatus.fromMap(null),
        same(FastPixWidevineGateStatus.notGated),
      );
      expect(
        FastPixWidevineGateStatus.fromMap(const {'gated': 'yes'}).gated,
        isFalse,
      );
      final partial = FastPixWidevineGateStatus.fromMap(const {
        'gated': true,
        'bufferedMs': 'lots',
        'error': '',
      });
      expect(partial.gated, isTrue);
      expect(partial.bufferedMs, 0);
      expect(partial.error, isNull);
    });

    test('gateStatus asks for the player by textureId and survives a '
        'missing native side', () async {
      Object? asked;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'widevineGateStatus') {
          asked = call.arguments;
          return {'gated': true, 'keysLoaded': true, 'bufferedMs': 2500};
        }
        return null;
      });
      final status = await FastPixWidevineBridge.gateStatus(7);
      expect(asked, {'textureId': 7});
      expect(status.keysLoaded, isTrue);
      expect(status.bufferedMs, 2500);

      messenger.setMockMethodCallHandler(channel, null);
      expect(
        await FastPixWidevineBridge.gateStatus(7),
        same(FastPixWidevineGateStatus.notGated),
      );
    });

    test('openGate opens a gated player once and ignores every other '
        'player', () async {
      final opened = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'openWidevineGate') opened.add(call.arguments);
        return true;
      });
      final gated = BetterPlayerController(const BetterPlayerConfiguration());
      final other = BetterPlayerController(const BetterPlayerConfiguration());
      FastPixWidevineBridge.markGated(gated, 42);
      expect(FastPixWidevineBridge.isGated(gated), isTrue);
      expect(FastPixWidevineBridge.isGated(other), isFalse);

      await FastPixWidevineBridge.openGate(other);
      expect(opened, isEmpty);

      await FastPixWidevineBridge.openGate(gated);
      await FastPixWidevineBridge.openGate(gated);
      expect(opened, [
        {'textureId': 42},
      ]);
      expect(FastPixWidevineBridge.isGated(gated), isFalse);
    });
  });
}
