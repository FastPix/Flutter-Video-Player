/// Constants for FastPix player event types
class FastPixPlayerEventTypes {
  // Private constructor to prevent instantiation
  FastPixPlayerEventTypes._();

  // Playback events
  static const String play = 'play';
  static const String pause = 'pause';
  static const String playing = 'playing';
  static const String finished = 'finished';

  // Buffering events
  static const String buffering = 'buffering';
  static const String buffered = 'buffered';

  // Seeking events
  static const String seeking = 'seeking';
  static const String seeked = 'seeked';

  // Quality events
  static const String qualityChanged = 'qualityChanged';

  // Duration and position events
  static const String durationChanged = 'durationChanged';
  static const String positionChanged = 'positionChanged';

  // Volume events
  static const String volumeChanged = 'volumeChanged';

  /// Fired when the volume or mute state changes: by `toggleMute()` or
  /// `setVolume()` (`isSystemChange: false`), or by the hardware buttons or the
  /// system volume slider (`isSystemChange: true`). Carries a
  /// `FastPixVolumeDidChangeEvent`.
  static const String fastPixVolumeDidChange = 'fastPixVolumeDidChange';

  // Fullscreen events
  static const String fullscreenChanged = 'fullscreenChanged';

  // Custom-UI events
  //
  // Emitted by the custom-UI functionality API. Additive: fullscreen still
  // uses [fullscreenChanged] above, and quality still emits the raw-attributes
  // [qualityChanged]; [qualityLevelChanged] is the FastPix-owned-model variant.

  /// Fired when the playback speed changes.
  static const String playbackRateChanged = 'playbackRateChanged';

  /// Fired when a scrub interaction starts.
  static const String scrubStarted = 'scrubStarted';

  /// Fired when a scrub interaction ends and a seek is issued.
  static const String scrubEnded = 'scrubEnded';

  /// Fired when quality levels first become available.
  static const String qualityLevelsReady = 'qualityLevelsReady';

  /// Fired when the active quality changes, automatic switches included.
  static const String qualityLevelChanged = 'qualityLevelChanged';

  /// Fired when the codec of the video playing is known, once for each video
  /// loaded, and again when it changes.
  static const String codecChanged = 'codecChanged';

  /// Fired when the codec set with `setPreferredCodec` cannot play the video
  /// and the other codec plays instead: a warning, not an error.
  static const String codecFallback = 'codecFallback';

  /// Fired when audio tracks become available, and again whenever the list
  /// changes.
  static const String audioTracksReady = 'audioTracksReady';

  /// Fired when the active audio track changes.
  static const String audioTrackChanged = 'audioTrackChanged';

  /// Fired when an audio track switch starts and when it has finished.
  /// Carries a `FastPixAudioTrackSwitchingEvent`.
  static const String audioTrackSwitching = 'audioTrackSwitching';

  /// Fired when an audio track could not be selected. Carries a
  /// `FastPixAudioTrackFailedEvent`.
  static const String audioTrackFailed = 'audioTrackFailed';

  /// Fired when a subtitle track could not be selected or turned off.
  /// Carries a `FastPixSubtitlesLoadedFailedEvent`.
  static const String subtitlesLoadedFailed = 'subtitlesLoadedFailed';

  /// Fired when the subtitle text on screen changes, with empty text when
  /// none is showing. Carries a `FastPixSubtitleCueChangeEvent`.
  static const String subtitleCueChange = 'subtitleCueChange';

  /// Fired when subtitle tracks become available, and again whenever the
  /// list changes. An empty list means the video has no subtitles.
  static const String subtitleTracksReady = 'subtitleTracksReady';

  /// Fired when the active subtitle track changes or is disabled.
  static const String subtitleChanged = 'subtitleChanged';

  /// Fired when Picture-in-Picture starts or stops.
  static const String pipChanged = 'pipChanged';

  // Playlist events
  //
  // Emitted through the ordinary event system, never through the analytics
  // dispatch: the transition table describes the beacon's playback state
  // machine, and playlist vocabulary is not part of it.

