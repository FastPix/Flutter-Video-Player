package com.fastpix.videoplayer

import android.util.Log
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.MimeTypes
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo
import androidx.media3.exoplayer.mediacodec.MediaCodecUtil
import java.util.WeakHashMap

/**
 * The video codec a player plays when a stream offers more than one.
 *
 * Normally a preference: ExoPlayer plays this codec's renditions, within the
 * engine's size and bitrate caps. Strict, on a device with no decoder for the
 * codec, the player is restricted to this codec's renditions, so it fails to
 * decode them instead of quietly playing the other codec; Dart reports that
 * failure as the codec's.
 */
@OptIn(UnstableApi::class)
internal object FastPixCodecPreference {
    private const val TAG = "FastPixCodec"

    /** The listener restricting each strict player, by player. */
    private val restricted = WeakHashMap<ExoPlayer, Player.Listener>()

    /**
     * Makes [player] play [mimeType]. The engine's own size, bitrate and audio
     * selections are kept. With [strict] and no decoder for [mimeType], its
     * video is restricted to [mimeType]. Whether the device has a decoder for
     * [mimeType].
     */
    fun apply(player: ExoPlayer, mimeType: String, strict: Boolean): Boolean {
        player.trackSelectionParameters = player.trackSelectionParameters
            .buildUpon()
            .setPreferredVideoMimeType(mimeType)
            .build()
        val decodable = decoders(mimeType).isNotEmpty()
        restrict(player, if (strict && !decodable) mimeType else null)
        Log.i(TAG, "video codec $mimeType, strict=$strict, decodable=$decodable")
        return decodable
    }

    /** Whether the device decodes [mimeType] in hardware. */
    fun decodesInHardware(mimeType: String): Boolean =
        decoders(mimeType).any { it.hardwareAccelerated }

    /** The MIME type of the video [player] is decoding, or null before any. */
    fun playing(player: ExoPlayer): String? = player.videoFormat?.sampleMimeType

    /** Restrict [player]'s video to [mimeType] whenever its tracks change, or lift it when null. */
    private fun restrict(player: ExoPlayer, mimeType: String?) {
        restricted.remove(player)?.let { previous ->
            player.removeListener(previous)
            player.trackSelectionParameters = player.trackSelectionParameters
                .buildUpon()
                .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
                .build()
        }
        if (mimeType == null) return
        val listener = object : Player.Listener {
            override fun onTracksChanged(tracks: Tracks) = selectOnly(player, tracks, mimeType)
        }
        player.addListener(listener)
        restricted[player] = listener
        selectOnly(player, player.currentTracks, mimeType)
    }

    /** Select only [mimeType]'s renditions in [tracks]' video group. */
    private fun selectOnly(player: ExoPlayer, tracks: Tracks, mimeType: String) {
        for (group in tracks.groups) {
            if (group.type != C.TRACK_TYPE_VIDEO) continue
            val indices = (0 until group.length).filter { index ->
                val format = group.getTrackFormat(index)
                format.sampleMimeType == mimeType ||
                    MimeTypes.getVideoMediaMimeType(format.codecs) == mimeType
            }
            if (indices.isEmpty()) continue
            val only = TrackSelectionOverride(group.mediaTrackGroup, indices)
            val parameters = player.trackSelectionParameters
            if (parameters.overrides[group.mediaTrackGroup] == only) return
            player.trackSelectionParameters = parameters
                .buildUpon()
                .setOverrideForType(only)
                .build()
            Log.i(TAG, "video restricted to $mimeType: ${indices.size} renditions")
            return
        }
    }

    private fun decoders(mimeType: String): List<MediaCodecInfo> = try {
        MediaCodecUtil.getDecoderInfos(mimeType, false, false)
    } catch (error: MediaCodecUtil.DecoderQueryException) {
        Log.w(TAG, "could not list decoders for $mimeType", error)
        emptyList()
    }
}
