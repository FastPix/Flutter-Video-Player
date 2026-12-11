import 'dart:io';

import 'package:fastpix_video_player/fastpix_video_player.dart';
import 'package:fastpix_video_player/src/utils/fastpix_sdk_version.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Map<String, String> query({
    FastPixPlayerVideoQuality? min,
    FastPixPlayerVideoQuality? max,
    FastPixPlayerVideoQuality? resolution,
    FastpixPlayerRenditionOrder? order,
    String? token,
  }) =>
      Uri.parse(
        FastPixPlayerDataSource.hls(
          playbackId: 'abc',
          title: 't',
          token: token,
          minResolution: min,
          maxResolution: max,
          resolution: resolution,
          renditionOrder: order,
        ).url,
      ).queryParameters;

  const auto = FastPixPlayerVideoQuality.auto;

  group('quality options in the stream URL', () {
    test('none set sends none', () => expect(query(), isEmpty));

    test('each one set alone is the only one sent', () {
      const p720 = FastPixPlayerVideoQuality.p720;
      expect(query(min: p720), {'minResolution': '720p'});
      expect(query(max: p720), {'maxResolution': '720p'});
      expect(query(resolution: p720), {'resolution': '720p'});
      expect(query(order: FastpixPlayerRenditionOrder.desc), {
        'renditionOrder': 'desc',
      });
    });

    test('auto sends nothing, for itself or for the unset ones', () {
      expect(query(min: auto), isEmpty);
      expect(query(order: FastpixPlayerRenditionOrder.auto), isEmpty);
    });

    test('several set are all sent, with the token', () {
      expect(
        query(
          token: 'tok',
          min: FastPixPlayerVideoQuality.p360,
          max: FastPixPlayerVideoQuality.p1080,
          order: FastpixPlayerRenditionOrder.asc,
        ),
        {
          'token': 'tok',
          'minResolution': '360p',
          'maxResolution': '1080p',
          'renditionOrder': 'asc',
        },
      );
    });

    test('p140 is sent as the 144p the server accepts', () {
      expect(query(max: FastPixPlayerVideoQuality.p140), {
        'maxResolution': '144p',
      });
    });
  });

  test('the version sent to analytics is the one in pubspec.yaml', () {
    final version = RegExp(r'^version:\s*(\S+)', multiLine: true)
        .firstMatch(File('pubspec.yaml').readAsStringSync())!
        .group(1);
    expect(fastPixSdkVersion, version);
  });
}
