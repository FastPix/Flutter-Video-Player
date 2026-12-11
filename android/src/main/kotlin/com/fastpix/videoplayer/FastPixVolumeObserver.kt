package com.fastpix.videoplayer

import android.content.Context
import android.database.ContentObserver
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.plugin.common.EventChannel

/**
 * Device media volume changes, sent to Dart on
 * `fastpix_video_player/volume_events` as a double from 0.0 to 1.0.
 *
 * Covers the hardware buttons and the system volume panel: both write the
 * stream volume to `Settings.System`, which is what is observed here. The
 * observer also fires for the ringtone, alarm and other streams, so the
 * `STREAM_MUSIC` level is compared and sent only when it changed.
 *
 * Runs only while Dart listens: the event channel calls [onListen] for the
 * first subscriber and [onCancel] after the last. Never touches the player
 * volume, and a failure to start leaves playback alone — Dart simply receives
 * no hardware changes.
 */
internal class FastPixVolumeObserver(private val context: Context) : EventChannel.StreamHandler {

    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private var observer: ContentObserver? = null
    private var lastLevel = -1

    private val audioManager: AudioManager?
        get() = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
        val audio = audioManager ?: return
        // The level at subscription is the baseline, not a change.
        lastLevel = audio.getStreamVolume(AudioManager.STREAM_MUSIC)
        val contentObserver = object : ContentObserver(main) {
            override fun onChange(selfChange: Boolean) = report()
        }
        try {
            context.contentResolver.registerContentObserver(
                Settings.System.CONTENT_URI,
                true,
                contentObserver,
            )
            observer = contentObserver
        } catch (_: Exception) {
            // No hardware changes reported; playback is unaffected.
        }
    }

    override fun onCancel(arguments: Any?) {
        stop()
    }

    /** Stop observing, for the engine detaching. */
    fun stop() {
        observer?.let {
            try {
                context.contentResolver.unregisterContentObserver(it)
            } catch (_: Exception) {
                // Already unregistered, or the resolver is gone with the
                // engine: either way there is nothing left to stop.
            }
        }
        observer = null
        sink = null
        lastLevel = -1
    }

    private fun report() {
        val audio = audioManager ?: return
        val level = audio.getStreamVolume(AudioManager.STREAM_MUSIC)
        if (level == lastLevel) return
        lastLevel = level
        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        if (max <= 0) return
        sink?.success(level.toDouble() / max)
    }
}