  /// Fired when a playlist is set, replaced or cleared.
  static const String playlistChanged = 'playlistChanged';

  /// Fired when the active item changes, and only then.
  static const String playlistItemChanged = 'playlistItemChanged';

  /// Fired when the final item finishes and no repeat applies.
  static const String playlistEnded = 'playlistEnded';

  // Skip segment events

  /// Fired when playback enters a declared segment: show the skip control.
  static const String skipAvailable = 'skipAvailable';

  /// Fired when no segment is active any longer: hide the control.
  static const String skipHidden = 'skipHidden';

  /// Fired when a requested skip has been performed.
  static const String skipCompleted = 'skipCompleted';

  /// Fired when a segment is rejected, or a skip cannot be performed. Never a
  /// playback failure.
  static const String skipFailed = 'skipFailed';

  // State events
  static const String ready = 'ready';
  static const String stateChanged = 'stateChanged';

  // Error events
  static const String error = 'error';

  // Cast events
  /// Fired when a Cast receiver first becomes reachable.
  static const String castAvailable = 'castAvailable';

  /// Fired when a Cast session becomes live.
  static const String castStarted = 'castStarted';

  /// Fired when a Cast session ends, whichever side ended it.
  static const String castEnded = 'castEnded';

  /// Fired when discovery, a session, or a remote load fails.
  static const String castError = 'castError';

  // Preload events
  //
  // A warming failure is not a playback failure, so these are a separate
  // family rather than reuses of [error]. A host that renders every [error] as
  // "playback failed" must never be handed a warm-up that did not finish for a
  // video the user never opened.

  /// Fired when a source enters the preload window and warming begins.
  static const String preloadStarted = 'preloadStarted';

  /// Fired when a source is warm enough to be useful. Under the player
  /// strategy this means a first frame is decodable.
  static const String preloadReady = 'preloadReady';

  /// Fired when a warm-up fails or times out.
  ///
  /// Informational only — the source simply takes the cold path. Never
  /// surfaces on the playback error channel.
  static const String preloadFailed = 'preloadFailed';

  /// Fired when a warmed source leaves the window before being used.
  static const String preloadCancelled = 'preloadCancelled';

  /// Fired when a warmed player is handed over to a playing controller.
  ///
  /// The only reliable way to separate warm starts from cold ones in
  /// reporting: an adopted player reports a near-zero time-to-first-frame, so
  /// without this the two populations are indistinguishable in aggregate.
  static const String preloadConsumed = 'preloadConsumed';

  // Prerender events
  //
  // A prerender describes a source that is not playing, so none of these is a
  // playback event and a failed prerender never reaches [error].

  /// Fired when a prerender is admitted and starts preparing.
  static const String prerenderRequested = 'prerenderRequested';

  /// Fired when the platform confirms a prerendered frame is ready on the
  /// hidden surface.
  static const String prerenderReady = 'prerenderReady';

  /// Fired when a prerender is skipped by policy or cannot reach frame-ready;
  /// its code says why. Informational only.
  ///
  /// Releases and promotions are not events: read them from
  /// `prerenderStatusOf`.
  static const String prerenderFailed = 'prerenderFailed';

  // Precache events
  //
  // Separate from the preload family: precaching writes the manifest to disk
  // for a LATER session, while preloading warms memory for the next tap. They
  // share no state and fail independently.

  /// Fired when a manifest download begins.
  static const String precacheStarted = 'precacheStarted';

  /// Fired when bytes have actually been committed to the player's cache.
  ///
  /// A real completion signal: the native write is synchronous and returns a
  /// byte count, and zero bytes is reported as a failure instead.
  static const String precacheCached = 'precacheCached';

  /// Fired when a manifest download fails, or the source cannot be cached.
  /// Never a playback failure — the manifest is simply fetched from network.
  static const String precacheFailed = 'precacheFailed';

  // Seek-preview spritesheet events
  //
  // Informational only: a spritesheet that cannot be used never affects
  // playback, so failures are reported here and never on [error].

  /// Fired when a spritesheet request begins for the active source.
  static const String spritesheetLoadStarted = 'spritesheetLoadStarted';

