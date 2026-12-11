// Deliberately imports nothing from better_player_plus: an app must be able to
// set its own buffering through the SDK alone.
import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('buffering can be configured with only the SDK imported', () {
    const source = FastPixPlayerDataSource(
      playbackId: 'abc123',
      format: FastPixStreamingFormat.hls,
      bufferingConfiguration: BetterPlayerBufferingConfiguration(
        bufferForPlaybackMs: 1000,
      ),
    );
    expect(source.bufferingConfiguration.bufferForPlaybackMs, 1000);
  });
}
