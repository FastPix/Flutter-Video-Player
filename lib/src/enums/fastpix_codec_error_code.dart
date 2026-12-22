/// Why the codec set with `FastPixPlayerController.setPreferredCodec` could
/// not play a video.
///
/// When the other codec can play, it plays instead and this is the `reason`
/// of a `FastPixCodecFallbackEvent` warning. When nothing in the video can
/// play, it is the code of a `FastPixPlayerErrorEvent`.
///
/// Raised only for an explicit codec: with none set the player picks one
/// itself and never fails for this reason.
enum FastPixCodecErrorCode {
  /// The device has no decoder for the codec. As an error: the video had
  /// nothing else, the player failed to decode it, and its own error is kept
  /// in `FastPixPlayerErrorEvent.data`, under `underlyingError`.
  decoderUnavailable('FP_CODEC_DECODER_UNAVAILABLE'),

  /// The video has no renditions in the codec: it is encoded in the other
  /// codec only, which plays instead.
  codecUnavailable('FP_CODEC_UNAVAILABLE');

  const FastPixCodecErrorCode(this.code);

  /// Stable string code, sent as `FastPixPlayerErrorEvent.code`.
  final String code;
}
