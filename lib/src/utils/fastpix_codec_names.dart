import '../enums/fastpix_video_codec.dart';

/// What Android and HLS manifests call each codec. Internal: not exported.
extension FastPixCodecNames on FastPixVideoCodec {
  /// The codec's MIME type on Android.
  String get mimeType => switch (this) {
    FastPixVideoCodec.h264 => 'video/avc',
    FastPixVideoCodec.h265 => 'video/hevc',
  };

  /// How its entries in a manifest's `CODECS` attribute start.
  List<String> get _prefixes => switch (this) {
    FastPixVideoCodec.h264 => const ['avc1', 'avc3'],
    FastPixVideoCodec.h265 => const ['hvc1', 'hev1'],
  };

  /// Whether [codecs], a manifest's `CODECS` attribute such as
  /// `avc1.64001f,mp4a.40.2`, names this codec.
  bool isIn(String? codecs) =>
      codecs != null &&
      codecs
          .toLowerCase()
          .split(',')
          .any((codec) => _prefixes.any(codec.trim().startsWith));

  /// The codec named by [value]: an Android MIME type (`video/hevc`), an iOS
  /// format four-character code (`hvc1`) or a `CODECS` entry. Null for any
  /// other.
  static FastPixVideoCodec? parse(String? value) {
    if (value == null) return null;
    final lower = value.trim().toLowerCase();
    for (final codec in FastPixVideoCodec.values) {
      if (lower == codec.mimeType || codec.isIn(lower)) return codec;
    }
    return null;
  }

  /// The video codecs [codecs], a `CODECS` attribute, names.
  static Set<FastPixVideoCodec> allIn(String? codecs) => {
    for (final codec in FastPixVideoCodec.values)
      if (codec.isIn(codecs)) codec,
  };
}
