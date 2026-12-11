import 'package:fastpix_video_player/src/utils/fastpix_prerender_channel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The playing player's forward-buffer limit goes to native over the
/// prerender channel, and a missing or failing native side is not an error.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('fastpix_video_player/prerender');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('the playing limit is 10 s', () {
    expect(fastPixPlayingForwardBuffer, const Duration(seconds: 10));
  });

  test('sends the textureId and the limit in seconds', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    final applied = await fastPixSetForwardBuffer(
      7,
      const Duration(milliseconds: 10500),
    );
    expect(applied, isTrue);
    expect(calls.single.method, 'setForwardBuffer');
    expect(calls.single.arguments, {'textureId': 7, 'seconds': 10.5});
  });

  test('false when native has no such player', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => false);
    expect(await fastPixSetForwardBuffer(7, fastPixPlayingForwardBuffer),
        isFalse);
  });

  test('false, not thrown, without a native side or on a native error',
      () async {
    expect(await fastPixSetForwardBuffer(7, fastPixPlayingForwardBuffer),
        isFalse);
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(code: 'boom'),
    );
    expect(await fastPixSetForwardBuffer(7, fastPixPlayingForwardBuffer),
        isFalse);
  });
}
