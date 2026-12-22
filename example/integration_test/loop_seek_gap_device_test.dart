import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// Measures the pause at the loop point after a seek near the end of a looping
/// video, against a seek far enough back for the start to be fetched in time.
///
/// Samples the platform's real playhead every 50 ms and reports, per seek:
/// * `gap` — the longest stretch the real playhead did not move across the
///   loop (what the viewer sees as a frozen picture);
/// * `buffering` — how long the SDK reported `isBuffering` in that window;
/// * `sdkLag` — how long `controller.position` trailed the real playhead after
///   the loop (the seek-bar fix).
///
/// ```
/// cd example
/// flutter test integration_test/loop_seek_gap_device_test.dart -d <device-id> \
///   --dart-define=FASTPIX_TEST_LONG_PLAYBACK_ID=<public-id> \
///   --dart-define=FASTPIX_TEST_PLAYBACK_ID_2=<public-id>
/// ```
const List<String> playbackIds = <String>[
  String.fromEnvironment('FASTPIX_TEST_LONG_PLAYBACK_ID', defaultValue: 'your-long-playback-id'),
  String.fromEnvironment('FASTPIX_TEST_PLAYBACK_ID_2', defaultValue: 'your-playback-id-2'),
];

/// How far before the end each seek lands.
const List<Duration> offsets = <Duration>[
  Duration(seconds: 10), // baseline: time to fetch the start
  Duration(seconds: 1),
  Duration(milliseconds: 300),
];

const Duration sample = Duration(milliseconds: 50);

FastPixPlayerConfiguration config() => FastPixPlayerConfiguration(
  'your-workspace-id',
  'your-viewer-uuid',
  'your-beacon-url',
  controlsConfiguration: const FastPixPlayerControlsConfiguration(
    showControls: false,
    autoPlay: true,
  ),
);

Future<void> pumpFor(WidgetTester tester, Duration total) async {
  var waited = Duration.zero;
  while (waited < total) {
    await tester.pump(sample);
    await Future<void>.delayed(sample);
    waited += sample;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('loop gap after a seek near the end', (tester) async {
    for (final id in playbackIds) {
      await measureStream(tester, id);
    }
  });
}

Future<void> measureStream(WidgetTester tester, String id) async {
  final controller = FastPixPlayerController();
  await controller.initialize(
    dataSource: FastPixPlayerDataSource.hls(playbackId: id, loop: true),
    configuration: config(),
    adoptPreloaded: false,
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        backgroundColor: Colors.black,
        body: Center(child: FastPixVideoSurface(controller: controller)),
      ),
    ),
  );

  // Playing, with a known duration.
  var waited = Duration.zero;
  while ((controller.duration == Duration.zero ||
          controller.position < const Duration(seconds: 1)) &&
      waited < const Duration(seconds: 30)) {
    await pumpFor(tester, const Duration(milliseconds: 250));
    waited += const Duration(milliseconds: 250);
  }
  final duration = controller.duration;
  debugPrint('[LOOP] stream $id duration=${duration.inMilliseconds}ms');
  if (duration < const Duration(seconds: 15)) {
    debugPrint('[LOOP]   too short for the baseline, skipped');
    await controller.dispose();
    return;
  }

  for (var rep = 1; rep <= 2; rep++) {
    for (final offset in offsets) {
      await measureSeek(tester, controller, duration - offset, offset, rep);
      // Settle into normal playback before the next seek.
      await pumpFor(tester, const Duration(seconds: 2));
    }
  }

  await tester.pumpWidget(const SizedBox());
  await controller.dispose();
}

Future<void> measureSeek(
  WidgetTester tester,
  FastPixPlayerController controller,
  Duration target,
  Duration offset,
  int rep,
) async {
  final video = controller.betterPlayerController!.videoPlayerController!;
  final clock = Stopwatch()..start();
  await controller.seekTo(target);
  final seekReturned = clock.elapsedMilliseconds;

  // Watch from the seek until well past the loop.
  final window = offset + const Duration(seconds: 6);
  final loop = _LoopTimeline(clock.elapsedMilliseconds);
  while (clock.elapsed < window) {
    await tester.pump(sample);
    await Future<void>.delayed(sample);
    final real = await video.position;
    if (real == null) continue;
    loop.add(
      real: real,
      now: clock.elapsedMilliseconds,
      buffering: controller.isBuffering,
      reported: controller.position,
    );
  }
  loop.finish();

  debugPrint(
    '[LOOP]   rep$rep seek=-${offset.inMilliseconds}ms '
    'seekReturned=${seekReturned}ms '
    'wrappedAt=${loop.wrappedAt ?? '-'}ms '
    'gap=${loop.longestStill}ms '
    'buffering=${loop.bufferingMs}ms '
    'sdkLag=${loop.sdkLagLabel} '
    'endPos=${controller.position.inMilliseconds}ms',
  );
}

/// What one seek's window of samples showed.
class _LoopTimeline {
  _LoopTimeline(int start) : _lastMoveAt = start, _stillStartedAt = start;

  Duration? _lastReal;
  int _lastMoveAt;
  int _stillStartedAt;
  int longestStill = 0;
  int? wrappedAt;
  int? _sdkCaughtUpAt;
  int bufferingMs = 0;

  void add({
    required Duration real,
    required int now,
    required bool buffering,
    required Duration reported,
  }) {
    if (buffering) bufferingMs += sample.inMilliseconds;
    _trackStill(real, now);
    _trackWrap(real, now);
    _trackSdk(real, now, reported);
    _lastReal = real;
  }

  void _trackStill(Duration real, int now) {
    final last = _lastReal;
    if (last != null && real != last) {
      _closeStill();
      _stillStartedAt = now;
    }
    _lastMoveAt = now;
  }

  void _trackWrap(Duration real, int now) {
    final last = _lastReal;
    if (wrappedAt != null || last == null) return;
    if (real < last - const Duration(seconds: 1)) wrappedAt = now;
  }

  void _trackSdk(Duration real, int now, Duration reported) {
    if (wrappedAt == null || _sdkCaughtUpAt != null) return;
    if ((reported - real).abs() < const Duration(seconds: 1)) {
      _sdkCaughtUpAt = now;
    }
  }

  void _closeStill() {
    final still = _lastMoveAt - _stillStartedAt;
    if (still > longestStill) longestStill = still;
  }

  /// Close the last still stretch, which no move ended.
  void finish() => _closeStill();

  String get sdkLagLabel {
    final wrapped = wrappedAt;
    if (wrapped == null) return '-';
    final caughtUp = _sdkCaughtUpAt;
    if (caughtUp == null) return 'never';
    return '${caughtUp - wrapped}ms';
  }
}
