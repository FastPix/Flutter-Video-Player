# fastpix_player_example

A runnable demo of the [`fastpix_video_player`](../) package, built as a small
streaming app rather than a single playback form. It browses a catalog of
streams, plays public, private and DRM protected media, casts to Chromecast,
and puts the preloading, precaching and prerendering machinery on screen so you
can watch it work.

It uses none of the bundled player skin. Video is drawn by the headless
`FastPixVideoSurface`, and every control over it belongs to the app, built on
the SDK's public API alone. See [Custom UI](#custom-ui).

## Running

The example depends on the package from the parent directory (`path: ../`), so
no publishing step is needed:

```bash
cd example
flutter pub get
flutter run
```

It starts with a catalog of placeholder playback IDs, which don't play. Add
your own playback IDs:

```bash
flutter run --dart-define=FASTPIX_PLAYBACK_IDS='id-one;id-two;id-three'
```

Streams are separated by semicolons, because a comma already separates the
fields within one stream. The full field order is `playbackId, title, token,
drmToken, host, drmHost`, and everything after the playback ID is optional, so a
single tokened stream can be given the same way:

```bash
flutter run --dart-define=FASTPIX_PLAYBACK_IDS='your-drm-playback-id, DRM prod, <token>, <drmToken>'
```

`FASTPIX_PLAYBACK_IDS` replaces the shipped catalog. `FASTPIX_EXTRA_PLAYBACK_IDS`,
in the same format, adds to it. Both can also be set in a gitignored `.env` file
and passed with `--dart-define-from-file=.env`.

To add tokened or DRM streams without a run flag, list them in
`assets/local/streams.txt`, one per line:

```
playbackId, title, token, drmToken, host, drmHost
```

Only `playbackId` is required, and lines starting with `#` are ignored. The file
is gitignored, so tokens stay out of git. Restart the app to apply changes, such
as refreshed tokens.

### Build switches

Each is a `--dart-define`, read at build time:

| Switch | Default | Effect |
| --- | --- | --- |
| `FASTPIX_PRERENDER` | `true` | `false` turns prerendering off, to compare transitions without it |
| `FASTPIX_ADVANCED_SPRITESHEET` | `false` | Starts with advanced seek previews instead of the normal sheet |
| `FASTPIX_SPRITESHEET_INTERVAL` | `10` | Seconds between advanced thumbnails, 1 to 10 |
| `FASTPIX_WARM_LOG` | `false` | Logs preload and prerender decisions in profile and release builds; debug builds always log |

## Using the demo

