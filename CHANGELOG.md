# Changelog

## [1.2.2]

### Added
- **Video codec selection**: `setPreferredCodec(FastPixVideoCodec.h264)` or `.h265`. With `null` (the default) the player plays H.265 when the video has it and the device decodes it in hardware, otherwise H.264. `getQualityLevels()` lists only the playing codec's levels. On iOS a codec change during playback reloads the video at its position
- **Codec fallback**: when the set codec can't play, the other one plays and a `codecFallback` warning (`FastPixCodecFallbackEvent`) is emitted, with a `reason` (`FastPixCodecErrorCode`: `codecUnavailable` or `decoderUnavailable`). When neither can play, an `error` with code `FP_CODEC_DECODER_UNAVAILABLE` is emitted
- **Current codec**: `getCurrentCodec()` and the `codecChanged` event (`FastPixCodecChangedEvent`)
- **Widevine L1 on Android 6.0+**: L1 devices now play at L1, so L1-only licences play. L3 devices, emulators, Android 5.x and iOS are unchanged. No code change needed. See [Widevine security level](README.md#widevine-security-level-android)

### Changed
- **Requires Flutter 3.38.1 and Dart 3.10 or later** (was Flutter 1.17 and Dart 3.7.2)
- Dependencies: `fastpix_flutter_core_data` ^2.0.2 (was ^1.0.2), `device_info_plus` ^13.2.0 (was ^11.5.0) and the new `package_info_plus` ^10.2.1. The player's public API is unchanged
- On Widevine L1, preloaded DRM videos start their decoder only when played
- On Widevine L1, protected video is black in screenshots and recordings, even with `secureScreen: false`
- `better_player_plus` constraint is `>=1.2.1 <1.2.2` (was `1.2.1`)

## [1.2.1]

### Added
- `incrementPlaybackRate()`, `decrementPlaybackRate()`, `resetPlaybackRate()`
- `toggleMute()`, `isMuted()`, `getCurrentVolume()` (player volume only)
- `fastPixVolumeDidChange` event, including hardware volume buttons
- `setPreferredAudioTrack()`, `setPreferredSubtitleTrack()`, `setSubtitlesOffByDefault()`
- `setSubtitleTrackById()`
- Track events: `audioTrackSwitching`, `audioTrackFailed`, `subtitlesLoadedFailed`, `subtitleCueChange`, with `FastPixTrackError`
- `isSelected`, `isDefault`, `languageName` on `FastPixAudioTrack` and `FastPixSubtitleTrack`
- In-manifest subtitles keep working through network drops and offline
- `BetterPlayerBufferingConfiguration` exported

### Changed
- `setPlaybackRate` snaps to the nearest supported speed (0.25x–2.0x)
- Speed and volume carry over to the next source
- The player is no longer disposed when its view leaves the screen; call `controller.dispose()`
- `setVolume` limits out-of-range values to 0.0–1.0 instead of throwing
- `playbackStateStream` position updates every 300 ms (was about 600 ms)
- Each video starts on the saved language, else `DEFAULT=YES`, else the first track; use `setSubtitlesOffByDefault(true)` for the old subtitles-off start
- `audioTracksReady` and `subtitleTracksReady` can fire more than once per source
- Captions drawn at 12pt (was 14pt) in portrait on phones and in Picture-in-Picture
- Android: looping videos resume sooner after a stall
- iOS: picked quality reapplied every 2 s
- iOS: playing forward buffer set to 10 s, so quality changes show within about 10 s

### Fixed
- Android: crash when a playlist or segment fails to load (media3 1.10.1)
- Android: release builds crashing on launch under R8
- Error 422 when only some quality options were set
- `p140` rejected by the server
- Duplicate languages in the audio menu
- Analytics reporting the wrong SDK version
- Selected subtitle lost after a network reload
- Position freezing after seeking near the end of a looping video
- iOS: `isBuffering` stuck `true`
- Debug logs removed from play, pause, seek and Picture-in-Picture

## [1.2.0]

### Added
- **Player aspect ratio**: `FastPixPlayer.aspectRatio` (default 16:9) and `matchVideoAspectRatio` (also on `FastPixVideoSurface`), which sizes the player to the video once its size is known
- **Video fit**: `FastPixPlayerConfiguration.videoFit` — `contain` (default) or `cover`, on Android and iOS. Part of the preload adoption fingerprint
- **FairPlay**: content keys declare `AVStreamingKeyDeliveryContentKeyType`, as Apple's FPS sample does. No behaviour change was observed
- **Seek preview spritesheets**: on-demand sources load the FastPix spritesheet in the background, giving a seek bar a thumbnail for any position. Not available for live
- **Advanced spritesheets**: `enableAdvancedSpritesheet: true` loads a thumbnail every `advancedSpritesheetInterval` seconds (1–10; out of range uses `10`) instead of the normal sheet. An interval not generated yet is retried after 1, 2, 4, 8 and 15 seconds
- **Spritesheet configuration**: `FastPixPlayerConfiguration.spritesheetConfiguration` — `enableSpritesheet` (default `true`), `enableAdvancedSpritesheet` (default `false`), `advancedSpritesheetInterval` (default `10`)
- **Images host**: `imagesHost` on the data source, derived from `customDomain` (`stream.fastpix.co` → `images.fastpix.co`), default `images.fastpix.com`. A domain that is not `stream.*` gets a time-only preview
- **Spritesheet API**: `spritesheet`, `spritesheetStream`, `spritesheetStatus`, `spritesheetTileAt(position)`; the `FastPixSeekPreview` widget; events `spritesheetLoadStarted`, `spritesheetLoaded`, `spritesheetImageReady`, `spritesheetFailed` (with `FastPixSpritesheetErrorCode`). Failures never affect playback
- **Large spritesheets**: an image too large to decode at full size is decoded at a reduced size
- **`cancelScrub()`**: abandons a scrub without seeking, for a seek bar torn down mid-drag (entering fullscreen or PiP rebuilds the controls without ending the drag). Emits no `scrubEnded`
- **Now Playing** (iOS): the playing source's title, duration, position and playback rate are shown on the lock screen and in Control Center, and their play, pause and seek commands are handled like taps in the app, with the same events and analytics. Cleared while casting to Chromecast. `FastPixPlayerConfiguration.enableNowPlaying` (default `true`)
- **DRM licence counts** (iOS): `FastPixDrmLog` now counts actual licence acquisitions — `acquiredCount`, `acquisitionFailureCount`, `retriedAcquisitionCount` — and logs `acquired=`, `failed=` and `retried=`
- **Prerendering**: the next playlist item is held ready on a hidden surface, so Next and autoplay-next show video at once. On by default; skipped for DRM, live, PiP, Cast and background, and never a playback error
- **Prerender configuration**: `prerenderConfiguration` — `enablePrerender` (default `true`), `prerenderOnCellular` (default `true`); `updatePrerenderConfiguration` changes it at run time
- **Prerender API**: `prerender(source)`, `cancelPrerender`, `prerenderStatusOf`; events `prerenderRequested`, `prerenderReady`, `prerenderFailed`

### Changed
- **iOS letterboxes by default**, matching Android; it previously cropped. Use `videoFit: FastPixVideoFit.cover` for the old behaviour
- **`startAt` resumes before the first frame**: the player is positioned at `startAt` and only then started, for fresh and preloaded players alike, so a resumed video never shows its opening seconds first
- Skip-segment seeks are ignored while the viewer is scrubbing
- **Engine limited to `better_player_plus: ">=1.2.1 <1.3.0"`**, from `^1.2.1`; prerendering depends on its internals
- iOS: `pip.enabled = false` now also stops windows iOS opens by itself

### Fixed
- Android PiP: captions were sometimes drawn at full size
- Android PiP: vertical videos opened in a landscape window and did not fill it
- FairPlay: licence requests for different titles now run concurrently instead of one at a time
- FairPlay: a 5xx or network failure on a licence request is retried up to 3 times (4xx fails immediately), without blocking other loading
- FairPlay: time to first frame reduced from **22.1s to 2.9s** in device testing
- A source that failed because the device had no network is reloaded automatically when the network returns, resuming where it stopped. A failed platform player never recovers on its own, so the video stayed stuck until the viewer loaded a different source and came back to it
- iOS PiP: stalls after a seek no longer freeze the window
- Android 13+: the nearby devices permission is requested once per process instead of on every discovery
- Play on a failed source reloads it instead of doing nothing
- iOS: the lock screen showed a playing state after a video ended
- iOS PiP: a screen lock now pauses the video until unlock; the window stays open
- iOS PiP: closing the window from its own button, or by locking the phone, left the player black or unplayable
- iOS PiP: the next playlist item played in the window and the app at once

## [1.1.2]

### Added
- **Playlists**: `setPlaylist(items, {startIndex, configuration})` and `setPlaylistFromJson(json, ...)` play an ordered list on one controller
- **Navigation**: `next()`, `previous()`, `jumpTo(index)`, each reporting whether the index moved, plus `clearPlaylist()`, the index getters, `playlistState` and `playlistStateStream`
- **Autoplay and repeat**: `autoPlayNext` (default `false`) and `repeatMode` (`off` / `one` / `all`, default `off`), independent of `FastPixPlayerDataSource.loop`
- **Playlist validation**: `FastPixPlaylistException` with a `FastPixPlaylistErrorCode` and the offending `itemIndex`. A rejected playlist changes nothing
- **Source switching**: `loadPlaybackId(source)` replaces the playing source, disposing the outgoing engine player, recycling the metrics session and reopening the analytics sequence
- **Preload windowing**: playlist neighbours are warmed after each load, `preloadRadius` deep (default `2`, `0` disables)
- **Skip segments**: `skipSegments` on the data source, with `activeSkipSegment`, `skipCurrentSegment()` and the `skipAvailable` / `skipHidden` events
- **Skip validation**: once per source, at the first usable duration. A rejected segment emits `skipFailed` and leaves its siblings active
- **Data source**: `skipSegments`, `startAt`, `endAt` and `fromJson`
- **Custom UI**: `FastPixVideoSurface` draws video alone. The controller adds `playbackStateStream`, `togglePlayPause()`, `seekForward()` / `seekBackward()`, scrub, `setPlaybackRate()`, and quality, audio and subtitle selection. Failures reach the error channel as a `FastPixCustomUIErrorCode` instead of throwing
- **Picture-in-Picture**: `controller.pip` — `enterPip()`, `exitPip()`, `togglePip()`, `isPipAvailable()`, `isPipActive`, `enabled`, `autoEnterOnBackground`, `setPipAudioBehavior()` — plus `FastPixPipChangedEvent` and `pipBuilder`. Needs `android:supportsPictureInPicture` and the iOS `audio` background mode
- **Playlist panel**: `FastPixPlaylistPanel`, the queue the bundled skin opens
- **Event types**: `playlistChanged`, `playlistItemChanged`, `playlistEnded`, `skipAvailable`, `skipHidden`, `skipCompleted`, `skipFailed`, `playbackRateChanged`, `scrubStarted`, `scrubEnded`, `qualityLevelsReady`, `qualityLevelChanged`, `audioTracksReady`, `audioTrackChanged`, `subtitleTracksReady`, `subtitleChanged`, `pipChanged`
- **Controls configuration**: `enableSkips` (default `false`; the skin's ±10 s seek buttons, unrelated to skip segments), `showPlaylistControls`, `showPlaylistPanel`, `showCastWhenNoDevices`
- **`sourceGeneration`**: a `ValueListenable<int>`, incremented once per source load

### Changed
- Every playback event carries `playbackId`, and `playlistIndex` when a playlist is set. Nothing existing changed
- `FastPixPlayer` and `FastPixVideoSurface` re-read the engine player on `sourceGeneration` instead of latching it at mount
- The cast glyph shows before discovery finds a receiver, governed by `showCastWhenNoDevices`
- Picture-in-Picture survives a playlist advance
- Captions are scaled to the Picture-in-Picture window
- Automatic advance is suppressed while casting; explicit navigation still works
- `dispose()` releases the playlist, so no advance, warm or event follows it


## [1.0.2]

### Added
- **Preloading**: `FastPixPreloadManager` warms upcoming sources so the next tap skips the manifest fetch, license acquisition and decoder setup. Two strategies — `network` warms the connection and manifest, `player` builds a detached player that playback then adopts. Warm depth, per-platform player caps, Cast awareness and a full event stream included
- **Precaching**: `FastPixPrecacheManager` writes manifest and segment bytes to disk ahead of playback, with byte accounting, request coalescing and its own event stream. Reads back into playback on Android; on iOS it stores but does not yet shorten a later start
- **Chromecast**: `FastPixCastController` for discovery, session management, remote transport control, receiver volume and subtitle selection, with `startCastingFrom` / `stopCastingTo` moving playback between phone and TV at the position it left off. Cast failures are normalized into `FastPixCastErrorCode`, including the Android 13+ nearby devices permission that otherwise makes discovery find nothing silently
- **Screen capture protection**: `secureScreen` on `FastPixPlayerDrmConfiguration` applies Android's `FLAG_SECURE` while a DRM source plays. On by default, best effort, and window wide

### Changed
- **iOS FairPlay setup is now self-contained.** The resource-loader patch ships inside the plugin and installs itself at registration, so the manual edit to the cached engine that iOS DRM used to require is no longer needed. Nothing to do on upgrade — remove the manual patch step from your build if you scripted it
- **Engine floor raised to `better_player_plus: ^1.2.1`**, from `^1.0.8`. FairPlay relies on the engine's Objective-C surface, which settled in 1.2.1. The old floor allowed older engines to satisfy the constraint, so a project resolving to one could see iOS DRM behave inconsistently. Raising the floor makes the supported engine explicit rather than resolution-dependent. Most projects already resolve to 1.2.1 or later and will see no change
- Pinned the Material control theme in the iOS player so controls render consistently across platforms
- Reworked the example app UI, including working subtitles and cast track selection

### Documentation
- Corrected the stated cause of disabled iOS HLS caching. It is the local cache proxy failing on signed FastPix URLs with `CoreMediaErrorDomain -12642`, not FairPlay holding the asset's single resource-loader delegate. The distinction matters because caching is off for unprotected iOS HLS too
- Corrected the `FastPixPlayerDrmConfiguration.validate` signature, the reachable set of pre-flight DRM error codes, two Chromecast behaviours around DRM refusal and local resume, and the Android manifest snippet, which was missing `FOREGROUND_SERVICE_MEDIA_PLAYBACK`

## [1.0.1]

### Added
- **DRM Playback**: Protected playback via `FastPixPlayerDrmConfiguration` with Widevine (Android) and FairPlay (iOS) support, configured through `FastPixPlayerDataSource.drmConfiguration`
- **DRM Error Handling**: `FastPixDrmException`, `FastPixDrmErrorCode`, and `FastPixDrmErrorClassifier` for categorized DRM failures, including token-related and retryable error detection
- **Custom Error UI**: `errorWidgetBuilder` and `drmErrorWidgetBuilder` on the player widget, plus a `diagnoseErrors` flag to run diagnostics automatically on failure
- **Example App**: Full runnable example application demonstrating standard and DRM playback

### Changed
- Caching is now automatically disabled for DRM-protected sources and for
  **all iOS playback**. On iOS, better_player's cache serves bytes through an
  `AVAssetResourceLoader`, which cannot back an HLS playlist and caused
  AVFoundation to reject healthy streams with `CoreMediaErrorDomain -12642`.
  `cacheEnabled: true` is silently ignored on iOS as a result; Android caching
  is unaffected.

### Tests
- Added coverage for playback diagnostics, DRM error classification, error widget rendering, and controller lifecycle

## [1.0.0]

### Changed
- **BREAKING**: Updated default streaming base URL from `https://stream.fastpix.io` to `https://stream.fastpix.com`
- Updated FastPix Dashboard, documentation, and streaming domain references from `.io` to `.com` across README and issue templates

## [0.2.0]

### Added
- In-built data analytics 

## [0.1.0]

### Initial Release Flutter Player SDK
- **Player Controller**: `FastPixPlayerController` for managing player state and lifecycle
- **HLS Support**: Native HLS (HTTP Live Streaming) playback support
- **Private and Public media playback support**: Simplified video playback using FastPix playback IDs
- **Auto Playback**: Configurable auto-play functionality with WiFi-only option
- **Loop Playback**: Video looping capability for continuous viewing
- **Security Features**: Token-based authentication for private
- **Error Handling**: Comprehensive error handling with categorized error types and severity levels
- **Subtitle Support**: Automatic subtitle detection and manual subtitle switching
- **Stream Type Support**: Both on-demand and live streaming capabilities
- **Quality Control**: Advanced video quality management with resolution controls
- **Progress Tracking**: Built-in progress bar with time remaining display
- **Fullscreen Support**: Fullscreen playback capability
- **Quality Selection**: Manual quality selection with quality control widget
- **Cache Management**: Video caching for improved playback performance for on-demand media playback
- **Custom Domain Support**: Support for custom streaming domains

### Platform Support
- **Android**: Full Android support with native integration
- **iOS**: Full iOS support with native integration
