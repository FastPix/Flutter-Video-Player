import '../enums/fastpix_codec_error_code.dart';
import '../enums/fastpix_video_codec.dart';
import '../models/fastpix_player_event.dart';

/// Where a codec error's `data` keeps the player's own error text.
const String fastPixUnderlyingErrorKey = 'underlyingError';

/// Whether [error] reports a codec, set with `setPreferredCodec`, that could
/// not be played.
bool fastPixIsCodecError(FastPixPlayerErrorEvent? error) =>
    error != null &&
    FastPixCodecErrorCode.values.any((code) => code.code == error.code);

/// The error event for [code] and the [codec] that was set. [underlyingError]
/// is the player's own error, when it reported one.
FastPixPlayerErrorEvent fastPixCodecError(
  FastPixCodecErrorCode code,
  FastPixVideoCodec codec, {
  String? underlyingError,
}) {
  final name = _name(codec);
  return FastPixPlayerErrorEvent(
    timestamp: DateTime.now(),
    message: switch (code) {
      FastPixCodecErrorCode.decoderUnavailable =>
        "This device can't play $name video",
      FastPixCodecErrorCode.codecUnavailable =>
        "This video isn't available in $name",
    },
    code: code.code,
    data:
        underlyingError == null
            ? null
            : <String, dynamic>{fastPixUnderlyingErrorKey: underlyingError},
  );
}

/// The warning for playing [codec] because [requested] could not play, for
/// [reason]. [codec] is what Auto plays for the video: the only codec left that
/// can play it.
String fastPixCodecFallbackMessage(
  FastPixCodecErrorCode reason,
  FastPixVideoCodec requested,
  FastPixVideoCodec codec,
) {
  final wanted = _name(requested);
  final playing = _name(codec);
  return switch (reason) {
    FastPixCodecErrorCode.decoderUnavailable =>
      "This device can't play $wanted, so the video is playing in Auto "
          '($playing).',
    FastPixCodecErrorCode.codecUnavailable =>
      "$wanted isn't available for this video, so it's playing in Auto "
          '($playing).',
  };
}

String _name(FastPixVideoCodec codec) => switch (codec) {
  FastPixVideoCodec.h264 => 'H.264',
  FastPixVideoCodec.h265 => 'H.265',
};