**Home** is a browse screen: a featured hero and three rails, *Continue
watching*, *Live now* and *On demand*. Every card carries a small preload
status pill. Tapping a card opens the watch screen with that rail as the
playlist; long pressing opens a menu to edit, precache or remove the stream.
The `+` button adds one. Above the rails, **Preferred language** sets the audio
and subtitle language every video starts in, and the **Video codec**: Auto,
H.264 or H.265. See [Audio and subtitle languages](#audio-and-subtitle-languages)
and [Video codec](#video-codec).

**Watch** plays a vertical video at its own shape (`matchVideoAspectRatio`). A
landscape video fills a taller 4:3 box with its sides cropped, done by the
app's own `CropToFillBox`, and is shown whole in fullscreen. A loader takes the
place of a black box while a source loads, waits for its first frame or stalls.
Below the player it exposes the parts usually invisible:

- *Up next*, with previous and next controls and an **Autoplay next** switch.
  The rail is an SDK playlist: the screen calls `setPlaylist` once and then
  `jumpTo`, and the SDK swaps the source in place rather than the app pushing a
  new screen. Autoplay is `controller.autoPlayNext`, not an app-side listener.
- A **Picture-in-Picture** switch. See [Picture-in-Picture](#picture-in-picture).
- A volume and speed panel, and a captions and audio track panel. See
  [Playback speed and volume](#playback-speed-and-volume) and
  [Audio and subtitle languages](#audio-and-subtitle-languages).
- A **VIDEO CODEC** panel: the codec set, the codec playing and its quality
  levels. See [Video codec](#video-codec).
- A prerender panel. See [Prerendering](#prerendering).
- A precache panel with its status and the exact byte count written.
- A warm start badge reading `WARM START · warmed in Nms` or `COLD START`, which
  is the single clearest signal that preloading is doing anything.
- A preload event feed, and detail rows for playback ID, host, stream type, DRM,
  subtitles and skip segments, ending in the fully resolved stream URL. The
  seeded streams declare no skip segments, so that row reads *None* until you
  play a source that carries them.

The seeded streams are public video on demand with no token and no DRM, so the
*Live now* rail stays empty until you add a stream with the live switch on.

### Adding a stream

The add and edit sheet takes a playback ID, an optional title, a stream host
(blank uses `stream.fastpix.com`), a token for private or DRM media, a live
switch, a DRM switch that reveals the DRM token field, and an external WebVTT
subtitle URL with its label and language.

DRM is opt in on purpose. Routing clear media through Widevine or FairPlay never
plays, so a leftover token cannot silently turn an ordinary playback ID into a
DRM load. When your token was generated with the DRM License feature enabled,
the same value works in both the token and DRM token fields.

## Custom UI

The player surface is `FastPixVideoSurface`, which draws video and nothing else.
Everything over it lives in `lib/src/custom_ui/` and is built on the public API
only — no widget there reaches past the SDK to the playback engine.

| Widget | Public API it is built on |
| --- | --- |
| `FastPixSeekBar` | `playbackStateStream`, `beginScrub` / `updateScrub` / `endScrub` |
| `FastPixPlayPauseButton` | `playbackStateStream`, `togglePlayPause` |
| `FastPixQualityMenu` | `getQualityLevels`, `setQualityLevel`, `setQualityAuto` |
| `FastPixAudioTrackMenu` | `getAudioTracks`, `setAudioTrack` |
| `FastPixSubtitleMenu` | `getSubtitleTracks`, `setSubtitleTrack`, `disableSubtitles` |
| `FastPixPlaybackRateMenu` | `supportedPlaybackRates`, `setPlaybackRate` |
| `FastPixVolumeControl` | `isMuted`, `toggleMute`, `getCurrentVolume`, `setVolume`, `fastPixVolumeDidChange` |
| `FastPixPlaylistNavButton` | `playlistStateStream`, `next`, `previous` |
| `FastPixPlaylistTitle` | `playlistStateStream` |
| `FastPixSeekPreviewMenu` | `setSpritesheetConfiguration` |

Each menu rebuilds when its tracks become available, driven by the readiness
events `qualityLevelsReady`, `audioTracksReady` and `subtitleTracksReady`, and
again when the active selection changes. The audio menu disables itself on a
single-audio stream, which offers no choice. The queue
panel is the SDK's own `FastPixPlaylistPanel`, so the demo does not rebuild a
list the SDK already draws.

Fullscreen is the app's own layout rather than an SDK route, and the same
control widget is used inline and fullscreen.

The seek bar shows a `FastPixSeekPreview` thumbnail while dragging. The
**seek previews** menu in the control bar switches between the normal
spritesheet and the advanced one at 1, 2, 5 or 10 seconds, for the video on
screen and every one after it, so the two can be compared without a rebuild.

### Playback speed and volume

The mute icon and volume slider under the seek bar control the player volume.
The phone's volume buttons change the device volume, so they never move the
slider.

The **Volume & speed test** panel on the watch screen has buttons for the speed
steps, reset, an unsupported speed (1.2x, which plays at 1.25x) and an exact
volume. It logs every `playbackRateChanged` and `fastPixVolumeDidChange` event,
including presses of the hardware volume buttons; turn **Observe hardware
volume** off to see those stop.

### Audio and subtitle languages

**Preferred language** on the home screen takes a label or a code (`Hindi` or
`hi`) for audio and for subtitles. Subtitles also have *Auto*, the video's
default track or else its first, and *Off*. The SDK keeps these per player, so
the app passes them to each watch screen's controller before it loads anything.
They apply to videos opened afterwards and last until the app restarts.

The **Captions & audio track test** panel on the watch screen lists the video's
tracks with the selected and default ones marked, shows the caption text from
`subtitleCueChange`, and logs the audio and subtitle track events.

### Video codec

**Video codec** on the home screen is passed to each watch screen's controller
with `setPreferredCodec`, before it loads anything. The **VIDEO CODEC** panel on
the watch screen shows the codec set, the one playing (`getCurrentCodec()`,
followed through `codecChanged`) and the quality levels of that codec. When the
set codec can't play a video and the other one plays instead, the panel shows
the `codecFallback` message, for example "H.265 isn't available for this video,
so it's playing in Auto (H.264)." A video that can't play in either codec shows
the error there instead.

### Picture-in-Picture

The PiP button calls `controller.pip.togglePip()`, and the watch screen sets
`controller.pip.autoEnterOnBackground = true`, so leaving the app while playing
opens a PiP window. Both platforms need the setup in
[Platform setup](#platform-setup); the example already declares it.

The **Picture-in-Picture** switch under the player sets `controller.pip.enabled`
and `autoEnterOnBackground` together, for the player on screen and every one
after it. It is on by default. Turn it off and leaving the app goes straight to
the background rule instead of opening a window.

## Chromecast

The cast glyph sits in the app's own control bar. It is dimmed until a receiver
is found, and hidden entirely where casting can never work, so a viewer who has
never cast still learns the player can. Tapping it opens a device picker; choosing a device moves playback to the TV at
the position it had reached locally.

While casting, the video is replaced by a remote control surface with a
scrubber, skip and play controls, receiver volume, and a subtitle picker fed by
the tracks the receiver reports. It renders inline and in fullscreen. Stopping
brings playback back to the phone.

The demo casts to Google's Default Media Receiver, which plays unprotected
streams. DRM casting needs a custom receiver, because the default one cannot
perform a license request, so a protected stream is refused without one. To use
your receiver, give its application ID in both places:

```bash
flutter run --dart-define=FASTPIX_CAST_RECEIVER_ID=<receiver-id>
```

and, for iOS device discovery, in `ios/Flutter/Local.xcconfig`, which is
gitignored:

```
FASTPIX_CAST_RECEIVER_ID = <receiver-id>
DEVELOPMENT_TEAM = <your-apple-team-id>
```

`DEVELOPMENT_TEAM` signs the app for a physical iPhone. Without the file, pick a
team once in Xcode under Runner, Signing & Capabilities.

A diagnostics sheet opens from the tune icon on the home screen and the
**Diagnostics** chip on the watch screen, for when casting misbehaves:

- Current cast state, and a rescan button.
- Devices found, with a count and the connected one marked.
- The last error. When Android's nearby devices permission was denied, it
  offers a shortcut to the system settings page, since that is the one failure
  the user has to fix outside the app.
- A live event log, with a clear button.
- A **fMP4 / CMAF segments** toggle, for when the receiver never starts
  playing. It is disabled during a session, because changing it rebuilds the
  controller.

## Preloading and precaching

The demo runs both, with different settings in each place, which is the point:

| | Where | Driven by | Strategy | Window |
| --- | --- | --- | --- | --- |
| Home | Whole catalog | The app | `network` | 3 |
| Watch | Neighbours in the playlist | The SDK | `player` | `preloadRadius`, default 2 |

The home screen warms the connection and manifest broadly, because it holds no
decoders and costs little. The watch screen calls no preload of its own: with a
playlist set, the SDK warms whole players for the immediate neighbours after
each load, so the next or previous item starts instantly. Home stops
warming while the watch screen is on top, so it cannot evict the warms that are
about to be used, and cast awareness is wired up so no local decoder is spent
while playback is on a receiver.

Precaching writes the master playlist only, from the card menu or the panel on
the watch screen. The panel reports the bytes actually written, which is the
honest signal: a platform can report success and write nothing. On Android you
can confirm bytes landed with `adb logcat | grep CacheWorker`.

## Prerendering

On by default, as in the SDK. While an item plays, the next one in the rail is
prepared on a hidden surface, so Next and autoplay-next show video at once. A
transition that used it looks like nothing at all, so the **PRERENDER** panel
on the watch screen is the evidence:

- The item being prerendered, its status (`preparing`, `frameReady`,
  `skipped`, `failed`, `released`) and, when skipped or failed, the reason code.
- The last prerender event.
- Whether the item now playing was promoted from a prerender or loaded
  normally, with its time to first frame and, when promoted, how long the
  hidden player took to be ready.
- A `prerenderOnCellular` switch, applied at once through
  `updatePrerenderConfiguration` without reloading the video.

Build with `--dart-define=FASTPIX_PRERENDER=false` to compare against
transitions without it, and grep the log for `PRERENDER promoted`.

## What it demonstrates

- Browsing and playing with `FastPixPlayerDataSource.hls(...)`, including
  `drmConfiguration` for protected media and external subtitle tracks.
- Playlists through the SDK: `setPlaylist`, `jumpTo`, `autoPlayNext` and
  `playlistStateStream`, with `loadPlaybackId` to reload in place.
- A complete custom UI over `FastPixVideoSurface`, with the reference controls
  in `lib/src/custom_ui/`.
- Picture-in-Picture through `controller.pip`, including automatic entry when
  the app goes to the background, and switching it off at run time.
- Prerendering the next playlist item, with `prerenderStatusOf`, the
  prerender events and `updatePrerenderConfiguration`.
- `matchVideoAspectRatio` on `FastPixVideoSurface`.
- Speed steps, mute and volume, with `fastPixVolumeDidChange` for app and
  hardware volume changes.
- Saved languages with `setPreferredAudioTrack`, `setPreferredSubtitleTrack` and
  `setSubtitlesOffByDefault`, plus the track and caption events.
- Video codec selection with `setPreferredCodec`, `getCurrentCodec`, and the
  `codecChanged` and `codecFallback` events.
- Seek previews from spritesheets, switched at run time with
  `setSpritesheetConfiguration`.
- Sharing one `FastPixPlayerConfiguration` between preloading and playback,
  which is what makes a warmed player adoptable. A mismatch is refused.
- `FastPixPreloadManager` under both strategies: called directly on the home
  screen, and left to the SDK's playlist windowing on the watch screen, with
  status per source and the adoption result surfaced on screen.
- `FastPixPrecacheManager.precacheManifest` with byte accounting.
- `FastPixCastController` end to end: discovery, session handover with
  `startCastingFrom` / `stopCastingTo`, remote transport, volume, subtitle
  selection, and normalized error codes.
- Warming playback hosts at app start with `warmPlaybackHostsFor`, derived from
  the catalog so custom domains are warmed at the host they are played from.
- Listening with `controller.addGlobalListener(...)` and handling
  `FastPixPlayerDrmErrorEvent` separately from ordinary events.
- Catching `FastPixDrmException` from `controller.initialize(...)` so a bad DRM
  configuration is reported immediately instead of as an endless spinner.

To watch the SDK's own decisions, including every skip and refusal:

```bash
flutter run | grep -E "preloading|precaching"
```

The line worth looking for is `ADOPTED`, and `PRERENDER promoted` for a
transition that used a prerender. In profile or release builds add
`--dart-define=FASTPIX_WARM_LOG=true`.

## Platform setup

### Android

The example declares, in `android/app/src/main/AndroidManifest.xml`:

```xml
<uses-permission android:name="android.permission.INTERNET"/>
<uses-permission android:name="android.permission.ACCESS_WIFI_STATE"/>
<uses-permission android:name="android.permission.CHANGE_WIFI_MULTICAST_STATE"/>
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK"/>
<uses-permission
    android:name="android.permission.NEARBY_WIFI_DEVICES"
    android:usesPermissionFlags="neverForLocation" />
```

plus the Cast options provider and the Cast media notification service inside
`<application>`. Only the internet permission is needed for plain playback; the
rest are for Chromecast. The runtime nearby devices request is made by the SDK
from `startDiscovery()`.

Picture-in-Picture needs the activity to declare it, and to handle the
configuration changes itself:

```xml
<activity
    android:name=".MainActivity"
    android:supportsPictureInPicture="true"
    android:configChanges="orientation|keyboardHidden|keyboard|screenSize|smallestScreenSize|locale|layoutDirection|fontScale|screenLayout|density|uiMode"
    ... >
```

DRM playback on Android uses Widevine, at L1 on devices that support it and L3
elsewhere, with no setup.

### iOS

The example's Runner project targets **iOS 15.0**. The package itself declares a
floor of **iOS 12.0** in its podspec, and that is the real minimum for your own
app; the example simply targets something newer. Set it in `ios/Podfile`:

```ruby
platform :ios, '12.0'
```

and make sure `IPHONEOS_DEPLOYMENT_TARGET` in the Xcode project is not lower.
`flutter run` installs the pods for you; run them by hand after changing the
Podfile:

```bash
cd ios && pod install
```

Picture-in-Picture keeps playing while the app is in the background, which needs the audio background mode in `Info.plist`:

```xml
<key>UIBackgroundModes</key>
<array>
    <string>audio</string>
</array>
```

Chromecast discovery needs `NSLocalNetworkUsageDescription`,
`NSBluetoothAlwaysUsageDescription` and an `NSBonjourServices` entry listing
both `_googlecast._tcp` and the receiver specific service. The example's
`Info.plist` has all three. Streaming over HTTPS needs no App Transport Security
exception, and the example ships without one.

Two iOS behaviours are worth knowing about:

- **FairPlay works, with nothing to install.** The package ships a resource
  loader patch that installs itself when the plugin registers, which is what
  lets FairPlay reach the FastPix license server. Earlier versions needed a
  manual edit to the cached engine; that step is gone.
- **Caching is disabled for HLS on iOS.** The engine's cache serves bytes
  through a local proxy, and that proxy does not survive a signed FastPix URL:
  an unprotected stream fails outright with `CoreMediaErrorDomain -12642`. The
  package therefore ignores `cacheEnabled` for iOS HLS. Precaching is separately
  refused for DRM on iOS, because FairPlay already owns the asset's single
  resource loader slot.

For the full API, see the [package README](../README.md).
