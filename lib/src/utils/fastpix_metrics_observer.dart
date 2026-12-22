import 'package:fastpix_flutter_core_data/fastpix_flutter_core_data.dart';

import '../fastpix_player_controller.dart';
import '../models/fastpix_player_data_source.dart';
import 'fastpix_sdk_version.dart';

/// The name this player reports itself to the metrics SDK under.
const String fastPixPlayerName = 'fastpix-player';

/// What the metrics SDK reads about one source's playback.
///
/// One per metrics session, kept apart from the controller so the metrics
/// interface never shapes the player's public API. The session is closed after
/// the engine is released, so the last playhead and duration read while the
/// player was alive are what its final event reports.
class FastPixMetricsObserver implements PlayerObserver {
  FastPixMetricsObserver(this._controller, this._dataSource);

  final FastPixPlayerController _controller;
  final FastPixPlayerDataSource _dataSource;

  int _playheadMs = 0;
  int _durationMs = 0;

  /// Keep the playhead and duration while the player is alive.
  void capture() {
    playHeadTime();
    sourceDuration();
  }

  @override
  int? playHeadTime() {
    final position = _controller.getCurrentPosition();
    if (position != null) _playheadMs = position.inMilliseconds;
    return _playheadMs;
  }

  @override
  int? sourceDuration() {
    final duration = _controller.videoSourceDuration();
    if (duration > 0) _durationMs = duration;
    return _durationMs;
  }

  @override
  int? playerHeight() => _controller.playerHeight().round();

  @override
  int? playerWidth() => _controller.playerWidth().round();

  @override
  int? videoSourceHeight() => _controller.videoSourceHeight();

  @override
  int? videoSourceWidth() => _controller.videoSourceWidth();

  @override
  String? mimeType() => _controller.videoSourceMimeType();

  @override
  String? sourceUrl() => _dataSource.url;

  @override
  String? sourceHostName() => Uri.tryParse(_dataSource.url)?.host;

  @override
  bool? isLive() => _controller.isVideoSourceLive();

  @override
  bool? isPause() => _controller.isPlayerPaused();

  @override
  bool? isAutoPlay() => _controller.isPlayerAutoPlayOn();

  @override
  bool? preLoad() => _controller.playerPreLoadOn();

  @override
  bool? isBuffering() => _controller.isBuffering;

  @override
  bool? isFullScreen() => _controller.isPlayerFullScreen();

  @override
  ErrorModel getPlayerError() =>
      _controller.getPlayerError() ?? ErrorModel('', '');

  @override
  String? getSoftwareName() => fastPixPlayerName;

  @override
  String? getSoftwareVersion() => fastPixSdkVersion;

  // Not known to the player: the metrics SDK takes these from the
  // `variantChanged` attributes when the engine reports them.
  @override
  int? sourceFps() => null;

  @override
  int? sourceAdvertiseFrameRate() => null;

  @override
  String? sourceAdvertisedBitrate() => null;

  @override
  String? playerCodec() => null;

  @override
  String? getVideoCodec() => null;
}

/// [values] as the metrics SDK's ten numbered custom fields, in order. Any
/// beyond the tenth have no field to go in and are left out.
CustomData? fastPixMetricsCustomData(List<String>? values) {
  if (values == null || values.isEmpty) return null;
  String? at(int index) => index < values.length ? values[index] : null;
  return CustomData(
    at(0), at(1), at(2), at(3), at(4), //
    at(5), at(6), at(7), at(8), at(9),
  );
}
