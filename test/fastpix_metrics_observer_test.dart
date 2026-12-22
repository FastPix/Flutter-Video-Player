import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:fastpix_video_player/src/utils/fastpix_metrics_observer.dart';
import 'package:flutter_test/flutter_test.dart';

class _Controller extends FastPixPlayerController {
  Duration? playhead;
  int durationMs = 0;

  @override
  Duration? getCurrentPosition() => playhead;

  @override
  int videoSourceDuration() => durationMs;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the last playhead and duration outlive the player', () {
    final controller = _Controller()
      ..playhead = const Duration(seconds: 42)
      ..durationMs = 90000;
    final observer = FastPixMetricsObserver(
      controller,
      FastPixPlayerDataSource.hls(playbackId: 'abc'),
    )..capture();

    controller
      ..playhead = null
      ..durationMs = 0;

    expect(observer.playHeadTime(), 42000);
    expect(observer.sourceDuration(), 90000);
  });

  test('no error is reported as an empty one', () {
    final observer = FastPixMetricsObserver(
      _Controller(),
      FastPixPlayerDataSource.hls(playbackId: 'abc'),
    );
    expect(observer.getPlayerError().errorMessage, isEmpty);
  });

  test('custom values fill the numbered fields in order', () {
    expect(fastPixMetricsCustomData(null), isNull);
    final data = fastPixMetricsCustomData(['a', 'b'])!;
    expect(data.customField1, 'a');
    expect(data.customField2, 'b');
    expect(data.customField3, isNull);
    final eleven = fastPixMetricsCustomData([for (var i = 1; i < 12; i++) '$i'])!;
    expect(eleven.customField10, '10');
  });
}
