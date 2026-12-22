import 'dart:async';

import 'package:better_player_plus/better_player_plus.dart';
import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:fastpix_video_player/src/utils/fastpix_widevine_bridge.dart';
import 'package:fastpix_video_player/src/widgets/fastpix_drm_surface_layer.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_video_player_platform.dart';

/// The SurfaceView that shows Widevine L1 video is drawn exactly when the
/// device plays Widevine through the L1 patches *and* the engine's current
/// source is Widevine — and for the engine's real player id, so the native
/// view attaches to the right player. Anywhere else it must draw nothing: the
/// engine's texture is then what shows the video, as in 1.2.0.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const fastPixChannel = MethodChannel('fastpix_video_player/precache');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final platform = FakeVideoPlayerPlatform.instance;

  group('decision', () {
    test('only Android, L1-active and a Widevine source draw the view', () {
      bool shows({
        bool android = true,
        bool l1Active = true,
        BetterPlayerDrmType? drmType = BetterPlayerDrmType.widevine,
      }) => FastPixDrmSurfaceLayer.shows(
        android: android,
        l1Active: l1Active,
        drmType: drmType,
      );

      expect(shows(), isTrue);
      expect(shows(android: false), isFalse);
      expect(shows(l1Active: false), isFalse);
      expect(shows(drmType: null), isFalse);
      expect(shows(drmType: BetterPlayerDrmType.clearKey), isFalse);
      expect(shows(drmType: BetterPlayerDrmType.fairplay), isFalse);
    });

    test('the fit is named for the native resize mode', () {
      expect(FastPixDrmSurfaceLayer.fitName(BoxFit.contain), 'contain');
      expect(FastPixDrmSurfaceLayer.fitName(BoxFit.cover), 'cover');
      expect(FastPixDrmSurfaceLayer.fitName(BoxFit.fill), 'fill');
      expect(FastPixDrmSurfaceLayer.fitName(BoxFit.fitWidth), 'contain');
    });
  });

  group('layer', () {
    late BetterPlayerController engine;

    /// Makes [FastPixWidevineBridge.l1Active] what [l1] says, the way a real
    /// Widevine configure does.
    Future<void> deviceIsL1(bool l1) async {
      messenger.setMockMethodCallHandler(fastPixChannel, (call) async {
        switch (call.method) {
          case 'widevineCapabilities':
            return {
              'level': l1 ? 'L1' : 'L3',
              'secureDecoders': 2,
              'patchSupported': true,
            };
          case 'ensureWidevinePatch':
            return true;
        }
        return null;
      });
      await FastPixWidevineBridge.configure(
        FastPixPlayerDataSource.hls(
          playbackId: 'video-1',
          drmConfiguration: const FastPixPlayerDrmConfiguration(
            drmToken: 'licence-token',
            drmType: FastPixDrmType.widevine,
            customDomain: 'api.fastpix.com',
          ),
        ),
      );
    }

    // Not .m3u8: the engine fetches and parses an HLS playlist itself, which
    // has nothing to answer it under test and is beside the point here.
    BetterPlayerDataSource widevine() => BetterPlayerDataSource(
      BetterPlayerDataSourceType.network,
      'https://stream.fastpix.com/video-1.mp4',
      drmConfiguration: BetterPlayerDrmConfiguration(
        drmType: BetterPlayerDrmType.widevine,
        licenseUrl: 'https://api.fastpix.com/license/widevine/video-1?token=t',
      ),
    );

    BetterPlayerDataSource clear() => BetterPlayerDataSource(
      BetterPlayerDataSourceType.network,
      'https://stream.fastpix.com/video-2.mp4',
    );

    Finder surface(int textureId, String fit) =>
        find.byKey(ValueKey<String>('surface-$textureId-$fit'));

    Future<void> mount(WidgetTester tester) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FastPixDrmSurfaceLayer(engine: engine),
      ),
    );

    /// Sets [source] without waiting for initialisation, which the fake never
    /// sends, then lets the engine's create and the layer's polling settle.
    Future<void> setSource(
      WidgetTester tester,
      BetterPlayerDataSource source,
    ) async {
      unawaited(engine.setupDataSource(source).catchError((_) {}));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    setUp(() {
      platform.install();
      FastPixWidevineBridge.debugReset();
      FastPixWidevineBridge.debugApplyOnEveryPlatform = true;
      FastPixDrmSurfaceLayer.debugApplyOnEveryPlatform = true;
      FastPixDrmSurfaceLayer.debugViewBuilder =
          (textureId, fit) =>
              SizedBox(key: ValueKey<String>('surface-$textureId-$fit'));
      engine = BetterPlayerController(
        const BetterPlayerConfiguration(autoPlay: false, fit: BoxFit.contain),
      );
    });

    tearDown(() {
      engine.dispose(forceDispose: true);
      messenger.setMockMethodCallHandler(fastPixChannel, null);
      platform.uninstall();
      FastPixWidevineBridge.debugApplyOnEveryPlatform = false;
      FastPixWidevineBridge.debugReset();
      FastPixDrmSurfaceLayer.debugApplyOnEveryPlatform = false;
      FastPixDrmSurfaceLayer.debugViewBuilder = null;
    });

    testWidgets('draws the view for a Widevine source on an L1 device, '
        'for the engine\'s own player id', (tester) async {
      await deviceIsL1(true);
      await mount(tester);
      expect(find.byType(SizedBox), findsOneWidget); // nothing drawn yet

      await setSource(tester, widevine());
      expect(platform.created, [1]);
      expect(surface(1, 'contain'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('draws nothing on an L3 device', (tester) async {
      await deviceIsL1(false);
      await mount(tester);
      await setSource(tester, widevine());
      expect(surface(1, 'contain'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('draws nothing for a clear source on an L1 device', (
      tester,
    ) async {
      await deviceIsL1(true);
      await mount(tester);
      await setSource(tester, clear());
      expect(surface(1, 'contain'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('removes the view when the player moves to a clear source', (
      tester,
    ) async {
      await deviceIsL1(true);
      await mount(tester);
      await setSource(tester, widevine());
      expect(surface(1, 'contain'), findsOneWidget);

      await setSource(tester, clear());
      expect(surface(1, 'contain'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('passes the engine\'s fit to the native view', (tester) async {
      engine.dispose(forceDispose: true);
      engine = BetterPlayerController(
        const BetterPlayerConfiguration(autoPlay: false, fit: BoxFit.cover),
      );
      await deviceIsL1(true);
      await mount(tester);
      await setSource(tester, widevine());
      expect(surface(1, 'cover'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('draws nothing off Android', (tester) async {
      FastPixDrmSurfaceLayer.debugApplyOnEveryPlatform = false;
      await deviceIsL1(true);
      await mount(tester);
      await setSource(tester, widevine());
      expect(surface(1, 'contain'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });
  });
}
