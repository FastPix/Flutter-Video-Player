package com.fastpix.videoplayer

import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaDrm
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.media3.common.C

/**
 * What this device can do with Widevine, measured once and cached.
 *
 * Decides whether the Widevine L1 patches run at all. They run only when the
 * device's Widevine level is L1, it is Android 6.0 (API 23) or later, and every
 * engine field they need is reachable. Everywhere else — L3 phones, emulators,
 * Android 5.x, an engine whose fields moved — they stay off and playback is
 * exactly the engine's own, forced to L3.
 *
 * Measured lazily, on the first Widevine playback rather than at plugin start,
 * so an app that never plays DRM never opens a `MediaDrm`. The measurement runs
 * off the main thread: opening a `MediaDrm` and listing codecs both take tens of
 * milliseconds on a slow device.
 */
internal object FastPixWidevineSupport {
    private const val TAG = "FastPixWidevine"

    private val WIDEVINE_UUID = C.WIDEVINE_UUID

    /** Video formats FastPix streams, in preference order, for the decoder count. */
    private val VIDEO_MIME_TYPES = listOf("video/avc", "video/hevc")

    /** API level from which the L1 patches run. See [Capabilities.patchSupported]. */
    private const val MIN_SDK_FOR_L1 = Build.VERSION_CODES.M

    data class Capabilities(
        /** `"L1"`, `"L2"`, `"L3"`, `"none"` (no Widevine) or `"unknown"`. */
        val level: String,
        /**
         * How many secure video decoders can run at once, as the device reports
         * it. 0 when it has none; 1 below API 23, where the count cannot be read.
         * Some devices overstate it — M5's device test confirms.
         */
        val secureDecoders: Int,
        /**
         * Whether the L1 patches can run here: API 23 or later and every engine
         * field reachable. API 23 is where a decoder's output surface can be
         * switched in place and where the decoder count is readable.
         */
        val patchSupported: Boolean,
    ) {
        /** Whether this device plays Widevine through the L1 patches. */
        val l1Active: Boolean get() = level == "L1" && patchSupported

        fun toMap(): Map<String, Any> = mapOf(
            "level" to level,
            "secureDecoders" to secureDecoders,
            "patchSupported" to patchSupported,
        )
    }

    @Volatile
    private var cached: Capabilities? = null
    private val lock = Any()
    private val main = Handler(Looper.getMainLooper())

    /**
     * The device's capabilities, measured on first call and cached after.
     * Blocks while measuring; call [capabilitiesAsync] from the main thread.
     */
    fun capabilities(): Capabilities {
        cached?.let { return it }
        synchronized(lock) {
            cached?.let { return it }
            return measure().also {
                cached = it
                Log.i(
                    TAG,
                    "Widevine securityLevel=${it.level} secureDecoders=${it.secureDecoders} " +
                        "patchSupported=${it.patchSupported} l1Active=${it.l1Active}",
                )
            }
        }
    }

    /** The capabilities if already measured, else null. Never measures, never blocks. */
    fun cachedOrNull(): Capabilities? = cached

    /** [capabilities], measured on a background thread and delivered on the main thread. */
    fun capabilitiesAsync(callback: (Capabilities) -> Unit) {
        cached?.let { callback(it); return }
        Thread({
            val result = capabilities()
            main.post { callback(result) }
        }, "FastPixWidevineSupport").start()
    }

    private fun measure(): Capabilities {
        val level = securityLevel()
        return Capabilities(
            level = level,
            secureDecoders = if (level == "none") 0 else secureDecoderCount(),
            patchSupported = Build.VERSION.SDK_INT >= MIN_SDK_FOR_L1 &&
                FastPixEngineAccess.isSupported(),
        )
    }

    /** The highest Widevine level this device offers, as a fresh `MediaDrm` reports it. */
    private fun securityLevel(): String {
        return try {
            if (!MediaDrm.isCryptoSchemeSupported(WIDEVINE_UUID)) return "none"
            val drm = MediaDrm(WIDEVINE_UUID)
            try {
                drm.getPropertyString("securityLevel").ifEmpty { "unknown" }
            } finally {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    drm.close()
                } else {
                    @Suppress("DEPRECATION")
                    drm.release()
                }
            }
        } catch (error: Exception) {
            // UnsupportedSchemeException, a CDM that refuses the property, a
            // MediaDrm the platform will not open. None of them is L1.
            Log.w(TAG, "Widevine securityLevel could not be read", error)
            "unknown"
        }
    }

    /**
     * How many secure video decoders can run at once: the largest instance count
     * any secure decoder reports, for the first format in [VIDEO_MIME_TYPES] that
     * has one.
     */
    private fun secureDecoderCount(): Int {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return 1
        return try {
            val decoders = MediaCodecList(MediaCodecList.ALL_CODECS).codecInfos
                .filter { !it.isEncoder }
            for (mime in VIDEO_MIME_TYPES) {
                val count = decoders.mapNotNull { info -> secureInstances(info, mime) }.maxOrNull()
                if (count != null) return count
            }
            0
        } catch (error: RuntimeException) {
            Log.w(TAG, "secure decoders could not be listed", error)
            1
        }
    }

    /** [info]'s instance count for [mime] when it is a secure decoder for it, else null. */
    private fun secureInstances(info: MediaCodecInfo, mime: String): Int? {
        if (info.supportedTypes.none { it.equals(mime, ignoreCase = true) }) return null
        return try {
            val caps = info.getCapabilitiesForType(mime)
            val secure = info.name.endsWith(".secure") ||
                caps.isFeatureSupported(MediaCodecInfo.CodecCapabilities.FEATURE_SecurePlayback)
            if (secure) caps.maxSupportedInstances else null
        } catch (error: IllegalArgumentException) {
            null
        }
    }
}
