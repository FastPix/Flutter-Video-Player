import 'package:fastpix_video_player/src/utils/fastpix_loop_seek_guard.dart';
import 'package:flutter_test/flutter_test.dart';

/// Locks the correction for better_player_plus reporting a looping source's
/// seek target instead of its playhead.
void main() {
  const end = Duration(seconds: 60);
  Duration ms(int v) => Duration(milliseconds: v);

  /// A guard watching a seek to [target] on a looping source.
  FastPixLoopSeekGuard seekedTo(Duration target) =>
      FastPixLoopSeekGuard()..onSeek(target, looping: true);

  test('a seek to the end that loops reports the real playhead', () {
    final guard = seekedTo(end);
    expect(guard.needsRealPosition(end), isTrue);

    expect(guard.onRealPosition(ms(200), guard.generation), isFalse);
    expect(guard.positionFor(end), end, reason: 'one read is not proof');

    expect(guard.onRealPosition(ms(700), guard.generation), isTrue);
    expect(guard.positionFor(end), ms(700));

    guard.onRealPosition(ms(1200), guard.generation);
    expect(guard.positionFor(end), ms(1200));
  });

  test('a seek still landing is not mistaken for a loop', () {
    // iOS answers seekTo before the seek completes: the old position, and it
    // is not advancing.
    final guard = seekedTo(ms(59500));
    guard.onRealPosition(ms(10000), guard.generation);
    guard.onRealPosition(ms(10000), guard.generation);
    expect(guard.isCorrecting, isFalse);

    // Landed on the target: not behind it.
    guard.onRealPosition(ms(59600), guard.generation);
    expect(guard.isCorrecting, isFalse);
    expect(guard.positionFor(ms(59500)), ms(59500));
  });

  test('the loop is seen at once while it buffers at the start', () {
    // Seeking from mid-video: a read at the start, still and far from where
    // the seek began, can only be the loop.
    final guard = FastPixLoopSeekGuard()
      ..onSeek(end, looping: true, from: ms(30000));
    expect(guard.onRealPosition(Duration.zero, guard.generation), isTrue);
    expect(guard.positionFor(end), Duration.zero);
  });

  test('a stale read of the pre-seek position is not a loop', () {
    final guard = FastPixLoopSeekGuard()
      ..onSeek(end, looping: true, from: ms(30000));
    guard.onRealPosition(ms(30100), guard.generation);
    guard.onRealPosition(ms(30100), guard.generation);
    expect(guard.isCorrecting, isFalse);
  });

  test('seeking from near the start falls back to waiting for movement', () {
    final guard = FastPixLoopSeekGuard()
      ..onSeek(end, looping: true, from: ms(300));
    guard.onRealPosition(Duration.zero, guard.generation);
    expect(guard.isCorrecting, isFalse);
    guard.onRealPosition(ms(400), guard.generation);
    expect(guard.isCorrecting, isTrue);
  });

  test('stops once the engine lets go of the target', () {
    final guard = seekedTo(ms(59500));
    guard.onRealPosition(ms(100), guard.generation);
    guard.onRealPosition(ms(600), guard.generation);
    expect(guard.isCorrecting, isTrue);

    // The playhead passed the target on the next lap; the engine reports it.
    expect(guard.needsRealPosition(ms(59800)), isFalse);
    expect(guard.isCorrecting, isFalse);
    expect(guard.positionFor(ms(59800)), ms(59800));
  });

  test('never corrects a value the engine reports other than the target', () {
    final guard = seekedTo(end);
    guard.onRealPosition(ms(100), guard.generation);
    guard.onRealPosition(ms(600), guard.generation);
    expect(guard.positionFor(ms(5000)), ms(5000));
  });

  test('a non-looping source is left alone', () {
    final guard = FastPixLoopSeekGuard()..onSeek(end, looping: false);
    expect(guard.needsRealPosition(end), isFalse);
    expect(guard.onRealPosition(ms(100), guard.generation), isFalse);
    expect(guard.positionFor(end), end);
  });

  test('a read started before a new seek is ignored', () {
    final guard = seekedTo(end);
    final stale = guard.generation;
    guard.onSeek(ms(30000), looping: true);
    guard.onRealPosition(ms(100), stale);
    guard.onRealPosition(ms(600), stale);
    expect(guard.isCorrecting, isFalse);
  });

  test('reset stops correcting', () {
    final guard = seekedTo(end);
    guard.onRealPosition(ms(100), guard.generation);
    guard.onRealPosition(ms(600), guard.generation);
    guard.reset();
    expect(guard.positionFor(end), end);
    expect(guard.needsRealPosition(end), isFalse);
  });
}
