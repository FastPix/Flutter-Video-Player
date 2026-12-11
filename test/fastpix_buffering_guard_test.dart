import 'package:fastpix_video_player/src/utils/fastpix_buffering_guard.dart';
import 'package:flutter_test/flutter_test.dart';

/// Locks the check that drops an iOS buffering flag the engine never lowered.
void main() {
  Duration ms(int v) => Duration(milliseconds: v);

  test('a real stall is reported while the playhead stays put', () {
    final guard = FastPixBufferingGuard()..onBufferingStart(ms(5000));
    expect(
      guard.isBuffering(
        engineBuffering: true,
        isPlaying: true,
        position: ms(5000),
      ),
      isTrue,
    );
  });

  test('a stale flag is dropped once the playhead moves', () {
    final guard = FastPixBufferingGuard()..onBufferingStart(ms(5000));
    expect(
      guard.isBuffering(
        engineBuffering: true,
        isPlaying: true,
        position: ms(5300),
      ),
      isFalse,
    );
  });

  test('a paused player keeps the engine flag', () {
    final guard = FastPixBufferingGuard()..onBufferingStart(ms(5000));
    expect(
      guard.isBuffering(
        engineBuffering: true,
        isPlaying: false,
        position: ms(5300),
      ),
      isTrue,
    );
  });

  test('no engine flag, no buffering', () {
    final guard = FastPixBufferingGuard()..onBufferingStart(ms(5000));
    expect(
      guard.isBuffering(
        engineBuffering: false,
        isPlaying: true,
        position: ms(5000),
      ),
      isFalse,
    );
  });

  test('after a reset the stall is measured from the next position seen', () {
    final guard = FastPixBufferingGuard()
      ..onBufferingStart(ms(5000))
      ..reset();
    // A seek moved the playhead; that is not playback.
    expect(
      guard.isBuffering(
        engineBuffering: true,
        isPlaying: true,
        position: ms(30000),
      ),
      isTrue,
    );
    expect(
      guard.isBuffering(
        engineBuffering: true,
        isPlaying: true,
        position: ms(30000),
      ),
      isTrue,
    );
    expect(
      guard.isBuffering(
        engineBuffering: true,
        isPlaying: true,
        position: ms(30300),
      ),
      isFalse,
    );
  });

  test('a new stall after a stale flag is reported again', () {
    final guard = FastPixBufferingGuard()..onBufferingStart(ms(5000));
    guard.isBuffering(engineBuffering: true, isPlaying: true, position: ms(6000));
    guard.onBufferingStart(ms(9000));
    expect(
      guard.isBuffering(
        engineBuffering: true,
        isPlaying: true,
        position: ms(9000),
      ),
      isTrue,
    );
  });
}