  /// Fired when spritesheet metadata is loaded and positions resolve to tiles.
  static const String spritesheetLoaded = 'spritesheetLoaded';

  /// Fired when the spritesheet image is decoded and ready to draw.
  static const String spritesheetImageReady = 'spritesheetImageReady';

  /// Fired when a spritesheet, or its image, could not be used.
  static const String spritesheetFailed = 'spritesheetFailed';

  /// Get all available event types
  static List<String> get all => [
    play,
    pause,
    playing,
    finished,
    buffering,
    buffered,
    seeking,
    seeked,
    qualityChanged,
    durationChanged,
    positionChanged,
    volumeChanged,
    fastPixVolumeDidChange,
    fullscreenChanged,
    playbackRateChanged,
    scrubStarted,
    scrubEnded,
    qualityLevelsReady,
    qualityLevelChanged,
    codecChanged,
    codecFallback,
    audioTracksReady,
    audioTrackChanged,
    subtitleTracksReady,
    subtitleChanged,
    pipChanged,
    playlistChanged,
    playlistItemChanged,
    playlistEnded,
    skipAvailable,
    skipHidden,
    skipCompleted,
    skipFailed,
    ready,
    stateChanged,
    error,
    castAvailable,
    castStarted,
    castEnded,
    castError,
    preloadStarted,
    preloadReady,
    preloadFailed,
    preloadCancelled,
    preloadConsumed,
    prerenderRequested,
    prerenderReady,
    prerenderFailed,
    precacheStarted,
    precacheCached,
    precacheFailed,
    spritesheetLoadStarted,
    spritesheetLoaded,
    spritesheetImageReady,
    spritesheetFailed,
  ];

  /// Get playback-related event types
  static List<String> get playback => [play, pause, playing, finished];

  /// Get buffering-related event types
  static List<String> get bufferingEvents => [buffering, buffered];

  /// Get seeking-related event types
  static List<String> get seekingEvents => [seeking, seeked];

  /// Get quality-related event types
  static List<String> get quality => [qualityChanged];

  /// Get duration and position event types
  static List<String> get progress => [durationChanged, positionChanged];

  /// Get control-related event types
  static List<String> get controls => [
    volumeChanged,
    fastPixVolumeDidChange,
    fullscreenChanged,
  ];

  /// Get custom-UI event types
  static List<String> get customUi => [
    playbackRateChanged,
    scrubStarted,
    scrubEnded,
    qualityLevelsReady,
    qualityLevelChanged,
    codecChanged,
    codecFallback,
    audioTracksReady,
    audioTrackChanged,
    subtitleTracksReady,
    subtitleChanged,
    pipChanged,
  ];

  /// Get playlist-related event types
  static List<String> get playlist => [
    playlistChanged,
    playlistItemChanged,
    playlistEnded,
  ];

  /// Get seek-preview spritesheet event types
  static List<String> get spritesheet => [
    spritesheetLoadStarted,
    spritesheetLoaded,
    spritesheetImageReady,
    spritesheetFailed,
  ];

  /// Get prerender event types
  static List<String> get prerender => [
    prerenderRequested,
    prerenderReady,
    prerenderFailed,
  ];

  /// Get skip-segment event types
  static List<String> get skip => [
    skipAvailable,
    skipHidden,
    skipCompleted,
    skipFailed,
  ];

  /// Get state-related event types
  static List<String> get state => [ready, stateChanged];

  /// Get error-related event types
  static List<String> get errors => [error];

  /// Get preload-related event types
  static List<String> get preload => [
    preloadStarted,
    preloadReady,
    preloadFailed,
    preloadCancelled,
    preloadConsumed,
  ];

  /// Kept as an alias of [preload] so callers written against this name keep
  /// working; [preload] is the one the package's own code uses.
  static List<String> get preloadEvents => preload;

  /// Get cast-related event types
  static List<String> get cast => [
    castAvailable,
    castStarted,
    castEnded,
    castError,
  ];

  /// Get precache-related event types
  static List<String> get precache => [
    precacheStarted,
    precacheCached,
    precacheFailed,
  ];
}
