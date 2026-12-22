import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:fastpix_video_player/src/utils/fastpix_codec_names.dart';
import 'package:fastpix_video_player/src/utils/fastpix_manifest_codec_filter.dart';
import 'package:flutter_test/flutter_test.dart';

final _base = Uri.parse('https://stream.example.com/abc.m3u8?token=t');

const _mixed = '''
#EXTM3U
#EXT-X-VERSION:5
#EXT-X-INDEPENDENT-SEGMENTS
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="default",URI="audio/a.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=4600000,CODECS="avc1.64001e,mp4a.40.2",RESOLUTION=854x480,AUDIO="aud"
https://cdn.example.com/avc480.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=10900000,CODECS="avc1.64001f,mp4a.40.2",RESOLUTION=1280x720,AUDIO="aud"
avc720.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2400000,CODECS="hvc1.1.2.L90.80,mp4a.40.2",RESOLUTION=854x480,AUDIO="aud"
https://cdn.example.com/hevc480.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=7300000,CODECS="hvc1.1.2.L93.80,mp4a.40.2",RESOLUTION=1280x720,AUDIO="aud"
hevc720.m3u8
#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=900000,CODECS="avc1.64001f",RESOLUTION=1280x720,URI="avc_iframe.m3u8"
#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=300000,CODECS="hvc1.2.4.L123.B0",RESOLUTION=1280x720,URI="hevc_iframe.m3u8"
''';

List<String> _variantUris(String manifest) {
  final lines = manifest.split('\n');
  return [
    for (var i = 0; i < lines.length; i++)
      if (lines[i].startsWith('#EXT-X-STREAM-INF')) lines[i + 1],
  ];
}

void main() {
  test('H.264 keeps only the H.264 variants, with absolute URIs', () {
    final out = fastPixFilterManifestByCodec(
      _mixed,
      FastPixVideoCodec.h264,
      _base,
    )!;
    expect(_variantUris(out), [
      'https://cdn.example.com/avc480.m3u8',
      'https://stream.example.com/avc720.m3u8',
    ]);
    expect(out, isNot(contains('hvc1')));
    expect(out, contains('URI="https://stream.example.com/avc_iframe.m3u8"'));
    expect(out, isNot(contains('hevc_iframe')));
  });

  test('H.265 keeps only the H.265 variants', () {
    final out = fastPixFilterManifestByCodec(
      _mixed,
      FastPixVideoCodec.h265,
      _base,
    )!;
    expect(_variantUris(out), [
      'https://cdn.example.com/hevc480.m3u8',
      'https://stream.example.com/hevc720.m3u8',
    ]);
    expect(out, isNot(contains('avc1')));
  });

  test('every other line is kept, its URIs made absolute', () {
    final out = fastPixFilterManifestByCodec(
      _mixed,
      FastPixVideoCodec.h264,
      _base,
    )!;
    expect(out, startsWith('#EXTM3U\n#EXT-X-VERSION:5\n'));
    expect(out, contains('#EXT-X-INDEPENDENT-SEGMENTS'));
    expect(
      out,
      contains('URI="https://stream.example.com/audio/a.m3u8"'),
    );
  });

  test('nothing to filter in a single-codec master', () {
    final h264Only = _mixed
        .split('\n')
        .where((l) => !l.contains('hvc1') && !l.contains('hevc'))
        .join('\n');
    expect(
      fastPixFilterManifestByCodec(h264Only, FastPixVideoCodec.h264, _base),
      isNull,
    );
    expect(
      fastPixFilterManifestByCodec(h264Only, FastPixVideoCodec.h265, _base),
      isNull,
    );
  });

  test('a media playlist or anything else is left alone', () {
    const media = '#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4.0,\nseg0.m4s\n';
    expect(
      fastPixFilterManifestByCodec(media, FastPixVideoCodec.h264, _base),
      isNull,
    );
    expect(
      fastPixFilterManifestByCodec('<html>', FastPixVideoCodec.h264, _base),
      isNull,
    );
  });

  test('a variant without CODECS is kept with either choice', () {
    const manifest = '#EXTM3U\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1\nplain.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=2,CODECS="avc1.64001f"\navc.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=3,CODECS="hvc1.1.2.L93.80"\nhevc.m3u8\n';
    final out = fastPixFilterManifestByCodec(
      manifest,
      FastPixVideoCodec.h265,
      _base,
    )!;
    expect(_variantUris(out), [
      'https://stream.example.com/plain.m3u8',
      'https://stream.example.com/hevc.m3u8',
    ]);
  });

  test('CRLF line endings are read', () {
    final out = fastPixFilterManifestByCodec(
      _mixed.replaceAll('\n', '\r\n'),
      FastPixVideoCodec.h264,
      _base,
    )!;
    expect(_variantUris(out), hasLength(2));
  });

  group('fastPixManifestCodecs', () {
    test('names every video codec of the variants', () {
      expect(fastPixManifestCodecs(_mixed), {
        FastPixVideoCodec.h264,
        FastPixVideoCodec.h265,
      });
    });

    test('a single-codec master names one', () {
      const master = '#EXTM3U\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=1,CODECS="avc1.64001f,mp4a.40.2"\n'
          'a.m3u8\n';
      expect(fastPixManifestCodecs(master), {FastPixVideoCodec.h264});
    });

    test('nothing when codecs are not declared, or it is not a master', () {
      const undeclared = '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\na.m3u8\n';
      expect(fastPixManifestCodecs(undeclared), isEmpty);
      expect(fastPixManifestCodecs('not a playlist'), isEmpty);
    });
  });

  test('FastPixCodecNames.parse reads MIME types, four-character codes and '
      'CODECS entries', () {
    expect(FastPixCodecNames.parse('video/hevc'), FastPixVideoCodec.h265);
    expect(FastPixCodecNames.parse('video/avc'), FastPixVideoCodec.h264);
    expect(FastPixCodecNames.parse('hev1'), FastPixVideoCodec.h265);
    expect(FastPixCodecNames.parse('avc1.64001f'), FastPixVideoCodec.h264);
    expect(FastPixCodecNames.parse('video/av01'), isNull);
    expect(FastPixCodecNames.parse(null), isNull);
  });
}
