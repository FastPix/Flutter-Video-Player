import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:better_player_plus/better_player_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../enums/fastpix_video_codec.dart';
import '../models/fastpix_player_data_source.dart';
import 'fastpix_codec_names.dart';
import 'fastpix_manifest_codec_filter.dart';
import 'fastpix_prerender_channel.dart';

/// Applies a video codec to the platform player, and reads back the one
/// playing.
///
/// Android: sets the engine player's `ExoPlayer` preference ([apply]).
///
/// iOS: AVPlayer has no codec preference, so the master playlist is fetched
/// ([fetchMaster]), filtered to the codec and registered with the plugin
/// before the engine builds its player ([registerFiltered]); the plugin opens
/// the asset from the filtered text. See `FastPixCodecManifests.swift`.
///
/// Every call is best effort and never throws.
class FastPixCodecBridge {
  const FastPixCodecBridge._();

  static const MethodChannel _channel = MethodChannel(
    'fastpix_video_player/precache',
  );

  static const Duration _pollInterval = Duration(milliseconds: 10);

  /// How long a platform player may take to be created.
  static const Duration _createTimeout = Duration(seconds: 10);

  static Future<bool>? _hardwareHevc;

  /// Whether this device decodes H.265 in hardware. Asked once per process.
  /// False off Android and iOS, and when the platform cannot say.
  static Future<bool> hardwareDecodesHevc() => _hardwareHevc ??= () async {
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('canDecodeHevc') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      if (kDebugMode) debugPrint('FastPixCodec: $error');
      return false;
    }
  }();

  /// Forget [hardwareDecodesHevc]'s answer, so a test can give another.
  @visibleForTesting
  static void resetForTesting() => _hardwareHevc = null;

  /// The codec the player picks when none is set: H.265 when the device
  /// decodes it in hardware, else H.264. A video without it plays the other.
  static Future<FastPixVideoCodec> automatic() async =>
      await hardwareDecodesHevc()
          ? FastPixVideoCodec.h265
          : FastPixVideoCodec.h264;

  /// On Android, make [player] play [codec] when a video has it.
  ///
  /// With [strict] and no decoder for [codec] on the device, [player] is
  /// given only [codec]'s renditions, so it fails to decode them rather than
  /// playing the other codec. Otherwise this is a preference, and the engine's
  /// size and bitrate caps still apply.
  ///
  /// Waits for the platform player to be created, which comes before it has
  /// read the manifest, for as long as [isCurrent], up to [_createTimeout].
  /// Whether the device can decode [codec]; null off Android or when the
  /// platform player could not be reached.
  static Future<bool?> apply(
    BetterPlayerController player,
    FastPixVideoCodec codec, {
    required bool strict,
    required bool Function() isCurrent,
  }) async {
    if (defaultTargetPlatform != TargetPlatform.android) return null;
    final textureId = await _textureId(player, isCurrent);
    if (textureId == null) return null;
    try {
      return await _channel.invokeMethod<bool>('setPreferredVideoCodec', {
        'textureId': textureId,
        'mimeType': codec.mimeType,
        'strict': strict,
      });
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      if (kDebugMode) debugPrint('FastPixCodec: $error');
      return null;
    }
  }

  /// The codec [player] is decoding now, as the platform reports it, or null
  /// when it cannot say.
  ///
  /// Android reads the format of the video being decoded. iOS reads the
  /// playing item's video format and the bitrate it is streaming, which is
  /// matched to a rendition of [player]'s manifest.
  static Future<FastPixVideoCodec?> playing(
    BetterPlayerController player,
  ) async {
    final textureId = fastPixEngineTextureId(player);
    if (textureId == null) return null;
    final Object? answer;
    try {
      answer = await _channel.invokeMethod<Object?>('getCurrentVideoCodec', {
        'textureId': textureId,
      });
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      if (kDebugMode) debugPrint('FastPixCodec: $error');
      return null;
    }
    if (answer is String) return FastPixCodecNames.parse(answer);
    if (answer is! Map) return null;
    final format = FastPixCodecNames.parse(answer['subtype'] as String?);
    if (format != null) return format;
    final bitrate = (answer['indicatedBitrate'] as num?)?.round();
    if (bitrate == null || bitrate <= 0) return null;
    // A bitrate both codecs share cannot say which is playing.
    final codecs = {
      for (final track in player.betterPlayerAsmsTracks)
        if (track.bitrate == bitrate) ...FastPixCodecNames.allIn(track.codecs),
    };
    return codecs.length == 1 ? codecs.single : null;
  }

  static Future<int?> _textureId(
    BetterPlayerController player,
    bool Function() isCurrent,
  ) async {
    var textureId = fastPixEngineTextureId(player);
    final waited = Stopwatch()..start();
    while (textureId == null) {
      await Future<void>.delayed(_pollInterval);
      if (!isCurrent() || waited.elapsed > _createTimeout) return null;
      textureId = fastPixEngineTextureId(player);
    }
    return textureId;
  }

  /// How long the master fetch may take before playback goes ahead without
  /// it.
  static const Duration _fetchTimeout = Duration(seconds: 5);

  /// How long to wait before asking for the master a second time.
  static const Duration _retryDelay = Duration(milliseconds: 300);

  /// [dataSource]'s master playlist, or null when it could not be fetched.
  ///
  /// On iOS a failure that may pass is tried once more: without the master
  /// the codec cannot be enforced there. Android enforces it in the player.
  static Future<String?> fetchMaster(FastPixPlayerDataSource dataSource) async {
    try {
      final url = dataSource.url;
      final headers = dataSource.toBetterPlayerDataSource().headers;
      var reply = await _fetch(Uri.parse(url), headers);
      if (reply.mayPass && defaultTargetPlatform == TargetPlatform.iOS) {
        await Future<void>.delayed(_retryDelay);
        reply = await _fetch(Uri.parse(url), headers);
      }
      return reply.text;
    } on ArgumentError catch (error) {
      if (kDebugMode) debugPrint('FastPixCodec: $error');
      return null;
    } on FormatException {
      return null;
    } on Exception catch (error) {
      // An unusable DRM configuration, reported by the load itself.
      if (kDebugMode) debugPrint('FastPixCodec: $error');
      return null;
    }
  }

  /// On iOS, register [manifest], [dataSource]'s master, filtered to
  /// [codec], so the player built next plays only [codec]. The registered
  /// URL, or null when nothing was registered and the master plays as served:
  /// off iOS, and when the master is not in two codecs.
  ///
  /// DRM sources too: the `skd://` key URIs are kept, and the plugin finds the
  /// licence by the URL playback asked for, not by the filtered one.
  static Future<String?> registerFiltered(
    FastPixPlayerDataSource dataSource,
    FastPixVideoCodec codec,
    String manifest,
  ) async {
    if (defaultTargetPlatform != TargetPlatform.iOS) return null;
    try {
      final url = dataSource.url;
      final filtered = fastPixFilterManifestByCodec(
        manifest,
        codec,
        Uri.parse(url),
      );
      if (filtered == null) return null;
      final registered = await _channel.invokeMethod<bool>(
        'registerCodecManifest',
        {'url': url, 'text': filtered},
      );
      if (registered == true) return url;
      // The hook that reads it is missing; leave nothing behind.
      await clearManifest(url);
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      if (kDebugMode) debugPrint('FastPixCodec: $error');
      return null;
    } on ArgumentError catch (error) {
      if (kDebugMode) debugPrint('FastPixCodec: $error');
      return null;
    }
  }

  /// Stop opening [url] from a filtered master. Never throws.
  static Future<void> clearManifest(String url) async {
    try {
      await _channel.invokeMethod<void>('clearCodecManifest', {'url': url});
    } on MissingPluginException {
      // Nothing was registered.
    } on PlatformException catch (error) {
      if (kDebugMode) debugPrint('FastPixCodec: $error');
    }
  }

  /// Whether [status] is a server failure another request may not meet.
  static bool _mayPass(int status) =>
      status >= HttpStatus.internalServerError ||
      status == HttpStatus.requestTimeout ||
      status == HttpStatus.tooManyRequests;

  /// The text at [url], or null with whether the failure may pass.
  static Future<({String? text, bool mayPass})> _fetch(
    Uri url,
    Map<String, String>? headers,
  ) async {
    final client = HttpClient()..connectionTimeout = _fetchTimeout;
    try {
      final request = await client.getUrl(url).timeout(_fetchTimeout);
      headers?.forEach(request.headers.set);
      final response = await request.close().timeout(_fetchTimeout);
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        return (text: null, mayPass: _mayPass(response.statusCode));
      }
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(_fetchTimeout);
      return (text: text, mayPass: false);
    } on IOException catch (error) {
      if (kDebugMode) debugPrint('FastPixCodec: master fetch failed: $error');
      return (text: null, mayPass: true);
    } on TimeoutException {
      if (kDebugMode) debugPrint('FastPixCodec: master fetch timed out');
      return (text: null, mayPass: true);
    } on FormatException {
      return (text: null, mayPass: false);
    } finally {
      client.close(force: true);
    }
  }
}
