import '../enums/fastpix_video_codec.dart';
import 'fastpix_codec_names.dart';

/// [manifest], an HLS master playlist, with only [codec]'s video variants.
///
/// For iOS, where AVPlayer has no codec preference and picks H.265 whenever a
/// stream offers it: handed a playlist without the other codec, it has nothing
/// else to choose. Only variant entries are removed — `#EXT-X-STREAM-INF` with
/// the URI line after it, and `#EXT-X-I-FRAME-STREAM-INF` — and every other
/// line is kept as it is.
///
/// Every URI is made absolute against [manifestUrl], because the result is
/// played from a `data:` URL, which has no base for a relative one to resolve
/// against.
///
/// Null when there is nothing to filter: not a master playlist, no variant in
/// [codec], or no variant in another codec.
String? fastPixFilterManifestByCodec(
  String manifest,
  FastPixVideoCodec codec,
  Uri manifestUrl,
) {
  final lines = manifest.split(RegExp(r'\r?\n'));
  if (lines.isEmpty || lines.first.trim() != '#EXTM3U') return null;

  var kept = 0;
  var dropped = 0;
  final out = <String>[];
  for (var i = 0; i < lines.length; i++) {
    final tag = lines[i].trim();
    if (!tag.startsWith('#EXT-X-STREAM-INF:')) {
      final line = _filteredLine(lines[i], codec, manifestUrl);
      if (line != null) out.add(line);
      continue;
    }
    final uriIndex = _nextUriLine(lines, i + 1);
    if (_variantMatches(tag, codec)) {
      kept++;
      out.addAll(_variantLines(lines, i, uriIndex, manifestUrl));
    } else {
      dropped++;
    }
    i = uriIndex;
  }
  if (kept == 0 || dropped == 0) return null;
  return out.join('\n');
}

/// The variant whose tag is at [start] and URI at [uriIndex], which is [lines]'
/// length when it has none. Tags between the two belong to the variant.
List<String> _variantLines(
  List<String> lines,
  int start,
  int uriIndex,
  Uri manifestUrl,
) => [
  ...lines.getRange(start, uriIndex),
  if (uriIndex < lines.length) _absolute(lines[uriIndex].trim(), manifestUrl),
];

/// [line], which is not a variant or its URI, with its URI made absolute. Null
/// when it is an I-frame variant in another codec than [codec].
String? _filteredLine(String line, FastPixVideoCodec codec, Uri manifestUrl) {
  final trimmed = line.trim();
  if (trimmed.startsWith('#EXT-X-I-FRAME-STREAM-INF:') &&
      !_variantMatches(trimmed, codec)) {
    return null;
  }
  if (trimmed.startsWith('#')) return _absoluteUriAttribute(line, manifestUrl);
  if (trimmed.isEmpty) return line;
  return _absolute(trimmed, manifestUrl);
}

/// The video codecs [manifest]'s variants are in, from their `CODECS`.
///
/// Empty when it is not a master playlist or no variant declares a video
/// codec — then which codecs it has cannot be told.
Set<FastPixVideoCodec> fastPixManifestCodecs(String manifest) {
  final lines = manifest.split(RegExp(r'\r?\n'));
  if (lines.isEmpty || lines.first.trim() != '#EXTM3U') return const {};
  final found = <FastPixVideoCodec>{};
  for (final line in lines) {
    final trimmed = line.trim();
    if (!trimmed.startsWith('#EXT-X-STREAM-INF:')) continue;
    final codecs = RegExp(r'CODECS="([^"]*)"').firstMatch(trimmed)?.group(1);
    found.addAll(FastPixCodecNames.allIn(codecs));
  }
  return found;
}

/// Whether a variant tag's `CODECS` names [codec]. A variant that declares no
/// codecs cannot be told apart, so it is kept with either choice.
bool _variantMatches(String tag, FastPixVideoCodec codec) {
  final codecs = RegExp(r'CODECS="([^"]*)"').firstMatch(tag)?.group(1);
  if (codecs == null) return true;
  final isVideoOfAnyKnownCodec = FastPixVideoCodec.values.any(
    (c) => c.isIn(codecs),
  );
  // Audio-only variants carry no video codec; they serve both choices.
  if (!isVideoOfAnyKnownCodec) return true;
  return codec.isIn(codecs);
}

/// The index of the first line from [from] that is a URI, or [lines]' length.
int _nextUriLine(List<String> lines, int from) {
  for (var i = from; i < lines.length; i++) {
    final trimmed = lines[i].trim();
    if (trimmed.isNotEmpty && !trimmed.startsWith('#')) return i;
  }
  return lines.length;
}

String _absolute(String uri, Uri base) {
  final parsed = Uri.tryParse(uri);
  if (parsed == null || parsed.hasScheme) return uri;
  return base.resolveUri(parsed).toString();
}

String _absoluteUriAttribute(String line, Uri base) =>
    line.replaceAllMapped(
      RegExp(r'URI="([^"]*)"'),
      (m) => 'URI="${_absolute(m.group(1)!, base)}"',
    );
